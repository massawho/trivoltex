defmodule Trivoltex.Energy.AnalyticsCharts do
  @moduledoc """
  Shared SQL and projection builders for the normalized analytical charts
  rendered across both `OverviewLive` (fleet summary) and `DashboardLive` (per device):

  1. **Consumption / Grid Import Total & Per Phase** (`W` / `kW` multi-series line chart)
  2. **Energy (`kWh`) — Injection vs. Consumption + Per-Phase Energy (`epa_g..ept_g`, `epa_c..ept_c`, `epa..ept`)**
  3. **Generation / Grid Injection — Active & Reactive Power** (`W`/`kW` + `VAr`/`kVAr` dual-series line chart)

  All SQL queries preserve SARGable UTC `inserted_at` bounds so PostgreSQL uses
  the `(device_id, inserted_at)` and `(inserted_at)` B-tree indexes.
  """

  alias Trivoltex.Energy.DailyOverview
  alias Trivoltex.Energy.Device
  alias Trivoltex.Energy.TimeRange
  alias Trivoltex.Repo

  @default_inactive_voltage_v 5.0
  @raw_limit 3_600

  # ============================================================================
  # Chart 1: Consumo / Fornecimento Total e por Fase (W / kW multi-series line)
  # ============================================================================

  @doc """
  Returns an empty normalized payload for the Consumption / Grid Import Total & Per-Phase chart.
  """
  def empty_consumption_payload(%TimeRange{} = range, bucket_spec, opts \\ []) do
    %{
      from_ms: DateTime.to_unix(range.from_utc, :millisecond),
      to_ms: DateTime.to_unix(range.to_utc, :millisecond),
      timezone: range.timezone,
      is_live: not range.pinned?,
      pinned: range.pinned?,
      preset: range.preset || "",
      window_seconds: TimeRange.span_seconds(range),
      bucket_mode: Atom.to_string(bucket_spec.mode),
      bucket_seconds: bucket_spec.bucket_seconds,
      inactive_phase_voltage_v:
        Keyword.get(opts, :inactive_voltage_v, @default_inactive_voltage_v),
      show_phases: Keyword.get(opts, :show_phases, false),
      meter_count: Keyword.get(opts, :meter_count, 0),
      source_mode: Keyword.get(opts, :source_mode, "load_consumption"),
      series: []
    }
  end

  @doc """
  Projects normalized consumption series (`total` + active `phase_a`/`phase_b`/`phase_c`)
  from an already-fetched list of telemetry points.
  """
  def build_consumption_from_points(points, %TimeRange{} = range, bucket_spec, opts \\ [])
      when is_list(points) do
    inactive_v = Keyword.get(opts, :inactive_voltage_v, @default_inactive_voltage_v)
    show_phases = Keyword.get(opts, :show_phases, true)
    meter_count = Keyword.get(opts, :meter_count, 1)
    source_mode = Keyword.get(opts, :source_mode, "load_consumption")

    total_points =
      points
      |> Enum.reduce([], fn p, acc ->
        case Map.get(p, :pt) do
          val when is_number(val) -> [[p.t, clamp_non_neg(val)] | acc]
          _ -> acc
        end
      end)
      |> Enum.reverse()

    base_series =
      if total_points == [] do
        []
      else
        [
          %{
            key: "total",
            css_var: "--tv-chart-total",
            line_width: 2.4,
            primary: true,
            points: total_points
          }
        ]
      end

    phase_series =
      if show_phases do
        [
          {"phase_a", :pa, :uarms, "--tv-phase-a"},
          {"phase_b", :pb, :ubrms, "--tv-phase-b"},
          {"phase_c", :pc, :ucrms, "--tv-phase-c"}
        ]
        |> Enum.reduce([], fn {key, p_key, u_key, css_var}, acc ->
          case extract_phase_consumption_points(points, p_key, u_key, inactive_v) do
            [] ->
              acc

            phase_pts ->
              [
                %{
                  key: key,
                  css_var: css_var,
                  line_width: 1.45,
                  primary: false,
                  points: phase_pts
                }
                | acc
              ]
          end
        end)
        |> Enum.reverse()
      else
        []
      end

    %{
      from_ms: DateTime.to_unix(range.from_utc, :millisecond),
      to_ms: DateTime.to_unix(range.to_utc, :millisecond),
      timezone: range.timezone,
      is_live: not range.pinned?,
      pinned: range.pinned?,
      preset: range.preset || "",
      window_seconds: TimeRange.span_seconds(range),
      bucket_mode: Atom.to_string(bucket_spec.mode),
      bucket_seconds: bucket_spec.bucket_seconds,
      inactive_phase_voltage_v: inactive_v,
      show_phases: show_phases,
      meter_count: meter_count,
      source_mode: source_mode,
      series: base_series ++ phase_series
    }
  end

  @doc """
  Loads fleet-wide consumption / grid-import chart data for `OverviewLive`.

  Precedence rules (aligned with the Architect blueprint):
  - Considers only devices with `include_in_overview: true`.
  - Excludes dedicated `:generation` meters.
  - When bidirectional main meter(s) exist, selects them (`source_mode: "grid_import"`)
    so isolated unidirectional sub-panels never hijack main residential consumption.
  - Otherwise selects unidirectional `:consumption` meters (`source_mode: "load_consumption"`).
  - Includes per-phase lines (`Fase A/B/C`) only when there is a single selected meter;
    plots `Total` only when aggregating across multiple meters.
  """
  def load_overview_consumption(classified_devices, %TimeRange{} = range, bucket_spec, opts \\ [])
      when is_list(classified_devices) do
    inactive_v = Keyword.get(opts, :inactive_voltage_v, @default_inactive_voltage_v)
    eligible = Enum.filter(classified_devices, &Map.get(&1, :include_in_overview, true))

    eligible_raw_ids = MapSet.new(eligible, & &1.raw_id)

    top_level_eligible =
      Enum.reject(eligible, fn d ->
        parent = Map.get(d, :parent_raw_id)
        is_binary(parent) and MapSet.member?(eligible_raw_ids, parent)
      end)

    bidir = Enum.filter(top_level_eligible, &(device_role(&1) == :bidirectional))
    load_meters = Enum.filter(top_level_eligible, &(device_role(&1) == :consumption))

    {consumption_devices, source_mode} =
      if bidir != [] do
        {bidir, "grid_import"}
      else
        {load_meters, "load_consumption"}
      end

    case consumption_devices do
      [] ->
        empty_consumption_payload(range, bucket_spec,
          inactive_voltage_v: inactive_v,
          source_mode: source_mode
        )

      [single_dev] ->
        points =
          fetch_single_device_consumption_points(
            single_dev.raw_id,
            range.from_utc,
            range.to_utc,
            bucket_spec,
            range.end_exclusive?
          )

        build_consumption_from_points(points, range, bucket_spec,
          inactive_voltage_v: inactive_v,
          show_phases: true,
          meter_count: 1,
          source_mode: source_mode
        )

      many_devs ->
        raw_ids = Enum.map(many_devs, & &1.raw_id)
        effective_bucket_s = max(bucket_spec.bucket_seconds, 30)

        total_points =
          fetch_multi_device_consumption_total(
            raw_ids,
            range.from_utc,
            range.to_utc,
            effective_bucket_s,
            range.end_exclusive?
          )

        series =
          if total_points == [] do
            []
          else
            [
              %{
                key: "total",
                css_var: "--tv-chart-total",
                line_width: 2.4,
                primary: true,
                points: total_points
              }
            ]
          end

        %{
          from_ms: DateTime.to_unix(range.from_utc, :millisecond),
          to_ms: DateTime.to_unix(range.to_utc, :millisecond),
          timezone: range.timezone,
          is_live: not range.pinned?,
          pinned: range.pinned?,
          preset: range.preset || "",
          window_seconds: TimeRange.span_seconds(range),
          bucket_mode: "avg",
          bucket_seconds: effective_bucket_s,
          inactive_phase_voltage_v: inactive_v,
          show_phases: false,
          meter_count: length(many_devs),
          source_mode: source_mode,
          series: series
        }
    end
  end

  defp extract_phase_consumption_points(points, p_key, u_key, inactive_v) do
    has_voltage? = Enum.any?(points, &is_number(Map.get(&1, u_key)))

    phase_active? =
      if has_voltage? do
        Enum.any?(points, fn p ->
          u = Map.get(p, u_key)
          is_number(u) and u >= inactive_v
        end)
      else
        Enum.any?(points, fn p ->
          val = Map.get(p, p_key)
          is_number(val) and val > 0.0
        end)
      end

    if phase_active? do
      points
      |> Enum.reduce([], fn p, acc ->
        val = Map.get(p, p_key)
        u = Map.get(p, u_key)
        u_ok? = not has_voltage? or is_nil(u) or (is_number(u) and u >= inactive_v)

        if is_number(val) and u_ok? do
          [[p.t, clamp_non_neg(val)] | acc]
        else
          acc
        end
      end)
      |> Enum.reverse()
    else
      []
    end
  end

  defp fetch_single_device_consumption_points(
         raw_id,
         from_utc,
         to_utc,
         bucket_spec,
         end_exclusive?
       ) do
    upper_op = if end_exclusive?, do: "<", else: "<="

    rows =
      case bucket_spec.mode do
        :raw ->
          {:ok, %{rows: raw_rows}} =
            Repo.query(
              """
              SELECT
                ((EXTRACT(EPOCH FROM (r.inserted_at AT TIME ZONE 'UTC'))::bigint) * 1000)::bigint AS t_ms,
                r.pt::double precision,
                r.pa::double precision,
                r.pb::double precision,
                r.pc::double precision,
                r.uarms::double precision,
                r.ubrms::double precision,
                r.ucrms::double precision
              FROM (
                SELECT id, inserted_at, pt, pa, pb, pc, uarms, ubrms, ucrms
                FROM readings
                WHERE device_id = $1::uuid
                  AND inserted_at >= $2
                  AND inserted_at #{upper_op} $3
                  AND pt IS NOT NULL
                ORDER BY inserted_at DESC, id DESC
                LIMIT $4
              ) r
              ORDER BY r.inserted_at ASC, r.id ASC
              """,
              [raw_id, from_utc, to_utc, @raw_limit]
            )

          raw_rows

        :avg ->
          {:ok, %{rows: avg_rows}} =
            Repo.query(
              """
              SELECT
                (((FLOOR(EXTRACT(EPOCH FROM (r.inserted_at AT TIME ZONE 'UTC')) / $4::double precision)::bigint) * $4::bigint) * 1000)::bigint AS bucket_t_ms,
                AVG(GREATEST(r.pt, 0.0)) FILTER (WHERE r.pt IS NOT NULL)::double precision AS pt,
                AVG(GREATEST(r.pa, 0.0)) FILTER (WHERE r.pa IS NOT NULL)::double precision AS pa,
                AVG(GREATEST(r.pb, 0.0)) FILTER (WHERE r.pb IS NOT NULL)::double precision AS pb,
                AVG(GREATEST(r.pc, 0.0)) FILTER (WHERE r.pc IS NOT NULL)::double precision AS pc,
                AVG(r.uarms)::double precision AS uarms,
                AVG(r.ubrms)::double precision AS ubrms,
                AVG(r.ucrms)::double precision AS ucrms
              FROM readings r
              WHERE r.device_id = $1::uuid
                AND r.inserted_at >= $2
                AND r.inserted_at #{upper_op} $3
                AND r.pt IS NOT NULL
              GROUP BY bucket_t_ms
              ORDER BY bucket_t_ms ASC
              """,
              [raw_id, from_utc, to_utc, bucket_spec.bucket_seconds]
            )

          avg_rows
      end

    Enum.map(rows, fn [t_ms, pt, pa, pb, pc, uarms, ubrms, ucrms] ->
      %{
        t: to_int!(t_ms),
        pt: round_nullable(pt),
        pa: round_nullable(pa),
        pb: round_nullable(pb),
        pc: round_nullable(pc),
        uarms: round_nullable(uarms),
        ubrms: round_nullable(ubrms),
        ucrms: round_nullable(ucrms)
      }
    end)
  end

  defp fetch_multi_device_consumption_total(
         raw_ids,
         from_utc,
         to_utc,
         bucket_seconds,
         end_exclusive?
       ) do
    upper_op = if end_exclusive?, do: "<", else: "<="

    {:ok, %{rows: rows}} =
      Repo.query(
        """
        WITH per_device AS (
          SELECT
            r.device_id,
            (((FLOOR(EXTRACT(EPOCH FROM (r.inserted_at AT TIME ZONE 'UTC')) / $4::double precision)::bigint) * $4::bigint) * 1000)::bigint AS bucket_t_ms,
            AVG(GREATEST(r.pt, 0.0)) FILTER (WHERE r.pt IS NOT NULL)::double precision AS avg_pt
          FROM readings r
          WHERE r.device_id = ANY($1::uuid[])
            AND r.inserted_at >= $2
            AND r.inserted_at #{upper_op} $3
            AND r.pt IS NOT NULL
          GROUP BY r.device_id, bucket_t_ms
        )
        SELECT
          bucket_t_ms,
          SUM(avg_pt)::double precision AS total_pt
        FROM per_device
        GROUP BY bucket_t_ms
        ORDER BY bucket_t_ms ASC
        """,
        [raw_ids, from_utc, to_utc, bucket_seconds]
      )

    Enum.map(rows, fn [t_ms, total_pt] ->
      [to_int!(t_ms), clamp_non_neg(total_pt)]
    end)
  end

  # ============================================================================
  # Chart 2: Energia (kWh) — Injetada vs. Consumo + Per-Phase Energy Views
  # ============================================================================

  @doc """
  Returns an empty normalized payload for the Generation/Injection vs. Consumption chart.
  """
  def empty_generation_vs_consumption_payload(%TimeRange{} = range, opts \\ []) do
    bucket = gvc_bucket_spec(range)

    %{
      from_ms: DateTime.to_unix(range.from_utc, :millisecond),
      to_ms: DateTime.to_unix(range.to_utc, :millisecond),
      timezone: range.timezone,
      is_live: not range.pinned?,
      pinned: range.pinned?,
      granularity: bucket.granularity,
      bucket_label: bucket.label,
      source_mode: Keyword.get(opts, :source_mode, "grid_exchange"),
      available_views: ["comparison"],
      default_view: "comparison",
      totals: %{
        generation_kwh: 0.0,
        consumption_kwh: 0.0,
        balance_kwh: 0.0
      },
      points: [],
      phase_gen: nil,
      phase_con: nil
    }
  end

  @doc """
  Loads aligned energy deltas (`kWh`) per time bucket for `%TimeRange{}`:
  - `"comparison"`: Injection/Generation (`Δ ept_g` or dedicated `:generation` `Δ ept`) vs.
    Grid Import / Load Consumption (`Δ ept_c` or `:consumption` `Δ ept`).
  - `"phase_gen"` (when `epa_g/epb_g/epc_g` exist): Total + per-phase injected energy deltas.
  - `"phase_con"` (when `epa_c/epb_c/epc_c` or `epa/epb/epc` exist): Total + per-phase consumed energy deltas.

  Options:
  - `:device_id` — scope to a single device (`DashboardLive`).
  - `:devices` — pre-classified overview device list (`OverviewLive`).
  """
  def load_generation_vs_consumption(%TimeRange{} = range, opts \\ []) do
    device_id = Keyword.get(opts, :device_id)
    classified_devices = Keyword.get(opts, :devices)
    bucket = gvc_bucket_spec(range)
    slots = generate_gvc_slots(range, bucket)
    slot_keys = Enum.map(slots, & &1.start_ms)

    scope =
      cond do
        is_binary(device_id) ->
          {:single, Ecto.UUID.dump!(device_id)}

        is_list(classified_devices) ->
          eligible = Enum.filter(classified_devices, &Map.get(&1, :include_in_overview, true))
          {:fleet_devices, eligible}

        true ->
          :fleet_all_included
      end

    cond do
      slots == [] ->
        empty_generation_vs_consumption_payload(range)

      match?({:fleet_devices, []}, scope) ->
        empty_generation_vs_consumption_payload(range)

      true ->
        bucket_rows = fetch_gvc_bucket_rows(range, bucket, scope)

        if bucket_rows == [] do
          empty_generation_vs_consumption_payload(range)
        else
          build_gvc_payload(range, bucket, slots, slot_keys, bucket_rows, scope)
        end
    end
  end

  defp build_gvc_payload(range, bucket, slots, slot_keys, bucket_rows, scope) do
    grouped = group_gvc_rows(bucket_rows)
    device_raw_ids = Map.keys(grouped)
    baselines = fetch_gvc_baselines(device_raw_ids, range.from_utc)

    role_lookup =
      case scope do
        {:fleet_devices, eligible} ->
          Map.new(eligible, fn d -> {d.raw_id, device_role(d)} end)

        _ ->
          %{}
      end

    device_entries =
      Enum.map(grouped, fn {raw_id,
                            %{
                              name: name,
                              role: sql_role,
                              parent_raw_id: parent_raw_id,
                              slots: slot_map
                            }} ->
        baseline = Map.get(baselines, raw_id, empty_baseline())
        slot_vals = Map.values(slot_map)

        caps = %{
          has_ept_g?:
            not is_nil(baseline.ept_g) or Enum.any?(slot_vals, &(not is_nil(&1.ept_g_max))),
          has_ept_c?:
            not is_nil(baseline.ept_c) or Enum.any?(slot_vals, &(not is_nil(&1.ept_c_max))),
          has_ept?: not is_nil(baseline.ept) or Enum.any?(slot_vals, &(not is_nil(&1.ept_max))),
          has_phase_gen?:
            any_non_nil?([baseline.epa_g, baseline.epb_g, baseline.epc_g]) or
              Enum.any?(slot_vals, fn s ->
                any_non_nil?([s.epa_g_max, s.epb_g_max, s.epc_g_max])
              end),
          has_phase_con_bidir?:
            any_non_nil?([baseline.epa_c, baseline.epb_c, baseline.epc_c]) or
              Enum.any?(slot_vals, fn s ->
                any_non_nil?([s.epa_c_max, s.epb_c_max, s.epc_c_max])
              end),
          has_phase_con_unidir?:
            any_non_nil?([baseline.epa, baseline.epb, baseline.epc]) or
              Enum.any?(slot_vals, fn s ->
                any_non_nil?([s.epa_max, s.epb_max, s.epc_max])
              end)
        }

        role = Map.get(role_lookup, raw_id) || Device.resolve_role(sql_role, caps)

        gen_deltas =
          cond do
            caps.has_ept_g? ->
              compute_counter(slot_keys, slot_map, :ept_g_min, :ept_g_max, baseline.ept_g)

            role == :generation and caps.has_ept? ->
              compute_counter(slot_keys, slot_map, :ept_min, :ept_max, baseline.ept)

            true ->
              List.duplicate(nil, length(slot_keys))
          end

        con_deltas =
          cond do
            role == :bidirectional and caps.has_ept_c? ->
              compute_counter(slot_keys, slot_map, :ept_c_min, :ept_c_max, baseline.ept_c)

            role == :consumption and caps.has_ept? ->
              compute_counter(slot_keys, slot_map, :ept_min, :ept_max, baseline.ept)

            role == :consumption and caps.has_ept_c? ->
              compute_counter(slot_keys, slot_map, :ept_c_min, :ept_c_max, baseline.ept_c)

            true ->
              List.duplicate(nil, length(slot_keys))
          end

        phase_gen_deltas =
          if caps.has_phase_gen? do
            %{
              total: gen_deltas,
              phase_a:
                compute_counter(slot_keys, slot_map, :epa_g_min, :epa_g_max, baseline.epa_g),
              phase_b:
                compute_counter(slot_keys, slot_map, :epb_g_min, :epb_g_max, baseline.epb_g),
              phase_c:
                compute_counter(slot_keys, slot_map, :epc_g_min, :epc_g_max, baseline.epc_g)
            }
          else
            nil
          end

        phase_con_deltas =
          cond do
            caps.has_phase_con_bidir? ->
              %{
                total: con_deltas,
                phase_a:
                  compute_counter(slot_keys, slot_map, :epa_c_min, :epa_c_max, baseline.epa_c),
                phase_b:
                  compute_counter(slot_keys, slot_map, :epb_c_min, :epb_c_max, baseline.epb_c),
                phase_c:
                  compute_counter(slot_keys, slot_map, :epc_c_min, :epc_c_max, baseline.epc_c)
              }

            caps.has_phase_con_unidir? and role != :generation ->
              %{
                total: con_deltas,
                phase_a: compute_counter(slot_keys, slot_map, :epa_min, :epa_max, baseline.epa),
                phase_b: compute_counter(slot_keys, slot_map, :epb_min, :epb_max, baseline.epb),
                phase_c: compute_counter(slot_keys, slot_map, :epc_min, :epc_max, baseline.epc)
              }

            true ->
              nil
          end

        %{
          raw_id: raw_id,
          name: name,
          role: role,
          parent_raw_id: parent_raw_id,
          caps: caps,
          slot_counts: Map.new(slot_map, fn {k, v} -> {k, v.count} end),
          gen: gen_deltas,
          con: con_deltas,
          phase_gen: phase_gen_deltas,
          phase_con: phase_con_deltas
        }
      end)

    fleet_scope? = not match?({:single, _}, scope)
    active_raw_ids = MapSet.new(device_entries, & &1.raw_id)

    {submeters, top_level_entries} =
      if fleet_scope? do
        Enum.split_with(device_entries, fn d ->
          is_binary(d.parent_raw_id) and MapSet.member?(active_raw_ids, d.parent_raw_id)
        end)
      else
        {[], device_entries}
      end

    {gen_entries, con_entries, source_mode} =
      select_gvc_contributors(top_level_entries, scope)

    overlay_submeters =
      if fleet_scope? and source_mode == "grid_exchange" do
        Enum.filter(submeters, &(&1.role == :consumption))
      else
        []
      end

    has_submeter? = overlay_submeters != []

    submeter_label =
      case overlay_submeters do
        [single] -> single.name
        _ -> nil
      end

    contributing_ids =
      MapSet.new(Enum.map(gen_entries ++ con_entries, & &1.raw_id))

    contributing_entries =
      Enum.filter(top_level_entries, &MapSet.member?(contributing_ids, &1.raw_id))

    points =
      slots
      |> Enum.with_index()
      |> Enum.map(fn {slot, idx} ->
        has_reading? =
          Enum.any?(contributing_entries, fn d ->
            Map.get(d.slot_counts, slot.start_ms, 0) > 0
          end)

        has_sub_reading? =
          has_submeter? and
            Enum.any?(overlay_submeters, fn d ->
              Map.get(d.slot_counts, slot.start_ms, 0) > 0
            end)

        base_point =
          if has_reading? do
            gen_val = sum_slot_index(gen_entries, :gen, idx)
            con_val = sum_slot_index(con_entries, :con, idx)

            %{
              t: slot.start_ms,
              end_ms: slot.end_ms,
              label: slot.label,
              full_label: slot.full_label,
              generation: gen_val,
              consumption: con_val,
              balance: Float.round(gen_val - con_val, 3)
            }
          else
            %{
              t: slot.start_ms,
              end_ms: slot.end_ms,
              label: slot.label,
              full_label: slot.full_label,
              generation: nil,
              consumption: nil,
              balance: nil
            }
          end

        if has_submeter? do
          sub_val =
            if has_sub_reading?, do: sum_slot_index(overlay_submeters, :con, idx), else: nil

          Map.put(base_point, :submeter, sub_val)
        else
          base_point
        end
      end)

    total_gen =
      points
      |> Enum.reduce(0.0, fn p, acc ->
        if is_number(p.generation), do: acc + p.generation, else: acc
      end)
      |> Float.round(3)

    total_con =
      points
      |> Enum.reduce(0.0, fn p, acc ->
        if is_number(p.consumption), do: acc + p.consumption, else: acc
      end)
      |> Float.round(3)

    totals =
      %{
        generation_kwh: total_gen,
        consumption_kwh: total_con,
        balance_kwh: Float.round(total_gen - total_con, 3)
      }
      |> then(fn base ->
        if has_submeter? do
          total_sub =
            points
            |> Enum.reduce(0.0, fn p, acc ->
              case Map.get(p, :submeter) do
                v when is_number(v) -> acc + v
                _ -> acc
              end
            end)
            |> Float.round(3)

          Map.put(base, :submeter_kwh, total_sub)
        else
          base
        end
      end)

    # Per-phase energy projections (only when a single contributing device provides per-phase counters;
    # falls back to a single downstream submeter when the upstream bidirectional meter has no per-phase consumption)
    phase_gen =
      case Enum.filter(gen_entries, &(not is_nil(&1.phase_gen))) do
        [single] -> build_phase_energy_view(slots, single.slot_counts, single.phase_gen)
        _ -> nil
      end

    phase_con =
      case Enum.filter(con_entries, &(not is_nil(&1.phase_con))) do
        [single] ->
          build_phase_energy_view(slots, single.slot_counts, single.phase_con)

        [] ->
          case Enum.filter(overlay_submeters, &(not is_nil(&1.phase_con))) do
            [single] -> build_phase_energy_view(slots, single.slot_counts, single.phase_con)
            _ -> nil
          end

        _ ->
          nil
      end

    has_comparison? =
      case scope do
        {:single, _} ->
          Enum.any?(contributing_entries, fn d ->
            d.role in [:bidirectional, :generation] or (d.caps.has_ept_g? and d.caps.has_ept_c?)
          end)

        _ ->
          true
      end

    show_phase_gen? =
      not is_nil(phase_gen) or (fleet_scope? and not is_nil(phase_con))

    available_views =
      []
      |> maybe_append("comparison", has_comparison? or (is_nil(phase_gen) and is_nil(phase_con)))
      |> maybe_append("phase_gen", show_phase_gen?)
      |> maybe_append("phase_con", not is_nil(phase_con))

    default_view =
      cond do
        has_comparison? -> "comparison"
        not is_nil(phase_con) -> "phase_con"
        not is_nil(phase_gen) -> "phase_gen"
        true -> "comparison"
      end

    %{
      from_ms: DateTime.to_unix(range.from_utc, :millisecond),
      to_ms: DateTime.to_unix(range.to_utc, :millisecond),
      timezone: range.timezone,
      is_live: not range.pinned?,
      pinned: range.pinned?,
      granularity: bucket.granularity,
      bucket_label: bucket.label,
      source_mode: source_mode,
      has_submeter: has_submeter?,
      submeter_label: submeter_label,
      available_views: available_views,
      default_view: default_view,
      totals: totals,
      points: points,
      phase_gen: phase_gen,
      phase_con: phase_con
    }
  end

  defp select_gvc_contributors(device_entries, {:single, _}) do
    case device_entries do
      [%{role: :bidirectional} = d] -> {[d], [d], "grid_exchange"}
      [%{role: :generation} = d] -> {[d], [], "gross_generation"}
      [%{role: :consumption} = d] -> {[], [d], "load_consumption"}
      _ -> {[], [], "grid_exchange"}
    end
  end

  defp select_gvc_contributors(device_entries, _fleet_scope) do
    bidir = Enum.filter(device_entries, &(&1.role == :bidirectional))
    gen = Enum.filter(device_entries, &(&1.role == :generation))
    con = Enum.filter(device_entries, &(&1.role == :consumption))

    cond do
      bidir != [] ->
        # Never sum unidirectional load meters on top of bidirectional grid-entrance meters
        {bidir ++ gen, bidir, "grid_exchange"}

      gen != [] and con != [] ->
        {gen, con, "generation_vs_load"}

      gen != [] ->
        {gen, [], "gross_generation"}

      true ->
        {[], con, "load_consumption"}
    end
  end

  defp build_phase_energy_view(slots, slot_counts, phase_deltas) do
    slot_pts =
      slots
      |> Enum.with_index()
      |> Enum.map(fn {slot, idx} ->
        if Map.get(slot_counts, slot.start_ms, 0) > 0 do
          a = round_or_nil(Enum.at(phase_deltas.phase_a, idx))
          b = round_or_nil(Enum.at(phase_deltas.phase_b, idx))
          c = round_or_nil(Enum.at(phase_deltas.phase_c, idx))

          total =
            case Enum.at(phase_deltas.total, idx) do
              v when is_number(v) -> Float.round(v * 1.0, 3)
              _ -> sum_nullable_numbers([a, b, c])
            end

          %{
            t: slot.start_ms,
            end_ms: slot.end_ms,
            label: slot.label,
            full_label: slot.full_label,
            total: total,
            phase_a: a,
            phase_b: b,
            phase_c: c
          }
        else
          %{
            t: slot.start_ms,
            end_ms: slot.end_ms,
            label: slot.label,
            full_label: slot.full_label,
            total: nil,
            phase_a: nil,
            phase_b: nil,
            phase_c: nil
          }
        end
      end)

    active_keys =
      [:total, :phase_a, :phase_b, :phase_c]
      |> Enum.filter(fn key ->
        Enum.any?(slot_pts, fn p ->
          val = Map.get(p, key)
          is_number(val) and (key == :total or val > 0.0)
        end)
      end)
      |> case do
        [:total] ->
          # Include any non-nil phase series even if deltas were 0.0 in this window
          [:total | Enum.filter([:phase_a, :phase_b, :phase_c], &any_present_key?(slot_pts, &1))]

        other ->
          other
      end

    totals =
      Map.new(active_keys, fn key ->
        sum =
          slot_pts
          |> Enum.reduce(0.0, fn p, acc ->
            case Map.get(p, key) do
              v when is_number(v) -> acc + v
              _ -> acc
            end
          end)
          |> Float.round(3)

        {Atom.to_string(key), sum}
      end)

    %{
      series_keys: Enum.map(active_keys, &Atom.to_string/1),
      totals: totals,
      points: slot_pts
    }
  end

  defp any_present_key?(pts, key), do: Enum.any?(pts, &is_number(Map.get(&1, key)))

  defp sum_nullable_numbers(list) do
    nums = Enum.filter(list, &is_number/1)
    if nums == [], do: nil, else: Float.round(Enum.sum(nums) * 1.0, 3)
  end

  defp compute_counter(slot_keys, slot_map, min_key, max_key, baseline) do
    stats = build_counter_stats(slot_map, min_key, max_key)
    DailyOverview.compute_slot_counter_deltas(slot_keys, stats, baseline)
  end

  defp sum_slot_index(entries, field, idx) do
    entries
    |> Enum.reduce(0.0, fn entry, acc ->
      case Enum.at(Map.fetch!(entry, field), idx) do
        v when is_number(v) -> acc + v
        _ -> acc
      end
    end)
    |> Float.round(3)
  end

  defp maybe_append(list, _item, false), do: list
  defp maybe_append(list, item, true), do: list ++ [item]

  defp gvc_bucket_spec(%TimeRange{} = range) do
    span = TimeRange.span_seconds(range)

    cond do
      span <= 7_200 ->
        %{mode: :epoch, seconds: 300, granularity: "5m", label: "5m"}

      span <= 21_600 ->
        %{mode: :epoch, seconds: 900, granularity: "15m", label: "15m"}

      span <= 172_800 ->
        %{mode: :hourly, seconds: 3_600, granularity: "hourly", label: "1h"}

      true ->
        %{mode: :daily, seconds: 86_400, granularity: "daily", label: "1d"}
    end
  end

  defp generate_gvc_slots(%TimeRange{} = range, %{mode: :epoch, seconds: step_s}) do
    {:ok, %{rows: rows}} =
      Repo.query(
        """
        WITH bounds AS (
          SELECT
            to_timestamp((FLOOR(EXTRACT(EPOCH FROM $1::timestamptz) / $4::double precision)::bigint) * $4::bigint) AS first_slot,
            $2::timestamptz AS end_utc
        ),
        series AS (
          SELECT generate_series(first_slot, end_utc, make_interval(secs => $4)) AS slot_utc
          FROM bounds
        )
        SELECT
          (EXTRACT(EPOCH FROM slot_utc)::bigint * 1000)::bigint AS start_ms,
          ((EXTRACT(EPOCH FROM slot_utc)::bigint + $4::bigint) * 1000)::bigint AS end_ms,
          to_char(slot_utc AT TIME ZONE $3, 'HH24:MI') AS label,
          to_char(slot_utc AT TIME ZONE $3, 'DD/MM HH24:MI') || ' – ' ||
            to_char((slot_utc + make_interval(secs => $4)) AT TIME ZONE $3, 'HH24:MI') AS full_label
        FROM series
        WHERE #{if range.end_exclusive?, do: "slot_utc < (SELECT end_utc FROM bounds)", else: "slot_utc <= (SELECT end_utc FROM bounds)"}
        ORDER BY start_ms ASC
        """,
        [range.from_utc, range.to_utc, range.timezone, step_s]
      )

    Enum.map(rows, fn [start_ms, end_ms, label, full_label] ->
      %{
        start_ms: to_int!(start_ms),
        end_ms: to_int!(end_ms),
        label: label,
        full_label: full_label
      }
    end)
  end

  defp generate_gvc_slots(%TimeRange{} = range, %{mode: :hourly}) do
    upper_op = if range.end_exclusive?, do: "<", else: "<="

    {:ok, %{rows: rows}} =
      Repo.query(
        """
        WITH bounds AS (
          SELECT
            date_trunc('hour', $1::timestamptz AT TIME ZONE $3) AS first_local,
            ($2::timestamptz AT TIME ZONE $3) AS end_local
        ),
        series AS (
          SELECT generate_series(first_local, end_local, interval '1 hour') AS slot_local
          FROM bounds
        )
        SELECT
          (EXTRACT(EPOCH FROM (slot_local AT TIME ZONE $3))::bigint * 1000)::bigint AS start_ms,
          (EXTRACT(EPOCH FROM ((slot_local + interval '1 hour') AT TIME ZONE $3))::bigint * 1000)::bigint AS end_ms,
          to_char(slot_local, 'HH24:MI') AS label,
          to_char(slot_local, 'DD/MM HH24:MI') || ' – ' ||
            to_char(slot_local + interval '1 hour', 'HH24:MI') AS full_label
        FROM series
        WHERE slot_local #{upper_op} (SELECT end_local FROM bounds)
        ORDER BY start_ms ASC
        """,
        [range.from_utc, range.to_utc, range.timezone]
      )

    Enum.map(rows, fn [start_ms, end_ms, label, full_label] ->
      %{
        start_ms: to_int!(start_ms),
        end_ms: to_int!(end_ms),
        label: label,
        full_label: full_label
      }
    end)
  end

  defp generate_gvc_slots(%TimeRange{} = range, %{mode: :daily}) do
    upper_op = if range.end_exclusive?, do: "<", else: "<="

    {:ok, %{rows: rows}} =
      Repo.query(
        """
        WITH bounds AS (
          SELECT
            date_trunc('day', $1::timestamptz AT TIME ZONE $3) AS first_local,
            ($2::timestamptz AT TIME ZONE $3) AS end_local
        ),
        series AS (
          SELECT generate_series(first_local, end_local, interval '1 day') AS slot_local
          FROM bounds
        )
        SELECT
          (EXTRACT(EPOCH FROM (slot_local AT TIME ZONE $3))::bigint * 1000)::bigint AS start_ms,
          (EXTRACT(EPOCH FROM ((slot_local + interval '1 day') AT TIME ZONE $3))::bigint * 1000)::bigint AS end_ms,
          to_char(slot_local, 'DD/MM') AS label,
          to_char(slot_local, 'DD/MM/YYYY') AS full_label
        FROM series
        WHERE slot_local #{upper_op} (SELECT end_local FROM bounds)
        ORDER BY start_ms ASC
        """,
        [range.from_utc, range.to_utc, range.timezone]
      )

    Enum.map(rows, fn [start_ms, end_ms, label, full_label] ->
      %{
        start_ms: to_int!(start_ms),
        end_ms: to_int!(end_ms),
        label: label,
        full_label: full_label
      }
    end)
  end

  defp fetch_gvc_bucket_rows(%TimeRange{} = range, bucket, scope) do
    upper_op = if range.end_exclusive?, do: "<", else: "<="

    {bucket_expr, base_params} =
      case bucket.mode do
        :epoch ->
          {
            "(((FLOOR(EXTRACT(EPOCH FROM (r.inserted_at AT TIME ZONE 'UTC')) / $3::double precision)::bigint) * $3::bigint) * 1000)::bigint",
            [range.from_utc, range.to_utc, bucket.seconds]
          }

        :hourly ->
          {
            "(EXTRACT(EPOCH FROM (date_trunc('hour', (r.inserted_at AT TIME ZONE 'UTC') AT TIME ZONE $3) AT TIME ZONE $3))::bigint * 1000)::bigint",
            [range.from_utc, range.to_utc, range.timezone]
          }

        :daily ->
          {
            "(EXTRACT(EPOCH FROM (date_trunc('day', (r.inserted_at AT TIME ZONE 'UTC') AT TIME ZONE $3) AT TIME ZONE $3))::bigint * 1000)::bigint",
            [range.from_utc, range.to_utc, range.timezone]
          }
      end

    {device_filter, params} =
      case scope do
        {:single, raw_device_id} ->
          {"AND r.device_id = $4::uuid", base_params ++ [raw_device_id]}

        {:fleet_devices, eligible} ->
          raw_ids = Enum.map(eligible, & &1.raw_id)
          {"AND r.device_id = ANY($4::uuid[])", base_params ++ [raw_ids]}

        :fleet_all_included ->
          {"AND d.include_in_overview = TRUE", base_params}
      end

    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          r.device_id,
          d.name,
          d.role,
          d.parent_device_id,
          #{bucket_expr} AS slot_start_ms,
          COUNT(r.id)::bigint AS reading_count,
          MIN(r.ept_g)::double precision AS ept_g_min,
          MAX(r.ept_g)::double precision AS ept_g_max,
          MIN(r.ept_c)::double precision AS ept_c_min,
          MAX(r.ept_c)::double precision AS ept_c_max,
          MIN(r.ept)::double precision AS ept_min,
          MAX(r.ept)::double precision AS ept_max,
          MIN(r.epa_g)::double precision AS epa_g_min,
          MAX(r.epa_g)::double precision AS epa_g_max,
          MIN(r.epb_g)::double precision AS epb_g_min,
          MAX(r.epb_g)::double precision AS epb_g_max,
          MIN(r.epc_g)::double precision AS epc_g_min,
          MAX(r.epc_g)::double precision AS epc_g_max,
          MIN(r.epa_c)::double precision AS epa_c_min,
          MAX(r.epa_c)::double precision AS epa_c_max,
          MIN(r.epb_c)::double precision AS epb_c_min,
          MAX(r.epb_c)::double precision AS epb_c_max,
          MIN(r.epc_c)::double precision AS epc_c_min,
          MAX(r.epc_c)::double precision AS epc_c_max,
          MIN(r.epa)::double precision AS epa_min,
          MAX(r.epa)::double precision AS epa_max,
          MIN(r.epb)::double precision AS epb_min,
          MAX(r.epb)::double precision AS epb_max,
          MIN(r.epc)::double precision AS epc_min,
          MAX(r.epc)::double precision AS epc_max
        FROM readings r
        INNER JOIN devices d ON d.id = r.device_id
        WHERE r.inserted_at >= $1
          AND r.inserted_at #{upper_op} $2
          #{device_filter}
        GROUP BY r.device_id, d.name, d.role, d.parent_device_id, slot_start_ms
        ORDER BY r.device_id ASC, slot_start_ms ASC
        """,
        params
      )

    rows
  end

  defp group_gvc_rows(rows) do
    Enum.reduce(rows, %{}, fn [
                                raw_id,
                                name,
                                role,
                                parent_raw_id,
                                slot_start_ms,
                                count,
                                ept_g_min,
                                ept_g_max,
                                ept_c_min,
                                ept_c_max,
                                ept_min,
                                ept_max,
                                epa_g_min,
                                epa_g_max,
                                epb_g_min,
                                epb_g_max,
                                epc_g_min,
                                epc_g_max,
                                epa_c_min,
                                epa_c_max,
                                epb_c_min,
                                epb_c_max,
                                epc_c_min,
                                epc_c_max,
                                epa_min,
                                epa_max,
                                epb_min,
                                epb_max,
                                epc_min,
                                epc_max
                              ],
                              acc ->
      dev_acc =
        Map.get(acc, raw_id, %{
          name: name,
          role: Device.normalize_role(role),
          parent_raw_id: parent_raw_id,
          slots: %{}
        })

      entry = %{
        count: to_int!(count),
        ept_g_min: to_float_or_nil(ept_g_min),
        ept_g_max: to_float_or_nil(ept_g_max),
        ept_c_min: to_float_or_nil(ept_c_min),
        ept_c_max: to_float_or_nil(ept_c_max),
        ept_min: to_float_or_nil(ept_min),
        ept_max: to_float_or_nil(ept_max),
        epa_g_min: to_float_or_nil(epa_g_min),
        epa_g_max: to_float_or_nil(epa_g_max),
        epb_g_min: to_float_or_nil(epb_g_min),
        epb_g_max: to_float_or_nil(epb_g_max),
        epc_g_min: to_float_or_nil(epc_g_min),
        epc_g_max: to_float_or_nil(epc_g_max),
        epa_c_min: to_float_or_nil(epa_c_min),
        epa_c_max: to_float_or_nil(epa_c_max),
        epb_c_min: to_float_or_nil(epb_c_min),
        epb_c_max: to_float_or_nil(epb_c_max),
        epc_c_min: to_float_or_nil(epc_c_min),
        epc_c_max: to_float_or_nil(epc_c_max),
        epa_min: to_float_or_nil(epa_min),
        epa_max: to_float_or_nil(epa_max),
        epb_min: to_float_or_nil(epb_min),
        epb_max: to_float_or_nil(epb_max),
        epc_min: to_float_or_nil(epc_min),
        epc_max: to_float_or_nil(epc_max)
      }

      Map.put(acc, raw_id, %{
        dev_acc
        | slots: Map.put(dev_acc.slots, to_int!(slot_start_ms), entry)
      })
    end)
  end

  defp fetch_gvc_baselines([], _from_utc), do: %{}

  defp fetch_gvc_baselines(raw_ids, %DateTime{} = from_utc) do
    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          d.device_id,
          b.ept_g::double precision,
          b.ept_c::double precision,
          b.ept::double precision,
          b.epa_g::double precision,
          b.epb_g::double precision,
          b.epc_g::double precision,
          b.epa_c::double precision,
          b.epb_c::double precision,
          b.epc_c::double precision,
          b.epa::double precision,
          b.epb::double precision,
          b.epc::double precision
        FROM unnest($1::uuid[]) AS d(device_id)
        JOIN LATERAL (
          SELECT
            r.ept_g, r.ept_c, r.ept,
            r.epa_g, r.epb_g, r.epc_g,
            r.epa_c, r.epb_c, r.epc_c,
            r.epa, r.epb, r.epc
          FROM readings r
          WHERE r.device_id = d.device_id
            AND r.inserted_at < $2
          ORDER BY r.inserted_at DESC, r.id DESC
          LIMIT 1
        ) b ON true
        """,
        [raw_ids, from_utc]
      )

    Map.new(rows, fn [
                       raw_id,
                       ept_g,
                       ept_c,
                       ept,
                       epa_g,
                       epb_g,
                       epc_g,
                       epa_c,
                       epb_c,
                       epc_c,
                       epa,
                       epb,
                       epc
                     ] ->
      {raw_id,
       %{
         ept_g: to_float_or_nil(ept_g),
         ept_c: to_float_or_nil(ept_c),
         ept: to_float_or_nil(ept),
         epa_g: to_float_or_nil(epa_g),
         epb_g: to_float_or_nil(epb_g),
         epc_g: to_float_or_nil(epc_g),
         epa_c: to_float_or_nil(epa_c),
         epb_c: to_float_or_nil(epb_c),
         epc_c: to_float_or_nil(epc_c),
         epa: to_float_or_nil(epa),
         epb: to_float_or_nil(epb),
         epc: to_float_or_nil(epc)
       }}
    end)
  end

  defp empty_baseline do
    %{
      ept_g: nil,
      ept_c: nil,
      ept: nil,
      epa_g: nil,
      epb_g: nil,
      epc_g: nil,
      epa_c: nil,
      epb_c: nil,
      epc_c: nil,
      epa: nil,
      epb: nil,
      epc: nil
    }
  end

  defp build_counter_stats(slot_map, min_key, max_key) do
    Enum.reduce(slot_map, %{}, fn {slot_ms, entry}, acc ->
      case Map.get(entry, max_key) do
        max_val when is_number(max_val) ->
          Map.put(acc, slot_ms, %{min: Map.get(entry, min_key), max: max_val})

        _ ->
          acc
      end
    end)
  end

  # ============================================================================
  # Chart 3: Geração / Injeção — Potência Ativa e Reativa (W/kW + VAr/kVAr)
  # ============================================================================

  @doc """
  Returns an empty normalized payload for the Generation / Injection Active & Reactive Power chart.
  """
  def empty_generation_power_payload(%TimeRange{} = range, bucket_spec, opts \\ []) do
    %{
      from_ms: DateTime.to_unix(range.from_utc, :millisecond),
      to_ms: DateTime.to_unix(range.to_utc, :millisecond),
      timezone: range.timezone,
      is_live: not range.pinned?,
      pinned: range.pinned?,
      preset: range.preset || "",
      window_seconds: TimeRange.span_seconds(range),
      bucket_mode: Atom.to_string(bucket_spec.mode),
      bucket_seconds: bucket_spec.bucket_seconds,
      device_count: Keyword.get(opts, :device_count, 0),
      source_mode: Keyword.get(opts, :source_mode, "grid_injection"),
      points: []
    }
  end

  @doc """
  Projects normalized generation active power (`W`) and reactive power (`VAr`) from
  either pre-clamped `generation_points` tuples `[t, pt_gen, pt_abs, qt_gen, qt]`
  (returned by `Energy.list_telemetry_series/4`) or raw telemetry point maps `%{t, pt, qt}`.

  - `:bidirectional` role: `active_w = max(-pt, 0)` and `reactive_var` is gated to `pt < 0`
    (`nil` when `pt >= 0` so nighttime load reactive power does not pollute generation charts).
  - `:generation` role: `active_w = abs(pt)` and `reactive_var = qt` unconditionally.
  """
  def build_generation_power_from_points(points, %TimeRange{} = range, bucket_spec, opts \\ [])
      when is_list(points) do
    device_count = Keyword.get(opts, :device_count, 1)
    role = Keyword.get(opts, :role, :bidirectional)
    source_mode = if role == :generation, do: "gross_generation", else: "grid_injection"

    projected =
      points
      |> Enum.reduce([], fn item, acc ->
        {t, active_w, reactive_var} =
          case item do
            [t, pt_gen, pt_abs, qt_gen, qt] ->
              if role == :generation do
                {t, round_nullable(pt_abs), round_nullable(qt)}
              else
                {t, round_nullable(pt_gen), round_nullable(qt_gen)}
              end

            %{} = p ->
              pt = Map.get(p, :pt)
              qt = Map.get(p, :qt)

              if role == :generation do
                a = if is_number(pt), do: clamp_non_neg(abs(pt)), else: nil
                {p.t, a, round_nullable(qt)}
              else
                a = if is_number(pt), do: clamp_non_neg(-pt), else: nil
                q = if is_number(pt) and pt < 0, do: round_nullable(qt), else: nil
                {p.t, a, q}
              end
          end

        if is_nil(active_w) and is_nil(reactive_var) do
          acc
        else
          [[t, active_w, reactive_var] | acc]
        end
      end)
      |> Enum.reverse()

    %{
      from_ms: DateTime.to_unix(range.from_utc, :millisecond),
      to_ms: DateTime.to_unix(range.to_utc, :millisecond),
      timezone: range.timezone,
      is_live: not range.pinned?,
      pinned: range.pinned?,
      preset: range.preset || "",
      window_seconds: TimeRange.span_seconds(range),
      bucket_mode: Atom.to_string(bucket_spec.mode),
      bucket_seconds: bucket_spec.bucket_seconds,
      device_count: device_count,
      source_mode: source_mode,
      points: projected
    }
  end

  @doc """
  Loads fleet-wide generation active & reactive power aggregated across all included
  bidirectional and dedicated generation meters (`AVG` clamp-before-average per device per bucket,
  then `SUM` across devices).
  """
  def load_overview_generation_power(classified_devices, %TimeRange{} = range, bucket_spec)
      when is_list(classified_devices) do
    eligible = Enum.filter(classified_devices, &Map.get(&1, :include_in_overview, true))
    devs = Enum.filter(eligible, &(device_role(&1) in [:bidirectional, :generation]))
    has_bidir? = Enum.any?(devs, &(device_role(&1) == :bidirectional))
    source_mode = if has_bidir?, do: "grid_injection", else: "gross_generation"

    case devs do
      [] ->
        %{
          device_count: 0,
          payload:
            empty_generation_power_payload(range, bucket_spec,
              device_count: 0,
              source_mode: "grid_injection"
            )
        }

      [single_dev] when bucket_spec.mode == :raw ->
        upper_op = if range.end_exclusive?, do: "<", else: "<="
        is_dedicated_gen? = device_role(single_dev) == :generation

        {active_expr, reactive_expr} =
          if is_dedicated_gen? do
            {"ABS(r.pt)::double precision", "r.qt::double precision"}
          else
            {
              "CASE WHEN r.pt IS NOT NULL THEN GREATEST(-r.pt, 0.0) END::double precision",
              "CASE WHEN r.pt < 0 THEN r.qt END::double precision"
            }
          end

        {:ok, %{rows: rows}} =
          Repo.query(
            """
            SELECT
              ((EXTRACT(EPOCH FROM (r.inserted_at AT TIME ZONE 'UTC'))::bigint) * 1000)::bigint AS t_ms,
              #{active_expr} AS active_w,
              #{reactive_expr} AS reactive_var
            FROM (
              SELECT id, inserted_at, pt, qt
              FROM readings
              WHERE device_id = $1::uuid
                AND inserted_at >= $2
                AND inserted_at #{upper_op} $3
                AND (pt IS NOT NULL OR qt IS NOT NULL)
              ORDER BY inserted_at DESC, id DESC
              LIMIT $4
            ) r
            ORDER BY r.inserted_at ASC, r.id ASC
            """,
            [single_dev.raw_id, range.from_utc, range.to_utc, @raw_limit]
          )

        points =
          Enum.map(rows, fn [t_ms, active_w, reactive_var] ->
            [to_int!(t_ms), round_nullable(active_w), round_nullable(reactive_var)]
          end)

        %{
          device_count: 1,
          payload: %{
            from_ms: DateTime.to_unix(range.from_utc, :millisecond),
            to_ms: DateTime.to_unix(range.to_utc, :millisecond),
            timezone: range.timezone,
            is_live: not range.pinned?,
            pinned: range.pinned?,
            preset: range.preset || "",
            window_seconds: TimeRange.span_seconds(range),
            bucket_mode: "raw",
            bucket_seconds: 0,
            device_count: 1,
            source_mode: source_mode,
            points: points
          }
        }

      _ ->
        raw_ids = Enum.map(devs, & &1.raw_id)

        dedicated_gen_ids =
          devs
          |> Enum.filter(&(device_role(&1) == :generation))
          |> Enum.map(& &1.raw_id)

        upper_op = if range.end_exclusive?, do: "<", else: "<="
        effective_bucket_s = max(bucket_spec.bucket_seconds, 15)

        {:ok, %{rows: rows}} =
          Repo.query(
            """
            WITH per_device AS (
              SELECT
                r.device_id,
                (((FLOOR(EXTRACT(EPOCH FROM (r.inserted_at AT TIME ZONE 'UTC')) / $4::double precision)::bigint) * $4::bigint) * 1000)::bigint AS bucket_t_ms,
                CASE
                  WHEN r.device_id = ANY($5::uuid[]) THEN
                    AVG(ABS(r.pt)) FILTER (WHERE r.pt IS NOT NULL)
                  ELSE
                    AVG(GREATEST(-r.pt, 0.0)) FILTER (WHERE r.pt IS NOT NULL)
                END::double precision AS avg_gen_pt,
                CASE
                  WHEN r.device_id = ANY($5::uuid[]) THEN
                    AVG(r.qt) FILTER (WHERE r.qt IS NOT NULL)
                  ELSE
                    AVG(r.qt) FILTER (WHERE r.pt < 0 AND r.qt IS NOT NULL)
                END::double precision AS avg_gen_qt
              FROM readings r
              WHERE r.device_id = ANY($1::uuid[])
                AND r.inserted_at >= $2
                AND r.inserted_at #{upper_op} $3
                AND (r.pt IS NOT NULL OR r.qt IS NOT NULL)
              GROUP BY r.device_id, bucket_t_ms
            )
            SELECT
              bucket_t_ms,
              SUM(avg_gen_pt)::double precision AS active_w,
              SUM(avg_gen_qt)::double precision AS reactive_var
            FROM per_device
            GROUP BY bucket_t_ms
            ORDER BY bucket_t_ms ASC
            """,
            [raw_ids, range.from_utc, range.to_utc, effective_bucket_s, dedicated_gen_ids]
          )

        points =
          Enum.map(rows, fn [t_ms, active_w, reactive_var] ->
            [to_int!(t_ms), round_nullable(active_w), round_nullable(reactive_var)]
          end)

        %{
          device_count: length(devs),
          payload: %{
            from_ms: DateTime.to_unix(range.from_utc, :millisecond),
            to_ms: DateTime.to_unix(range.to_utc, :millisecond),
            timezone: range.timezone,
            is_live: not range.pinned?,
            pinned: range.pinned?,
            preset: range.preset || "",
            window_seconds: TimeRange.span_seconds(range),
            bucket_mode: "avg",
            bucket_seconds: effective_bucket_s,
            device_count: length(devs),
            source_mode: source_mode,
            points: points
          }
        }
    end
  end

  # ============================================================================
  # Helpers
  # ============================================================================

  defp device_role(%{role: role}) when role in [:bidirectional, :generation, :consumption],
    do: role

  defp device_role(%{mode: :bidirectional}), do: :bidirectional
  defp device_role(%{mode: :generation}), do: :generation
  defp device_role(_), do: :consumption

  defp any_non_nil?(list), do: Enum.any?(list, &(not is_nil(&1)))

  defp clamp_non_neg(val) when is_number(val), do: Float.round(max(val * 1.0, 0.0), 2)
  defp clamp_non_neg(_), do: 0.0

  defp round_nullable(nil), do: nil
  defp round_nullable(val) when is_number(val), do: Float.round(val * 1.0, 2)

  defp round_or_nil(nil), do: nil
  defp round_or_nil(val) when is_number(val), do: Float.round(val * 1.0, 3)

  defp to_float_or_nil(nil), do: nil
  defp to_float_or_nil(val) when is_number(val), do: val * 1.0
  defp to_float_or_nil(%Decimal{} = d), do: Decimal.to_float(d)

  defp to_int!(val) when is_integer(val), do: val
  defp to_int!(%Decimal{} = d), do: Decimal.to_integer(d)
  defp to_int!(val) when is_float(val), do: round(val)
end
