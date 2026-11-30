defmodule Trivoltex.Energy.PeriodRollups do
  @moduledoc """
  Computes SQL counter-delta energy rollups for a single device across local
  timezone boundaries:

  - **Today**: `00:00` local time to `now`
  - **This Month / Cycle**: `billing_cycle_day` (1..28) `00:00` local time to `now`
  - **Last Month / Cycle**: previous full billing cycle (`[last_cycle_start, this_cycle_start)`)

  For each period and counter (`ept_g`, `ept_c`, `ept`, and per-phase `epa`, `epb`, `epc`
  for Today):
  - `delta = MAX(counter) - baseline`, where `baseline` is the last reading strictly prior
    to the period start.
  - Falls back to `MIN(counter)` inside the period if no prior baseline reading exists.
  - Clamps negative deltas (meter resets) to `0.0`.
  - Returns `nil` when no non-nil readings exist in that period.
  """

  alias Trivoltex.Energy.TimeRange
  alias Trivoltex.Repo

  @doc """
  Computes the local calendar dates `[today_date, this_cycle_start, last_cycle_start]`
  for `local_today` and `billing_cycle_day` (`1..28`).
  """
  def cycle_dates(%Date{} = local_today, billing_cycle_day)
      when is_integer(billing_cycle_day) and billing_cycle_day >= 1 and billing_cycle_day <= 28 do
    this_cycle_start =
      if local_today.day >= billing_cycle_day do
        Date.new!(local_today.year, local_today.month, billing_cycle_day)
      else
        {prev_year, prev_month} = prev_year_month(local_today.year, local_today.month)
        Date.new!(prev_year, prev_month, billing_cycle_day)
      end

    {last_year, last_month} = prev_year_month(this_cycle_start.year, this_cycle_start.month)
    last_cycle_start = Date.new!(last_year, last_month, billing_cycle_day)

    %{
      today_date: local_today,
      this_cycle_start: this_cycle_start,
      last_cycle_start: last_cycle_start
    }
  end

  defp prev_year_month(year, 1), do: {year - 1, 12}
  defp prev_year_month(year, month), do: {year, month - 1}

  @doc """
  Loads Today, This Cycle/Month, and Last Cycle/Month energy deltas (plus per-phase
  Today deltas `epa`, `epb`, `epc`) for `device_id` in a single SQL query.
  """
  def load(device_id, opts \\ []) when is_binary(device_id) do
    tz = TimeRange.normalize_timezone(Keyword.get(opts, :timezone, TimeRange.default_timezone()))
    billing_cycle_day = clamp_cycle_day(Keyword.get(opts, :billing_cycle_day, 1))
    now_utc = Keyword.get(opts, :now, DateTime.utc_now()) |> DateTime.truncate(:second)

    local_today = local_date_for(now_utc, tz)
    dates = cycle_dates(local_today, billing_cycle_day)

    %{
      today_start_utc: today_start_utc,
      this_cycle_start_utc: this_cycle_start_utc,
      last_cycle_start_utc: last_cycle_start_utc
    } =
      resolve_utc_boundaries(
        dates.today_date,
        dates.this_cycle_start,
        dates.last_cycle_start,
        tz
      )

    raw_device_id = Ecto.UUID.dump!(device_id)

    {:ok, %{rows: [row]}} =
      Repo.query(
        """
        WITH
        today_agg AS (
          SELECT
            COUNT(id)::integer AS cnt,
            MAX(ept_g)::double precision AS max_ept_g, MIN(ept_g)::double precision AS min_ept_g,
            MAX(ept_c)::double precision AS max_ept_c, MIN(ept_c)::double precision AS min_ept_c,
            MAX(ept)::double precision AS max_ept,     MIN(ept)::double precision AS min_ept,
            MAX(epa)::double precision AS max_epa,     MIN(epa)::double precision AS min_epa,
            MAX(epb)::double precision AS max_epb,     MIN(epb)::double precision AS min_epb,
            MAX(epc)::double precision AS max_epc,     MIN(epc)::double precision AS min_epc
          FROM readings
          WHERE device_id = $1::uuid
            AND inserted_at >= $2
            AND inserted_at <= $5
        ),
        today_base AS (
          SELECT
            ept_g::double precision AS base_ept_g,
            ept_c::double precision AS base_ept_c,
            ept::double precision AS base_ept,
            epa::double precision AS base_epa,
            epb::double precision AS base_epb,
            epc::double precision AS base_epc
          FROM readings
          WHERE device_id = $1::uuid
            AND inserted_at < $2
          ORDER BY inserted_at DESC, id DESC
          LIMIT 1
        ),
        this_cycle_agg AS (
          SELECT
            COUNT(id)::integer AS cnt,
            MAX(ept_g)::double precision AS max_ept_g, MIN(ept_g)::double precision AS min_ept_g,
            MAX(ept_c)::double precision AS max_ept_c, MIN(ept_c)::double precision AS min_ept_c,
            MAX(ept)::double precision AS max_ept,     MIN(ept)::double precision AS min_ept
          FROM readings
          WHERE device_id = $1::uuid
            AND inserted_at >= $3
            AND inserted_at <= $5
        ),
        this_cycle_base AS (
          SELECT
            ept_g::double precision AS base_ept_g,
            ept_c::double precision AS base_ept_c,
            ept::double precision AS base_ept
          FROM readings
          WHERE device_id = $1::uuid
            AND inserted_at < $3
          ORDER BY inserted_at DESC, id DESC
          LIMIT 1
        ),
        last_cycle_agg AS (
          SELECT
            COUNT(id)::integer AS cnt,
            MAX(ept_g)::double precision AS max_ept_g, MIN(ept_g)::double precision AS min_ept_g,
            MAX(ept_c)::double precision AS max_ept_c, MIN(ept_c)::double precision AS min_ept_c,
            MAX(ept)::double precision AS max_ept,     MIN(ept)::double precision AS min_ept
          FROM readings
          WHERE device_id = $1::uuid
            AND inserted_at >= $4
            AND inserted_at < $3
        ),
        last_cycle_base AS (
          SELECT
            ept_g::double precision AS base_ept_g,
            ept_c::double precision AS base_ept_c,
            ept::double precision AS base_ept
          FROM readings
          WHERE device_id = $1::uuid
            AND inserted_at < $4
          ORDER BY inserted_at DESC, id DESC
          LIMIT 1
        )
        SELECT
          ta.cnt,
          ta.max_ept_g, ta.min_ept_g, tb.base_ept_g,
          ta.max_ept_c, ta.min_ept_c, tb.base_ept_c,
          ta.max_ept,   ta.min_ept,   tb.base_ept,
          ta.max_epa,   ta.min_epa,   tb.base_epa,
          ta.max_epb,   ta.min_epb,   tb.base_epb,
          ta.max_epc,   ta.min_epc,   tb.base_epc,
          ca.cnt,
          ca.max_ept_g, ca.min_ept_g, cb.base_ept_g,
          ca.max_ept_c, ca.min_ept_c, cb.base_ept_c,
          ca.max_ept,   ca.min_ept,   cb.base_ept,
          la.cnt,
          la.max_ept_g, la.min_ept_g, lb.base_ept_g,
          la.max_ept_c, la.min_ept_c, lb.base_ept_c,
          la.max_ept,   la.min_ept,   lb.base_ept
        FROM today_agg ta
        LEFT JOIN today_base tb ON true
        CROSS JOIN this_cycle_agg ca
        LEFT JOIN this_cycle_base cb ON true
        CROSS JOIN last_cycle_agg la
        LEFT JOIN last_cycle_base lb ON true
        """,
        [raw_device_id, today_start_utc, this_cycle_start_utc, last_cycle_start_utc, now_utc]
      )

    [
      today_cnt,
      t_max_g,
      t_min_g,
      t_base_g,
      t_max_c,
      t_min_c,
      t_base_c,
      t_max_ept,
      t_min_ept,
      t_base_ept,
      t_max_epa,
      t_min_epa,
      t_base_epa,
      t_max_epb,
      t_min_epb,
      t_base_epb,
      t_max_epc,
      t_min_epc,
      t_base_epc,
      this_cnt,
      c_max_g,
      c_min_g,
      c_base_g,
      c_max_c,
      c_min_c,
      c_base_c,
      c_max_ept,
      c_min_ept,
      c_base_ept,
      last_cnt,
      l_max_g,
      l_min_g,
      l_base_g,
      l_max_c,
      l_min_c,
      l_base_c,
      l_max_ept,
      l_min_ept,
      l_base_ept
    ] = row

    phase_a_today = compute_delta(t_max_epa, t_min_epa, t_base_epa)
    phase_b_today = compute_delta(t_max_epb, t_min_epb, t_base_epb)
    phase_c_today = compute_delta(t_max_epc, t_min_epc, t_base_epc)

    %{
      timezone: tz,
      billing_cycle_day: billing_cycle_day,
      dates: dates,
      today: %{
        has_readings?: today_cnt > 0,
        exported_kwh: compute_delta(t_max_g, t_min_g, t_base_g),
        imported_kwh: compute_delta(t_max_c, t_min_c, t_base_c),
        consumed_kwh: compute_delta(t_max_ept, t_min_ept, t_base_ept),
        phases: %{
          a: phase_a_today,
          b: phase_b_today,
          c: phase_c_today
        },
        has_phase_energy?:
          not is_nil(phase_a_today) or not is_nil(phase_b_today) or not is_nil(phase_c_today)
      },
      this_cycle: %{
        has_readings?: this_cnt > 0,
        exported_kwh: compute_delta(c_max_g, c_min_g, c_base_g),
        imported_kwh: compute_delta(c_max_c, c_min_c, c_base_c),
        consumed_kwh: compute_delta(c_max_ept, c_min_ept, c_base_ept)
      },
      last_cycle: %{
        has_readings?: last_cnt > 0,
        exported_kwh: compute_delta(l_max_g, l_min_g, l_base_g),
        imported_kwh: compute_delta(l_max_c, l_min_c, l_base_c),
        consumed_kwh: compute_delta(l_max_ept, l_min_ept, l_base_ept)
      }
    }
  end

  def empty do
    %{
      timezone: TimeRange.default_timezone(),
      billing_cycle_day: 1,
      dates: nil,
      today: %{
        has_readings?: false,
        exported_kwh: nil,
        imported_kwh: nil,
        consumed_kwh: nil,
        phases: %{a: nil, b: nil, c: nil},
        has_phase_energy?: false
      },
      this_cycle: %{
        has_readings?: false,
        exported_kwh: nil,
        imported_kwh: nil,
        consumed_kwh: nil
      },
      last_cycle: %{
        has_readings?: false,
        exported_kwh: nil,
        imported_kwh: nil,
        consumed_kwh: nil
      }
    }
  end

  @doc """
  Computes a non-negative counter delta from `max_val`, `min_val`, and optional
  prior `baseline`. Returns `nil` when `max_val` is `nil`.
  """
  def compute_delta(nil, _min_val, _baseline), do: nil

  def compute_delta(max_val, min_val, baseline) when is_number(max_val) do
    base =
      cond do
        is_number(baseline) -> baseline
        is_number(min_val) -> min_val
        true -> max_val
      end

    Float.round(max(0.0, (max_val - base) * 1.0), 4)
  end

  defp local_date_for(%DateTime{} = now_utc, tz) do
    {:ok, %{rows: [[%Date{} = local_date]]}} =
      Repo.query("SELECT ($1::timestamptz AT TIME ZONE $2)::date", [now_utc, tz])

    local_date
  end

  defp resolve_utc_boundaries(today_date, this_cycle_start, last_cycle_start, tz) do
    {:ok, %{rows: [[today_start_utc, this_cycle_start_utc, last_cycle_start_utc]]}} =
      Repo.query(
        """
        SELECT
          (($1::date::timestamp AT TIME ZONE $4) AT TIME ZONE 'UTC'),
          (($2::date::timestamp AT TIME ZONE $4) AT TIME ZONE 'UTC'),
          (($3::date::timestamp AT TIME ZONE $4) AT TIME ZONE 'UTC')
        """,
        [today_date, this_cycle_start, last_cycle_start, tz]
      )

    %{
      today_start_utc: to_utc_datetime!(today_start_utc),
      this_cycle_start_utc: to_utc_datetime!(this_cycle_start_utc),
      last_cycle_start_utc: to_utc_datetime!(last_cycle_start_utc)
    }
  end

  defp clamp_cycle_day(day) when is_integer(day), do: max(1, min(28, day))
  defp clamp_cycle_day(_), do: 1

  defp to_utc_datetime!(%DateTime{} = dt), do: dt

  defp to_utc_datetime!(%NaiveDateTime{} = ndt) do
    DateTime.from_naive!(ndt, "Etc/UTC")
  end
end
