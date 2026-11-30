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

  alias Trivoltex.Repo

  @default_timezone "America/Sao_Paulo"
  @bucket_minutes 5
  @buckets_per_day div(24 * 60, @bucket_minutes)
  @hours_per_day 24
  @baseline_lookback_hours 24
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
          COUNT(r.id)::integer AS reading_count,
          COUNT(r.ept_g)::integer AS ept_g_count,
          COUNT(r.ept_c)::integer AS ept_c_count,
          COUNT(r.ept)::integer AS ept_count,
          MAX(r.inserted_at) AS last_reading_at
        FROM devices d
        INNER JOIN readings r ON r.device_id = d.id
        WHERE r.inserted_at >= $1
          AND r.inserted_at < $2
        GROUP BY d.id, d.name, d.ref
        ORDER BY d.name ASC, d.ref ASC, d.id ASC
        """,
        [day_start_utc, day_end_utc]
      )

    Enum.map(rows, fn [
                        raw_id,
                        name,
                        ref,
                        reading_count,
                        ept_g_count,
                        ept_c_count,
                        ept_count,
                        last_reading_at
                      ] ->
      id = decode_uuid!(raw_id)
      mode = if ept_g_count > 0 or ept_c_count > 0, do: :bidirectional, else: :unidirectional

      %{
        raw_id: raw_id,
        id: id,
        name: name,
        ref: ref,
        mode: mode,
        reading_count: reading_count,
        has_ept_g?: ept_g_count > 0,
        has_ept_c?: ept_c_count > 0,
        has_ept?: ept_count > 0,
        last_reading_at: to_utc_datetime_or_nil(last_reading_at)
      }
    end)
  end

  defp classify_and_order_devices(raw_devices) do
    {bidir, unidir} = Enum.split_with(raw_devices, &(&1.mode == :bidirectional))

    bidir_tagged =
      bidir
      |> Enum.with_index()
      |> Enum.map(fn {dev, idx} ->
        Map.merge(dev, %{
          role_index: idx,
          accent: nil
        })
      end)

    unidir_tagged =
      unidir
      |> Enum.with_index()
      |> Enum.map(fn {dev, idx} ->
        accent = Enum.at(@unidirectional_palette, rem(idx, length(@unidirectional_palette)))

        Map.merge(dev, %{
          role_index: idx,
          accent: accent
        })
      end)

    bidir_tagged ++ unidir_tagged
  end

  defp fetch_pre_day_baselines([], _day_start_utc), do: %{}

  defp fetch_pre_day_baselines(raw_device_ids, day_start_utc) do
    lookback_start = DateTime.add(day_start_utc, -@baseline_lookback_hours * 3600, :second)

    {:ok, %{rows: rows}} =
      Repo.query(
        """
        SELECT DISTINCT ON (r.device_id)
          r.device_id,
          r.ept_g::double precision,
          r.ept_c::double precision,
          r.ept::double precision
        FROM readings r
        WHERE r.device_id = ANY($1::uuid[])
          AND r.inserted_at >= $2
          AND r.inserted_at < $3
        ORDER BY r.device_id, r.inserted_at DESC, r.id DESC
        """,
        [raw_device_ids, lookback_start, day_start_utc]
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

  defp compute_device_hourly_deltas(:unidirectional, hour_map, baseline) do
    ept_stats = extract_register_stats(hour_map, :ept)

    %{
      consumed: compute_hourly_counter_deltas(ept_stats, baseline && baseline.ept)
    }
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
end
