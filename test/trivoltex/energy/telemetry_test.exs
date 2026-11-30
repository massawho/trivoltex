defmodule Trivoltex.Energy.TelemetryTest do
  use ExUnit.Case, async: true

  alias Trivoltex.Energy.Reading
  alias Trivoltex.Energy.Telemetry

  describe "power_direction/1" do
    test "classifies non-negative pt as importing, negative as exporting, nil as unavailable" do
      assert Telemetry.power_direction(%Reading{pt: 0.0}) == :importing
      assert Telemetry.power_direction(%Reading{pt: 420.5}) == :importing
      assert Telemetry.power_direction(%Reading{pt: -12.3}) == :exporting
      assert Telemetry.power_direction(%Reading{pt: nil}) == :unavailable
      assert Telemetry.power_direction(nil) == :unavailable
    end
  end

  describe "low_power_factor?/1" do
    test "flags power factor magnitude strictly below 0.92" do
      assert Telemetry.low_power_factor?(0.919)
      assert Telemetry.low_power_factor?(0.84)
      assert Telemetry.low_power_factor?(-0.88)
      assert Telemetry.low_power_factor?(0.0)
      refute Telemetry.low_power_factor?(0.92)
      refute Telemetry.low_power_factor?(0.985)
      refute Telemetry.low_power_factor?(-0.96)
      refute Telemetry.low_power_factor?(nil)
    end
  end

  describe "energy_summary/1" do
    test "prioritizes bidirectional ept_c and ept_g with explicit Net Import direction and formula" do
      reading = %Reading{ept_c: 142.5, ept_g: 42.5, ept: 999.0}

      assert Telemetry.energy_summary(reading) == %{
               mode: :bidirectional,
               consumed: 142.5,
               generated: 42.5,
               net_direction: :import,
               net_magnitude: 100.0,
               net_basis: "Con − Gen"
             }
    end

    test "reports Net Export with positive magnitude when ept_g exceeds ept_c" do
      reading = %Reading{ept_c: 310.4, ept_g: 3835.55}

      summary = Telemetry.energy_summary(reading)
      assert summary.mode == :bidirectional
      assert summary.net_direction == :export
      assert_in_delta summary.net_magnitude, 3525.15, 0.001
      assert summary.net_basis == "Gen − Con"
    end

    test "falls back to ept when bidirectional fields are nil" do
      reading = %Reading{ept_c: nil, ept_g: nil, ept: 512.4}
      assert Telemetry.energy_summary(reading) == %{mode: :total, total: 512.4}
    end

    test "returns unavailable when all energy fields are nil" do
      assert Telemetry.energy_summary(%Reading{}) == %{mode: :unavailable}
      assert Telemetry.energy_summary(nil) == %{mode: :unavailable}
    end
  end

  describe "phase_matrix/1" do
    test "separates active phases (>= 5.0V) from inactive phases (nil or < 5.0V)" do
      reading = %Reading{
        uarms: 221.4,
        ubrms: 3.2,
        ucrms: nil,
        iarms: 10.5,
        pa: 2100.0,
        qa: 300.0,
        sa: nil,
        pfa: 0.91
      }

      matrix = Telemetry.phase_matrix(reading)
      assert Enum.map(matrix.active_phases, & &1.key) == [:a]
      assert Enum.map(matrix.inactive_phases, & &1.key) == [:b, :c]

      [phase_a] = matrix.active_phases
      assert phase_a.load_share_pct == 100.0
      assert phase_a.low_pf?
      assert matrix.has_reactive_power?
      refute matrix.has_apparent_power?
      assert matrix.has_power_factor?
    end

    test "shows all non-nil phases (>= 0.0V) when inactive_voltage_v is set to 0.0" do
      reading = %Reading{
        uarms: 127.0,
        ubrms: 0.0,
        ucrms: nil,
        pa: 500.0,
        pb: 0.0
      }

      matrix = Telemetry.phase_matrix(reading, inactive_voltage_v: 0.0)
      assert Enum.map(matrix.active_phases, & &1.key) == [:a, :b]
      assert Enum.map(matrix.inactive_phases, & &1.key) == [:c]
    end
  end

  describe "secondary_groups/1" do
    test "omits any diagnostic group whose registers are all nil" do
      reading = %Reading{
        pga: nil,
        pgb: nil,
        pgc: nil,
        yuaub: 120.1,
        yuauc: 240.0,
        yubuc: nil,
        epa: nil,
        epb: nil,
        epc: nil,
        ept: nil,
        eqa: nil,
        eqb: nil,
        eqc: nil,
        eqt: nil
      }

      groups = Telemetry.secondary_groups(reading)
      assert Enum.map(groups, & &1.id) == ["line-angles"]
      assert hd(groups).populated_count == 2
    end

    test "separates per-phase active energy and reactive energy into distinct diagnostic groups" do
      reading = %Reading{
        pga: 12.5,
        epa: 410.0,
        eqa: 25.0,
        eqt: 75.0
      }

      groups = Telemetry.secondary_groups(reading)

      assert Enum.map(groups, & &1.id) == [
               "phase-angles",
               "phase-active-energy",
               "reactive-energy"
             ]

      reactive_group = Enum.find(groups, &(&1.id == "reactive-energy"))
      assert reactive_group.populated_count == 2
      assert Enum.all?(reactive_group.registers, &(&1.unit == "kvarh"))
    end

    test "returns empty list when all secondary registers are nil" do
      assert Telemetry.secondary_groups(%Reading{pt: 120.0, uarms: 220.0}) == []
    end
  end

  describe "formatters and window helpers" do
    test "normalizes supported windows and defaults invalid ones to 1h" do
      assert Telemetry.normalize_window("15m") == "15m"
      assert Telemetry.normalize_window("24h") == "24h"
      assert Telemetry.normalize_window("bogus") == "1h"
      assert Telemetry.normalize_window(nil) == "1h"
    end

    test "auto-scales power units between W and kW" do
      assert Telemetry.format_power(485.24) == {"485.2", "W"}
      assert Telemetry.format_power(1540.0) == {"1.54", "kW"}
      assert Telemetry.format_power(-2450.0) == {"-2.45", "kW"}
      assert Telemetry.format_power(nil) == {"—", "W"}
    end

    test "formats reactive power with explicit + / - sign for inductive vs capacitive loads" do
      assert Telemetry.format_reactive_power(320.4) == {"+320.4", "VAr"}
      assert Telemetry.format_reactive_power(-185.6) == {"-185.6", "VAr"}
      assert Telemetry.format_reactive_power(1450.0) == {"+1.45", "kVAr"}
      assert Telemetry.format_reactive_power(-2300.0) == {"-2.30", "kVAr"}
      assert Telemetry.format_reactive_power(0.0) == {"0.0", "VAr"}
      assert Telemetry.format_reactive_power(nil) == {"—", "VAr"}
    end
  end
end
