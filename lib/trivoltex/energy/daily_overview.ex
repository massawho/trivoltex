defmodule Trivoltex.Energy.DailyOverview do
  @moduledoc """
  Wiring-agnostic daily analytics and SQL aggregations across all active meters
  for a single local calendar day (`00:00:00` to `23:59:59`).

  Core invariants:
  - Uses existing `devices` and `readings` tables without schema changes.
  - Never sums or subtracts `pt` or `kWh` across different meters.
  - Auto-classifies each active device purely from its day readings:
    `:bidirectional` if any `ept_g` or `ept_c` value is non-nil; `:unidirectional` otherwise.
  - Slices day boundaries, 5-minute power buckets, and local hourly energy deltas
    using the requested IANA timezone (falling back safely to `"America/Sao_Paulo"`).
  """

  import Ecto.Query, warn: false

  alias Trivoltex.Energy.AnalyticsCharts
  alias Trivoltex.Energy.Device
  alias Trivoltex.Energy.TimeRange
  alias Trivoltex.Repo

  @default_timezone "America/Sao_Paulo"
  @bucket_minutes 5
  @buckets_per_day div(24 * 60, @bucket_minutes)
  @hours_per_day 24
  @max_timezone_length 64

  @unidirectional_palette [
    %{key: "sky", css_var: "--tv-meter-0", hex_light: "#0284c7", hex_dark: "#38bdf8"},
    %{key: "indigo", css_var: "--tv-meter-1", hex_light: "#4f46e5", hex_dark: "#818cf8"},
    %{key: "violet", css_var: "--tv-meter-2", hex_light: "#7c3aed", hex_dark: "#a78bfa"},
    %{key: "cyan", css_var: "--tv-meter-3", hex_light: "#0891b2", hex_dark: "#22d3ee"},
    %{key: "fuchsia", css_var: "--tv-meter-4", hex_light: "#a21caf", hex_dark: "#e879f9"},
    %{key: "rose", css_var: "--tv-meter-5", hex_light: "#be123c", hex_dark: "#fb7185"}
  ]

  def default_timezone, do: @default_timezone
  def bucket_minutes, do: @bucket_minutes
  def buckets_per_day, do: @buckets_per_day

  @doc """
  Validates an IANA timezone string against PostgreSQL's `pg_timezone_names`.
  Returns `@default_timezone` when missing or invalid.
  """
  def normalize_timezone(tz) when is_binary(tz) do
    trimmed = String.trim(tz)

    if trimmed != "" and byte_size(trimmed) <= @max_timezone_length and
         Regex.match?(~r/^[A-Za-z0-9_+\-\/]+$/, trimmed) do
      case Repo.query("SELECT name FROM pg_timezone_names WHERE name = $1 LIMIT 1", [trimmed]) do
        {:ok, %{rows: [[valid_name]]}} -> valid_name
        _ -> @default_timezone
      end
    else
      @default_timezone
    end
  end

  def normalize_timezone(_), do: @default_timezone

  @doc """
  Returns the current local calendar date for `timezone`.
  """
  def local_today(timezone \\ @default_timezone) do
    tz = normalize_timezone(timezone)

    case Repo.query("SELECT (now() AT TIME ZONE $1)::date", [tz]) do
      {:ok, %{rows: [[%Date{} = today]]}} -> today
      _ -> Date.utc_today()
    end
  end

  @doc """
  Computes exact UTC bounds `[day_start_utc, day_end_utc)` for `date` in `timezone`,
  plus the current local calendar date in `timezone`.
  """
  def day_bounds(%Date{} = date, timezone \\ @default_timezone) do
    tz = normalize_timezone(timezone)

    {:ok, %{rows: [[day_start_utc, day_end_utc, local_today]]}} =
      Repo.query(
        """
        SELECT
          (($1::date::timestamp AT TIME ZONE $2) AT TIME ZONE 'UTC') AS day_start_utc,
          ((($1::date + interval '1 day')::timestamp AT TIME ZONE $2) AT TIME ZONE 'UTC') AS day_end_utc,
          (now() AT TIME ZONE $2)::date AS local_today
        """,
        [date, tz]
      )

    %{
      timezone: tz,
      date: date,
      day_start_utc: to_utc_datetime!(day_start_utc),
      day_end_utc: to_utc_datetime!(day_end_utc),
      local_today: local_today
    }
  end

  @doc """
  Parses an ISO `YYYY-MM-DD` date string, falling back to `fallback_date`.
  """
  def parse_date(date_str, %Date{} = fallback_date) when is_binary(date_str) do
    case Date.from_iso8601(String.trim(date_str)) do
      {:ok, date} -> {date, true}
      _ -> {fallback_date, false}
    end
  end

  def parse_date(_, %Date{} = fallback_date), do: {fallback_date, false}

  @doc """
  Builds the complete daily overview projection for `date` in `timezone`.

  Returns:
  - `:date`, `:timezone`, `:local_today`, `:viewing_today?`
  - `:day_start_utc`, `:day_end_utc`, `:last_reading_at`
  - `:devices` — active devices for the day, auto-classified with per-device daily summary cards
  - `:power_chart` — JSON-ready 5-minute bucketed `pt` series per device (`0..287`)
  - `:hourly_chart` — JSON-ready 24-hour (`0..23`) grouped `kWh` delta series per device
  """
  def load(%Date{} = date, opts \\ []) do
    timezone = Keyword.get(opts, :timezone, @default_timezone)
    bounds = day_bounds(date, timezone)
    tz = bounds.timezone

    raw_devices = fetch_active_devices(bounds.day_start_utc, bounds.day_end_utc)

    if raw_devices == [] do
      empty_overview(bounds)
    else
      classified = classify_and_order_devices(raw_devices)
      device_ids = Enum.map(classified, & &1.raw_id)

      baselines = fetch_pre_day_baselines(device_ids, bounds.day_start_utc)
      power_rows = fetch_power_buckets(bounds.day_start_utc, bounds.day_end_utc, tz)
      hourly_rows = fetch_hourly_counters(bounds.day_start_utc, bounds.day_end_utc, tz)

      power_by_device = group_power_rows(power_rows)
      hourly_by_device = group_hourly_rows(hourly_rows)

      devices_with_metrics =
        Enum.map(classified, fn dev ->
          baseline = Map.get(baselines, dev.id)
          hour_map = Map.get(hourly_by_device, dev.id, %{})
          power_map = Map.get(power_by_device, dev.id, %{})

          hourly_deltas = compute_device_hourly_deltas(dev.mode, hour_map, baseline)
          daily_summary = compute_device_daily_summary(dev.mode, hourly_deltas)

          dev
          |> Map.delete(:raw_id)
          |> Map.put(:hourly_deltas, hourly_deltas)
          |> Map.put(:summary, daily_summary)
          |> Map.put(:power_buckets, power_map)
        end)

      last_reading_at =
        devices_with_metrics
        |> Enum.map(& &1.last_reading_at)
        |> Enum.reject(&is_nil/1)
        |> Enum.max(DateTime, fn -> nil end)

      %{
        date: date,
        timezone: tz,
        local_today: bounds.local_today,
        viewing_today?: Date.compare(date, bounds.local_today) == :eq,
        day_start_utc: bounds.day_start_utc,
        day_end_utc: bounds.day_end_utc,
        last_reading_at: last_reading_at,
        devices: Enum.map(devices_with_metrics, &Map.delete(&1, :power_buckets)),
        power_chart: build_power_chart_payload(devices_with_metrics, bounds),
        hourly_chart: build_hourly_chart_payload(devices_with_metrics, bounds)
      }
    end
  end

  @doc """
  Builds a multi-device overview projection for any `%TimeRange{}` with:
  - Adaptive SQL power bucketing (`Raw`, `1m`, `5m`, `30m`, `2h` AVG)
  - Adaptive energy delta bar grouping (`:hourly` when `<= 48h`, `:daily` when `> 48h`)
  - Exact per-device energy summary cards scoped strictly to `[from_utc, to_utc]`
  """
  def load_range(%TimeRange{} = range, opts \\ []) do
    tz = range.timezone
    bucket_spec = TimeRange.bucket_spec(range)
    energy_granularity = TimeRange.energy_granularity(range)
    local_today = TimeRange.local_today(tz)
    inactive_voltage_v = Keyword.get(opts, :inactive_voltage_v, 5.0)

    slots =
      generate_energy_slots(
        range.from_utc,
        range.to_utc,
        tz,
        energy_granularity,
        range.end_exclusive?
      )

    slot_keys = Enum.map(slots, & &1.start_ms)

    raw_devices =
      fetch_active_devices_in_range(range.from_utc, range.to_utc, range.end_exclusive?)

    {included_devices, excluded_devices} =
      Enum.split_with(raw_devices, &Map.get(&1, :include_in_overview, true))

    excluded_active_count = length(excluded_devices)

    if included_devices == [] do
      empty_range_overview(
        range,
        local_today,
        bucket_spec,
        energy_granularity,
        slots,
        excluded_active_count
      )
    else
      classified = classify_and_order_devices(included_devices)
      device_ids = Enum.map(classified, & &1.raw_id)

      baselines = fetch_pre_day_baselines(device_ids, range.from_utc)

      power_rows =
        fetch_adaptive_power_series(
          range.from_utc,
          range.to_utc,
          bucket_spec,
          range.end_exclusive?,
          device_ids
        )

      slot_rows =
        fetch_slot_counters(
          range.from_utc,
          range.to_utc,
          tz,
          energy_granularity,
          range.end_exclusive?,
          device_ids
        )

      power_by_device = group_adaptive_power_rows(power_rows)
      slots_by_device = group_slot_rows(slot_rows)

      devices_with_metrics =
        Enum.map(classified, fn dev ->
          baseline = Map.get(baselines, dev.id)
          slot_map = Map.get(slots_by_device, dev.id, %{})
          power_points = Map.get(power_by_device, dev.id, [])

          slot_deltas = compute_device_slot_deltas(dev.mode, slot_keys, slot_map, baseline)
          summary = compute_device_daily_summary(dev.mode, slot_deltas)

          dev
          |> Map.delete(:raw_id)
          |> Map.put(:slot_deltas, slot_deltas)
          |> Map.put(:summary, summary)
          |> Map.put(:power_points, power_points)
        end)

      last_reading_at =
        devices_with_metrics
        |> Enum.map(& &1.last_reading_at)
        |> Enum.reject(&is_nil/1)
        |> Enum.max(DateTime, fn -> nil end)

      consumption_chart =
        AnalyticsCharts.load_overview_consumption(classified, range, bucket_spec,
          inactive_voltage_v: inactive_voltage_v
        )

      gen_vs_con_chart =
        AnalyticsCharts.load_generation_vs_consumption(range, devices: classified)

      %{device_count: generation_device_count, payload: generation_power_chart} =
        AnalyticsCharts.load_overview_generation_power(classified, range, bucket_spec)

      %{
        range: range,
        timezone: tz,
        local_today: local_today,
        viewing_today?: range.preset == "today" and not range.pinned?,
        is_live?: not range.pinned?,
        bucket_spec: bucket_spec,
        energy_granularity: energy_granularity,
        last_reading_at: last_reading_at,
        excluded_active_count: excluded_active_count,
        devices: Enum.map(devices_with_metrics, &Map.delete(&1, :power_points)),
        power_chart: build_range_power_chart_payload(devices_with_metrics, range, bucket_spec),
        energy_chart:
          build_range_energy_chart_payload(devices_with_metrics, range, energy_granularity, slots),
        consumption_chart: consumption_chart,
        gen_vs_con_chart: gen_vs_con_chart,
        generation_power_chart: generation_power_chart,
        generation_device_count: generation_device_count
      }
    end
  end

  @doc """
  Computes ordered counter deltas over arbitrary time `slot_keys` (`[start_ms, ...]`),
  using `baseline` before the first slot and clamping negative meter-reset jumps to `0.0`.
  """
  def compute_slot_counter_deltas(slot_keys, slot_stats_map, baseline)
      when is_list(slot_keys) and is_map(slot_stats_map) do
    {deltas_rev, _prev} =
      Enum.reduce(slot_keys, {[], to_float_or_nil(baseline)}, fn slot_key, {acc, prev_max} ->
        case Map.get(slot_stats_map, slot_key) do
          %{max: max_val, min: min_val} when is_number(max_val) ->
            raw_delta =
              cond do
                is_number(prev_max) -> max_val - prev_max
                is_number(min_val) -> max_val - min_val
                true -> 0.0
              end

            clamped = max(0.0, raw_delta * 1.0)
            {[clamped | acc], max_val * 1.0}

          _ ->
            {[nil | acc], prev_max}
        end
      end)

    Enum.reverse(deltas_rev)
  end

  @doc """
  Pure helper computing per-hour counter deltas (`0..23`) for a single register series.

  Given a map `%{hour => %{min: float | nil, max: float | nil}}` and an optional
  `baseline` (`float | nil` from the last reading just before `00:00`):
  - For each hour `0..23` with a non-nil `max`:
    - If `prev_max` exists (from `baseline` or a prior hour in the day): `delta = max - prev_max`
    - Else (no prior baseline): `delta = max - min` (or `0.0` if `min` is nil)
    - Negative deltas are clamped to `0.0` (meter reset protection).
    - `prev_max` advances to `max`.
  - Hours without readings return `nil` (so tooltips distinguish no-data `"—"` from `0.00 kWh`).
  """
  def compute_hourly_counter_deltas(hour_stats_map, baseline) when is_map(hour_stats_map) do
    {deltas_rev, _prev} =
      Enum.reduce(0..(@hours_per_day - 1), {[], to_float_or_nil(baseline)}, fn hour,
                                                                               {acc, prev_max} ->
        case Map.get(hour_stats_map, hour) do
          %{max: max_val, min: min_val} when is_number(max_val) ->
            raw_delta =
              cond do
                is_number(prev_max) -> max_val - prev_max
                is_number(min_val) -> max_val - min_val
                true -> 0.0
              end

            clamped = max(0.0, raw_delta * 1.0)
            {[clamped | acc], max_val * 1.0}

          _ ->
            {[nil | acc], prev_max}
        end
      end)

    Enum.reverse(deltas_rev)
  end

  defp empty_overview(bounds) do
    %{
      date: bounds.date,
      timezone: bounds.timezone,
      local_today: bounds.local_today,
      viewing_today?: Date.compare(bounds.date, bounds.local_today) == :eq,
      day_start_utc: bounds.day_start_utc,
      day_end_utc: bounds.day_end_utc,
      last_reading_at: nil,
      devices: [],
      power_chart: %{
        date: Date.to_iso8601(bounds.date),
        timezone: bounds.timezone,
        viewing_today: Date.compare(bounds.date, bounds.local_today) == :eq,
        bucket_minutes: @bucket_minutes,
        bucket_count: @buckets_per_day,
        series: []
      },
      hourly_chart: %{
        date: Date.to_iso8601(bounds.date),
        timezone: bounds.timezone,
        viewing_today: Date.compare(bounds.date, bounds.local_today) == :eq,
        series: []
      }
    }
  end

  defp fetch_active_devices(day_start_utc, day_end_utc) do
    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          d.id,
          d.name,
          d.ref,
          d.role,
          d.include_in_overview,
          d.parent_device_id,
          p.name AS parent_device_name,
          COUNT(r.id)::integer AS reading_count,
          COUNT(r.ept_g)::integer AS ept_g_count,
          COUNT(r.ept_c)::integer AS ept_c_count,
          COUNT(r.ept)::integer AS ept_count,
          COUNT(COALESCE(r.epa_g, r.epb_g, r.epc_g))::integer AS phase_gen_count,
          MAX(r.inserted_at) AS last_reading_at
        FROM devices d
        LEFT JOIN devices p ON p.id = d.parent_device_id
        INNER JOIN readings r ON r.device_id = d.id
        WHERE d.include_in_overview = TRUE
          AND r.inserted_at >= $1
          AND r.inserted_at < $2
        GROUP BY d.id, d.name, d.ref, d.role, d.include_in_overview, d.parent_device_id, p.name
        ORDER BY d.name ASC, d.ref ASC, d.id ASC
        """,
        [day_start_utc, day_end_utc]
      )

    Enum.map(rows, fn [
                        raw_id,
                        name,
                        ref,
                        role_str,
                        include_in_overview,
                        parent_raw_id,
                        parent_device_name,
                        reading_count,
                        ept_g_count,
                        ept_c_count,
                        ept_count,
                        phase_gen_count,
                        last_reading_at
                      ] ->
      id = decode_uuid!(raw_id)
      parent_device_id = if is_binary(parent_raw_id), do: decode_uuid!(parent_raw_id), else: nil

      caps = %{
        has_ept_g?: ept_g_count > 0,
        has_ept_c?: ept_c_count > 0,
        has_phase_gen?: phase_gen_count > 0
      }

      role = Device.resolve_role(role_str, caps)

      %{
        raw_id: raw_id,
        id: id,
        name: name,
        ref: ref,
        role: role,
        include_in_overview: include_in_overview,
        parent_raw_id: parent_raw_id,
        parent_device_id: parent_device_id,
        parent_device_name: parent_device_name,
        mode: Device.legacy_mode(role),
        reading_count: reading_count,
        has_ept_g?: ept_g_count > 0,
        has_ept_c?: ept_c_count > 0,
        has_ept?: ept_count > 0,
        last_reading_at: to_utc_datetime_or_nil(last_reading_at)
      }
    end)
  end

  defp classify_and_order_devices(raw_devices) do
    bidir = Enum.filter(raw_devices, &(&1.mode == :bidirectional))
    gen = Enum.filter(raw_devices, &(&1.mode == :generation))
    unidir = Enum.filter(raw_devices, &(&1.mode == :unidirectional))

    bidir_tagged =
      bidir
      |> Enum.with_index()
      |> Enum.map(fn {dev, idx} ->
        Map.merge(dev, %{role_index: idx, accent: nil})
      end)

    gen_tagged =
      gen
      |> Enum.with_index()
      |> Enum.map(fn {dev, idx} ->
        Map.merge(dev, %{
          role_index: idx,
          accent: %{
            key: "export",
            css_var: "--tv-export",
            hex_light: "#047857",
            hex_dark: "#34d399"
          }
        })
      end)

    unidir_tagged =
      unidir
      |> Enum.with_index()
      |> Enum.map(fn {dev, idx} ->
        accent = Enum.at(@unidirectional_palette, rem(idx, length(@unidirectional_palette)))
        Map.merge(dev, %{role_index: idx, accent: accent})
      end)

    bidir_tagged ++ gen_tagged ++ unidir_tagged
  end

  defp fetch_pre_day_baselines([], _day_start_utc), do: %{}

  defp fetch_pre_day_baselines(raw_device_ids, day_start_utc) do
    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          d.device_id,
          b.ept_g::double precision,
          b.ept_c::double precision,
          b.ept::double precision
        FROM unnest($1::uuid[]) AS d(device_id)
        JOIN LATERAL (
          SELECT r.ept_g, r.ept_c, r.ept
          FROM readings r
          WHERE r.device_id = d.device_id
            AND r.inserted_at < $2
          ORDER BY r.inserted_at DESC, r.id DESC
          LIMIT 1
        ) b ON true
        """,
        [raw_device_ids, day_start_utc]
      )

    Map.new(rows, fn [raw_id, ept_g, ept_c, ept] ->
      {decode_uuid!(raw_id), %{ept_g: ept_g, ept_c: ept_c, ept: ept}}
    end)
  end

  defp fetch_power_buckets(day_start_utc, day_end_utc, timezone) do
    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          r.device_id,
          FLOOR(
            (EXTRACT(HOUR FROM ((r.inserted_at AT TIME ZONE 'UTC') AT TIME ZONE $3)) * 60
             + EXTRACT(MINUTE FROM ((r.inserted_at AT TIME ZONE 'UTC') AT TIME ZONE $3))) / 5
          )::integer AS bucket_idx,
          AVG(r.pt)::double precision AS avg_pt
        FROM readings r
        WHERE r.inserted_at >= $1
          AND r.inserted_at < $2
          AND r.pt IS NOT NULL
        GROUP BY r.device_id, bucket_idx
        ORDER BY bucket_idx ASC
        """,
        [day_start_utc, day_end_utc, timezone]
      )

    rows
  end

  defp fetch_hourly_counters(day_start_utc, day_end_utc, timezone) do
    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          r.device_id,
          EXTRACT(HOUR FROM ((r.inserted_at AT TIME ZONE 'UTC') AT TIME ZONE $3))::integer AS local_hour,
          MAX(r.ept_g)::double precision AS max_ept_g,
          MIN(r.ept_g)::double precision AS min_ept_g,
          MAX(r.ept_c)::double precision AS max_ept_c,
          MIN(r.ept_c)::double precision AS min_ept_c,
          MAX(r.ept)::double precision AS max_ept,
          MIN(r.ept)::double precision AS min_ept
        FROM readings r
        WHERE r.inserted_at >= $1
          AND r.inserted_at < $2
        GROUP BY r.device_id, local_hour
        ORDER BY local_hour ASC
        """,
        [day_start_utc, day_end_utc, timezone]
      )

    rows
  end

  defp group_power_rows(rows) do
    Enum.reduce(rows, %{}, fn [raw_id, bucket_idx, avg_pt], acc ->
      device_id = decode_uuid!(raw_id)
      clamped_bucket = max(0, min(@buckets_per_day - 1, bucket_idx))
      device_map = Map.get(acc, device_id, %{})
      Map.put(acc, device_id, Map.put(device_map, clamped_bucket, Float.round(avg_pt * 1.0, 2)))
    end)
  end

  defp group_hourly_rows(rows) do
    Enum.reduce(rows, %{}, fn [raw_id, hour, max_g, min_g, max_c, min_c, max_ept, min_ept], acc ->
      device_id = decode_uuid!(raw_id)
      clamped_hour = max(0, min(@hours_per_day - 1, hour))
      device_map = Map.get(acc, device_id, %{})

      entry = %{
        ept_g: %{max: max_g, min: min_g},
        ept_c: %{max: max_c, min: min_c},
        ept: %{max: max_ept, min: min_ept}
      }

      Map.put(acc, device_id, Map.put(device_map, clamped_hour, entry))
    end)
  end

  defp compute_device_hourly_deltas(:bidirectional, hour_map, baseline) do
    g_stats = extract_register_stats(hour_map, :ept_g)
    c_stats = extract_register_stats(hour_map, :ept_c)

    %{
      exported: compute_hourly_counter_deltas(g_stats, baseline && baseline.ept_g),
      imported: compute_hourly_counter_deltas(c_stats, baseline && baseline.ept_c)
    }
  end

  defp compute_device_hourly_deltas(:generation, hour_map, baseline) do
    g_stats = extract_register_stats(hour_map, :ept_g)
    ept_stats = extract_register_stats(hour_map, :ept)

    {stats, base} =
      if any_stat_max?(g_stats) or not is_nil(baseline && baseline.ept_g) do
        {g_stats, baseline && baseline.ept_g}
      else
        {ept_stats, baseline && baseline.ept}
      end

    %{
      generated: compute_hourly_counter_deltas(stats, base)
    }
  end

  defp compute_device_hourly_deltas(:unidirectional, hour_map, baseline) do
    ept_stats = extract_register_stats(hour_map, :ept)
    c_stats = extract_register_stats(hour_map, :ept_c)

    {stats, base} =
      if any_stat_max?(ept_stats) or not is_nil(baseline && baseline.ept) do
        {ept_stats, baseline && baseline.ept}
      else
        {c_stats, baseline && baseline.ept_c}
      end

    %{
      consumed: compute_hourly_counter_deltas(stats, base)
    }
  end

  defp any_stat_max?(stats_map) do
    Enum.any?(Map.values(stats_map), fn s -> is_number(Map.get(s, :max)) end)
  end

  defp extract_register_stats(hour_map, key) do
    Map.new(hour_map, fn {hour, registers} ->
      {hour, Map.get(registers, key, %{max: nil, min: nil})}
    end)
  end

  defp compute_device_daily_summary(:bidirectional, %{
         exported: exported_hrs,
         imported: imported_hrs
       }) do
    exported = sum_nullable_deltas(exported_hrs)
    imported = sum_nullable_deltas(imported_hrs)

    {net_direction, net_magnitude} =
      cond do
        not (is_number(exported) and is_number(imported)) ->
          {:unavailable, nil}

        exported > imported ->
          {:export, Float.round(exported - imported, 4)}

        imported > exported ->
          {:import, Float.round(imported - exported, 4)}

        true ->
          {:balanced, 0.0}
      end

    %{
      exported_kwh: exported,
      imported_kwh: imported,
      net_direction: net_direction,
      net_magnitude_kwh: net_magnitude
    }
  end

  defp compute_device_daily_summary(:generation, %{generated: generated_hrs}) do
    %{
      generated_kwh: sum_nullable_deltas(generated_hrs)
    }
  end

  defp compute_device_daily_summary(:unidirectional, %{consumed: consumed_hrs}) do
    %{
      consumed_kwh: sum_nullable_deltas(consumed_hrs)
    }
  end

  defp sum_nullable_deltas(deltas) do
    numeric = Enum.filter(deltas, &is_number/1)

    if numeric == [] do
      nil
    else
      numeric
      |> Enum.sum()
      |> Float.round(4)
    end
  end

  defp build_power_chart_payload(devices, bounds) do
    series =
      Enum.map(devices, fn dev ->
        points =
          dev.power_buckets
          |> Enum.sort_by(fn {bucket_idx, _val} -> bucket_idx end)
          |> Enum.map(fn {bucket_idx, avg_pt} -> [bucket_idx, avg_pt] end)

        %{
          id: dev.id,
          name: dev.name,
          ref: dev.ref,
          mode: Atom.to_string(dev.mode),
          role_index: dev.role_index,
          css_var: dev.accent && dev.accent.css_var,
          points: points
        }
      end)

    %{
      date: Date.to_iso8601(bounds.date),
      timezone: bounds.timezone,
      viewing_today: Date.compare(bounds.date, bounds.local_today) == :eq,
      bucket_minutes: @bucket_minutes,
      bucket_count: @buckets_per_day,
      series: series
    }
  end

  defp build_hourly_chart_payload(devices, bounds) do
    bidir_count = Enum.count(devices, &(&1.mode == :bidirectional))

    series =
      Enum.flat_map(devices, fn dev ->
        case dev.mode do
          :bidirectional ->
            [
              %{
                id: "#{dev.id}:exported",
                device_id: dev.id,
                device_name: dev.name,
                kind: "exported",
                multi_bidir: bidir_count > 1,
                css_var: "--tv-export",
                total_kwh: dev.summary.exported_kwh,
                values: round_nullable_list(dev.hourly_deltas.exported)
              },
              %{
                id: "#{dev.id}:imported",
                device_id: dev.id,
                device_name: dev.name,
                kind: "imported",
                multi_bidir: bidir_count > 1,
                css_var: "--tv-warn",
                total_kwh: dev.summary.imported_kwh,
                values: round_nullable_list(dev.hourly_deltas.imported)
              }
            ]

          :generation ->
            [
              %{
                id: "#{dev.id}:generated",
                device_id: dev.id,
                device_name: dev.name,
                kind: "exported",
                multi_bidir: false,
                css_var: "--tv-export",
                total_kwh: dev.summary.generated_kwh,
                values: round_nullable_list(dev.hourly_deltas.generated)
              }
            ]

          :unidirectional ->
            [
              %{
                id: "#{dev.id}:consumed",
                device_id: dev.id,
                device_name: dev.name,
                kind: "consumed",
                multi_bidir: false,
                css_var: dev.accent.css_var,
                total_kwh: dev.summary.consumed_kwh,
                values: round_nullable_list(dev.hourly_deltas.consumed)
              }
            ]
        end
      end)

    %{
      date: Date.to_iso8601(bounds.date),
      timezone: bounds.timezone,
      viewing_today: Date.compare(bounds.date, bounds.local_today) == :eq,
      series: series
    }
  end

  defp round_nullable_list(values) do
    Enum.map(values, fn
      v when is_number(v) -> Float.round(v * 1.0, 3)
      _ -> nil
    end)
  end

  defp to_float_or_nil(v) when is_number(v), do: v * 1.0
  defp to_float_or_nil(_), do: nil

  defp decode_uuid!(<<_::128>> = bin), do: Ecto.UUID.load!(bin)
  defp decode_uuid!(str) when is_binary(str), do: str

  defp to_utc_datetime!(%DateTime{} = dt), do: dt

  defp to_utc_datetime!(%NaiveDateTime{} = ndt) do
    DateTime.from_naive!(ndt, "Etc/UTC")
  end

  defp to_utc_datetime_or_nil(nil), do: nil
  defp to_utc_datetime_or_nil(dt), do: to_utc_datetime!(dt)

  defp empty_range_overview(
         range,
         local_today,
         bucket_spec,
         energy_granularity,
         slots,
         excluded_active_count
       ) do
    %{
      range: range,
      timezone: range.timezone,
      local_today: local_today,
      viewing_today?: range.preset == "today" and not range.pinned?,
      is_live?: not range.pinned?,
      bucket_spec: bucket_spec,
      energy_granularity: energy_granularity,
      last_reading_at: nil,
      excluded_active_count: excluded_active_count,
      devices: [],
      power_chart: %{
        from_ms: DateTime.to_unix(range.from_utc, :millisecond),
        to_ms: DateTime.to_unix(range.to_utc, :millisecond),
        timezone: range.timezone,
        is_live: not range.pinned?,
        viewing_today: range.preset == "today" and not range.pinned?,
        bucket_mode: Atom.to_string(bucket_spec.mode),
        bucket_seconds: bucket_spec.bucket_seconds,
        bucket_label: bucket_spec.label,
        series: []
      },
      energy_chart: %{
        from_ms: DateTime.to_unix(range.from_utc, :millisecond),
        to_ms: DateTime.to_unix(range.to_utc, :millisecond),
        timezone: range.timezone,
        is_live: not range.pinned?,
        granularity: Atom.to_string(energy_granularity),
        slots: slots,
        series: []
      },
      consumption_chart: AnalyticsCharts.empty_consumption_payload(range, bucket_spec),
      gen_vs_con_chart: AnalyticsCharts.empty_generation_vs_consumption_payload(range),
      generation_power_chart: AnalyticsCharts.empty_generation_power_payload(range, bucket_spec),
      generation_device_count: 0
    }
  end

  defp fetch_active_devices_in_range(from_utc, to_utc, end_exclusive?) do
    upper_op = if end_exclusive?, do: "<", else: "<="

    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          d.id,
          d.name,
          d.ref,
          d.role,
          d.include_in_overview,
          d.parent_device_id,
          p.name AS parent_device_name,
          COUNT(r.id)::integer AS reading_count,
          COUNT(r.ept_g)::integer AS ept_g_count,
          COUNT(r.ept_c)::integer AS ept_c_count,
          COUNT(r.ept)::integer AS ept_count,
          COUNT(COALESCE(r.epa_g, r.epb_g, r.epc_g))::integer AS phase_gen_count,
          MAX(r.inserted_at) AS last_reading_at
        FROM devices d
        LEFT JOIN devices p ON p.id = d.parent_device_id
        INNER JOIN readings r ON r.device_id = d.id
        WHERE r.inserted_at >= $1
          AND r.inserted_at #{upper_op} $2
        GROUP BY d.id, d.name, d.ref, d.role, d.include_in_overview, d.parent_device_id, p.name
        ORDER BY d.name ASC, d.ref ASC, d.id ASC
        """,
        [from_utc, to_utc]
      )

    Enum.map(rows, fn [
                        raw_id,
                        name,
                        ref,
                        role_str,
                        include_in_overview,
                        parent_raw_id,
                        parent_device_name,
                        reading_count,
                        ept_g_count,
                        ept_c_count,
                        ept_count,
                        phase_gen_count,
                        last_reading_at
                      ] ->
      id = decode_uuid!(raw_id)
      parent_device_id = if is_binary(parent_raw_id), do: decode_uuid!(parent_raw_id), else: nil

      caps = %{
        has_ept_g?: ept_g_count > 0,
        has_ept_c?: ept_c_count > 0,
        has_phase_gen?: phase_gen_count > 0
      }

      role = Device.resolve_role(role_str, caps)

      %{
        raw_id: raw_id,
        id: id,
        name: name,
        ref: ref,
        role: role,
        include_in_overview: include_in_overview,
        parent_raw_id: parent_raw_id,
        parent_device_id: parent_device_id,
        parent_device_name: parent_device_name,
        mode: Device.legacy_mode(role),
        reading_count: reading_count,
        has_ept_g?: ept_g_count > 0,
        has_ept_c?: ept_c_count > 0,
        has_ept?: ept_count > 0,
        last_reading_at: to_utc_datetime_or_nil(last_reading_at)
      }
    end)
  end

  defp fetch_adaptive_power_series(from_utc, to_utc, %{mode: :raw}, end_exclusive?, device_ids) do
    upper_op = if end_exclusive?, do: "<", else: "<="

    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          r.device_id,
          ((EXTRACT(EPOCH FROM (r.inserted_at AT TIME ZONE 'UTC'))::bigint) * 1000)::bigint AS t_ms,
          r.pt::double precision AS pt
        FROM readings r
        WHERE r.device_id = ANY($3::uuid[])
          AND r.inserted_at >= $1
          AND r.inserted_at #{upper_op} $2
          AND r.pt IS NOT NULL
        ORDER BY r.device_id, r.inserted_at ASC, r.id ASC
        """,
        [from_utc, to_utc, device_ids]
      )

    rows
  end

  defp fetch_adaptive_power_series(
         from_utc,
         to_utc,
         %{mode: :avg, bucket_seconds: bucket_seconds},
         end_exclusive?,
         device_ids
       ) do
    upper_op = if end_exclusive?, do: "<", else: "<="

    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          r.device_id,
          (((FLOOR(EXTRACT(EPOCH FROM (r.inserted_at AT TIME ZONE 'UTC')) / $3::double precision)::bigint) * $3::bigint) * 1000)::bigint AS bucket_t_ms,
          AVG(r.pt)::double precision AS avg_pt
        FROM readings r
        WHERE r.device_id = ANY($4::uuid[])
          AND r.inserted_at >= $1
          AND r.inserted_at #{upper_op} $2
          AND r.pt IS NOT NULL
        GROUP BY r.device_id, bucket_t_ms
        ORDER BY bucket_t_ms ASC
        """,
        [from_utc, to_utc, bucket_seconds, device_ids]
      )

    rows
  end

  defp group_adaptive_power_rows(rows) do
    rows
    |> Enum.reduce(%{}, fn [raw_id, t_ms, pt], acc ->
      device_id = decode_uuid!(raw_id)
      point = [to_int!(t_ms), Float.round(pt * 1.0, 2)]
      Map.update(acc, device_id, [point], &[point | &1])
    end)
    |> Map.new(fn {device_id, pts_rev} -> {device_id, Enum.reverse(pts_rev)} end)
  end

  defp generate_energy_slots(from_utc, to_utc, timezone, granularity, end_exclusive?) do
    effective_to =
      if end_exclusive? do
        DateTime.add(to_utc, -1, :second)
      else
        to_utc
      end

    effective_to =
      if DateTime.compare(effective_to, from_utc) == :lt, do: from_utc, else: effective_to

    {trunc_unit, step_interval, short_fmt, full_fmt} =
      case granularity do
        :hourly -> {"hour", "1 hour", "HH24", "YYYY-MM-DD HH24:00"}
        :daily -> {"day", "1 day", "DD/MM", "YYYY-MM-DD"}
      end

    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          ((EXTRACT(EPOCH FROM (slot AT TIME ZONE $3))::bigint) * 1000)::bigint AS start_ms,
          ((EXTRACT(EPOCH FROM ((slot + interval '#{step_interval}') AT TIME ZONE $3))::bigint) * 1000)::bigint AS end_ms,
          to_char(slot, $4) AS short_label,
          to_char(slot, $5) AS full_label
        FROM generate_series(
          date_trunc('#{trunc_unit}', ($1::timestamptz AT TIME ZONE $3)),
          date_trunc('#{trunc_unit}', ($2::timestamptz AT TIME ZONE $3)),
          interval '#{step_interval}'
        ) AS slot
        """,
        [from_utc, effective_to, timezone, short_fmt, full_fmt]
      )

    Enum.map(rows, fn [start_ms, end_ms, short_label, full_label] ->
      %{
        start_ms: to_int!(start_ms),
        end_ms: to_int!(end_ms),
        short_label: short_label,
        full_label: full_label
      }
    end)
  end

  defp fetch_slot_counters(from_utc, to_utc, timezone, granularity, end_exclusive?, device_ids) do
    upper_op = if end_exclusive?, do: "<", else: "<="
    trunc_unit = if granularity == :hourly, do: "hour", else: "day"

    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT
          r.device_id,
          ((EXTRACT(EPOCH FROM (date_trunc('#{trunc_unit}', (r.inserted_at AT TIME ZONE 'UTC') AT TIME ZONE $3) AT TIME ZONE $3))::bigint) * 1000)::bigint AS slot_start_ms,
          MAX(r.ept_g)::double precision AS max_ept_g,
          MIN(r.ept_g)::double precision AS min_ept_g,
          MAX(r.ept_c)::double precision AS max_ept_c,
          MIN(r.ept_c)::double precision AS min_ept_c,
          MAX(r.ept)::double precision AS max_ept,
          MIN(r.ept)::double precision AS min_ept
        FROM readings r
        WHERE r.device_id = ANY($4::uuid[])
          AND r.inserted_at >= $1
          AND r.inserted_at #{upper_op} $2
        GROUP BY r.device_id, slot_start_ms
        ORDER BY slot_start_ms ASC
        """,
        [from_utc, to_utc, timezone, device_ids]
      )

    rows
  end

  defp group_slot_rows(rows) do
    Enum.reduce(rows, %{}, fn [
                                raw_id,
                                slot_start_ms,
                                max_g,
                                min_g,
                                max_c,
                                min_c,
                                max_ept,
                                min_ept
                              ],
                              acc ->
      device_id = decode_uuid!(raw_id)
      device_map = Map.get(acc, device_id, %{})

      entry = %{
        ept_g: %{max: max_g, min: min_g},
        ept_c: %{max: max_c, min: min_c},
        ept: %{max: max_ept, min: min_ept}
      }

      Map.put(acc, device_id, Map.put(device_map, to_int!(slot_start_ms), entry))
    end)
  end

  defp to_int!(val) when is_integer(val), do: val
  defp to_int!(%Decimal{} = d), do: Decimal.to_integer(d)
  defp to_int!(val) when is_float(val), do: round(val)

  defp compute_device_slot_deltas(:bidirectional, slot_keys, slot_map, baseline) do
    g_stats = extract_register_stats(slot_map, :ept_g)
    c_stats = extract_register_stats(slot_map, :ept_c)

    %{
      exported: compute_slot_counter_deltas(slot_keys, g_stats, baseline && baseline.ept_g),
      imported: compute_slot_counter_deltas(slot_keys, c_stats, baseline && baseline.ept_c)
    }
  end

  defp compute_device_slot_deltas(:generation, slot_keys, slot_map, baseline) do
    g_stats = extract_register_stats(slot_map, :ept_g)
    ept_stats = extract_register_stats(slot_map, :ept)

    {stats, base} =
      if any_stat_max?(g_stats) or not is_nil(baseline && baseline.ept_g) do
        {g_stats, baseline && baseline.ept_g}
      else
        {ept_stats, baseline && baseline.ept}
      end

    %{
      generated: compute_slot_counter_deltas(slot_keys, stats, base)
    }
  end

  defp compute_device_slot_deltas(:unidirectional, slot_keys, slot_map, baseline) do
    ept_stats = extract_register_stats(slot_map, :ept)
    c_stats = extract_register_stats(slot_map, :ept_c)

    {stats, base} =
      if any_stat_max?(ept_stats) or not is_nil(baseline && baseline.ept) do
        {ept_stats, baseline && baseline.ept}
      else
        {c_stats, baseline && baseline.ept_c}
      end

    %{
      consumed: compute_slot_counter_deltas(slot_keys, stats, base)
    }
  end

  defp build_range_power_chart_payload(devices, range, bucket_spec) do
    series =
      Enum.map(devices, fn dev ->
        %{
          id: dev.id,
          name: dev.name,
          ref: dev.ref,
          mode: Atom.to_string(dev.mode),
          role_index: dev.role_index,
          css_var: dev.accent && dev.accent.css_var,
          points: dev.power_points
        }
      end)

    %{
      from_ms: DateTime.to_unix(range.from_utc, :millisecond),
      to_ms: DateTime.to_unix(range.to_utc, :millisecond),
      timezone: range.timezone,
      is_live: not range.pinned?,
      viewing_today: range.preset == "today" and not range.pinned?,
      bucket_mode: Atom.to_string(bucket_spec.mode),
      bucket_seconds: bucket_spec.bucket_seconds,
      bucket_label: bucket_spec.label,
      series: series
    }
  end

  defp build_range_energy_chart_payload(devices, range, energy_granularity, slots) do
    bidir_count = Enum.count(devices, &(&1.mode == :bidirectional))

    series =
      Enum.flat_map(devices, fn dev ->
        case dev.mode do
          :bidirectional ->
            [
              %{
                id: "#{dev.id}:exported",
                device_id: dev.id,
                device_name: dev.name,
                kind: "exported",
                multi_bidir: bidir_count > 1,
                css_var: "--tv-export",
                total_kwh: dev.summary.exported_kwh,
                values: round_nullable_list(dev.slot_deltas.exported)
              },
              %{
                id: "#{dev.id}:imported",
                device_id: dev.id,
                device_name: dev.name,
                kind: "imported",
                multi_bidir: bidir_count > 1,
                css_var: "--tv-warn",
                total_kwh: dev.summary.imported_kwh,
                values: round_nullable_list(dev.slot_deltas.imported)
              }
            ]

          :generation ->
            [
              %{
                id: "#{dev.id}:generated",
                device_id: dev.id,
                device_name: dev.name,
                kind: "exported",
                multi_bidir: false,
                css_var: "--tv-export",
                total_kwh: dev.summary.generated_kwh,
                values: round_nullable_list(dev.slot_deltas.generated)
              }
            ]

          :unidirectional ->
            [
              %{
                id: "#{dev.id}:consumed",
                device_id: dev.id,
                device_name: dev.name,
                kind: "consumed",
                multi_bidir: false,
                css_var: dev.accent.css_var,
                total_kwh: dev.summary.consumed_kwh,
                values: round_nullable_list(dev.slot_deltas.consumed)
              }
            ]
        end
      end)

    %{
      from_ms: DateTime.to_unix(range.from_utc, :millisecond),
      to_ms: DateTime.to_unix(range.to_utc, :millisecond),
      timezone: range.timezone,
      is_live: not range.pinned?,
      granularity: Atom.to_string(energy_granularity),
      slots: slots,
      series: series
    }
  end
end
