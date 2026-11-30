defmodule Trivoltex.Energy.PeriodRollupsTest do
  use Trivoltex.DataCase, async: true

  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy
  alias Trivoltex.Energy.PeriodRollups
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Repo

  defp insert_reading!(device, inserted_at, attrs) do
    %Reading{device_id: device.id, inserted_at: DateTime.truncate(inserted_at, :second)}
    |> Reading.changeset(attrs)
    |> Repo.insert!()
  end

  describe "cycle_dates/2" do
    test "computes standard calendar month boundaries when billing_cycle_day is 1" do
      dates = PeriodRollups.cycle_dates(~D[2026-01-15], 1)

      assert dates.today_date == ~D[2026-01-15]
      assert dates.this_cycle_start == ~D[2026-01-01]
      assert dates.last_cycle_start == ~D[2025-12-01]
    end

    test "computes custom billing cycle boundaries before and on/after cycle day" do
      # Before cycle day 15 -> current cycle started on 15th of previous month
      before_day = PeriodRollups.cycle_dates(~D[2026-03-10], 15)
      assert before_day.this_cycle_start == ~D[2026-02-15]
      assert before_day.last_cycle_start == ~D[2026-01-15]

      # On/after cycle day 15 -> current cycle started on 15th of current month
      on_day = PeriodRollups.cycle_dates(~D[2026-03-15], 15)
      assert on_day.this_cycle_start == ~D[2026-03-15]
      assert on_day.last_cycle_start == ~D[2026-02-15]
    end
  end

  describe "compute_delta/3" do
    test "uses baseline when present, falls back to min, and clamps negative resets to 0.0" do
      assert PeriodRollups.compute_delta(150.0, 120.0, 110.0) == 40.0
      assert PeriodRollups.compute_delta(150.0, 120.0, nil) == 30.0
      assert PeriodRollups.compute_delta(50.0, 10.0, 200.0) == 0.0
      assert PeriodRollups.compute_delta(nil, 10.0, 5.0) == nil
    end
  end

  describe "Energy.device_period_rollups/2" do
    test "computes Today, This Month, and Last Month SQL counter deltas with baselines" do
      device = device_fixture(%{name: "Solar Grid", ref: "SG-01"})

      # Reference "now": 2026-11-30 15:00:00 BRT = 2026-11-30 18:00:00 UTC
      now = ~U[2026-11-30 18:00:00Z]

      # Prior to Oct 1 (baseline for Last Month = Oct)
      insert_reading!(device, ~U[2026-09-30 23:00:00Z], %{ept_g: 100.0, ept_c: 50.0})

      # Inside Last Month (Oct)
      insert_reading!(device, ~U[2026-10-20 15:00:00Z], %{ept_g: 240.0, ept_c: 125.0})

      # Inside This Month (Nov), prior to Today (Nov 30 00:00 BRT = Nov 30 03:00 UTC)
      insert_reading!(device, ~U[2026-11-29 23:00:00Z], %{ept_g: 310.0, ept_c: 180.0})

      # Inside Today (Nov 30 BRT)
      insert_reading!(device, ~U[2026-11-30 14:00:00Z], %{ept_g: 325.5, ept_c: 184.2})

      rollups =
        Energy.device_period_rollups(device.id,
          timezone: "America/Sao_Paulo",
          billing_cycle_day: 1,
          now: now
        )

      # Today: 325.5 - 310.0 = 15.5 exported, 184.2 - 180.0 = 4.2 imported
      assert rollups.today.has_readings?
      assert_in_delta rollups.today.exported_kwh, 15.5, 0.001
      assert_in_delta rollups.today.imported_kwh, 4.2, 0.001

      # This Month (Nov): 325.5 - 240.0 = 85.5 exported, 184.2 - 125.0 = 59.2 imported
      assert rollups.this_cycle.has_readings?
      assert_in_delta rollups.this_cycle.exported_kwh, 85.5, 0.001
      assert_in_delta rollups.this_cycle.imported_kwh, 59.2, 0.001

      # Last Month (Oct): 240.0 - 100.0 = 140.0 exported, 125.0 - 50.0 = 75.0 imported
      assert rollups.last_cycle.has_readings?
      assert_in_delta rollups.last_cycle.exported_kwh, 140.0, 0.001
      assert_in_delta rollups.last_cycle.imported_kwh, 75.0, 0.001
    end

    test "returns nil for Last Month when no readings exist and computes per-phase Today deltas" do
      device = device_fixture(%{name: "Feeder SM-31W", ref: "SM-31W"})
      now = ~U[2026-11-30 18:00:00Z]

      # Pre-midnight baseline (Nov 29 23:50 BRT = Nov 30 02:50 UTC)
      insert_reading!(device, ~U[2026-11-30 02:50:00Z], %{
        ept: 1000.0,
        epa: 400.0,
        epb: 0.0,
        epc: 600.0
      })

      # Today reading
      insert_reading!(device, ~U[2026-11-30 16:00:00Z], %{
        ept: 1012.5,
        epa: 405.0,
        epb: 0.0,
        epc: 607.5
      })

      rollups =
        Energy.device_period_rollups(device.id,
          timezone: "America/Sao_Paulo",
          billing_cycle_day: 1,
          now: now
        )

      refute rollups.last_cycle.has_readings?
      assert is_nil(rollups.last_cycle.consumed_kwh)

      assert rollups.today.has_phase_energy?
      assert_in_delta rollups.today.consumed_kwh, 12.5, 0.001
      assert_in_delta rollups.today.phases.a, 5.0, 0.001
      assert_in_delta rollups.today.phases.c, 7.5, 0.001
    end
  end
end
