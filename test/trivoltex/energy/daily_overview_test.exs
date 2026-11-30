defmodule Trivoltex.Energy.DailyOverviewTest do
  use Trivoltex.DataCase, async: true

  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy.DailyOverview
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Energy.TimeRange
  alias Trivoltex.Repo

  defp insert_reading!(device, inserted_at, attrs) do
    %Reading{device_id: device.id, inserted_at: DateTime.truncate(inserted_at, :second)}
    |> Reading.changeset(attrs)
    |> Repo.insert!()
  end

  describe "compute_hourly_counter_deltas/2" do
    test "uses pre-midnight baseline for the first active hour and chains hour_max - prev_hour_max" do
      hour_stats = %{
        0 => %{min: 100.2, max: 101.5},
        1 => %{min: 101.6, max: 102.0},
        3 => %{min: 102.4, max: 104.0}
      }

      deltas = DailyOverview.compute_hourly_counter_deltas(hour_stats, 100.0)

      assert length(deltas) == 24
      assert_in_delta Enum.at(deltas, 0), 1.5, 0.0001
      assert_in_delta Enum.at(deltas, 1), 0.5, 0.0001
      assert Enum.at(deltas, 2) == nil
      assert_in_delta Enum.at(deltas, 3), 2.0, 0.0001
      assert Enum.at(deltas, 23) == nil
    end

    test "falls back to hour_max - hour_min only when no prior baseline exists" do
      hour_stats = %{
        9 => %{min: 50.0, max: 51.25},
        10 => %{min: 51.4, max: 53.0}
      }

      deltas = DailyOverview.compute_hourly_counter_deltas(hour_stats, nil)

      assert Enum.at(deltas, 8) == nil
      assert_in_delta Enum.at(deltas, 9), 1.25, 0.0001
      assert_in_delta Enum.at(deltas, 10), 1.75, 0.0001
    end

    test "clamps negative deltas to 0.0 on meter counter resets and resumes cleanly afterwards" do
      hour_stats = %{
        12 => %{min: 200.0, max: 205.0},
        13 => %{min: 0.1, max: 1.2},
        14 => %{min: 1.3, max: 2.5}
      }

      deltas = DailyOverview.compute_hourly_counter_deltas(hour_stats, 199.0)

      assert_in_delta Enum.at(deltas, 12), 6.0, 0.0001
      assert_in_delta Enum.at(deltas, 13), 0.0, 0.0001
      assert_in_delta Enum.at(deltas, 14), 1.3, 0.0001
    end
  end

  describe "timezone boundary slicing and normalization" do
    test "normalizes invalid timezone names back to America/Sao_Paulo" do
      assert DailyOverview.normalize_timezone("UTC") == "UTC"
      assert DailyOverview.normalize_timezone("America/Sao_Paulo") == "America/Sao_Paulo"
      assert DailyOverview.normalize_timezone("Mars/Olympus_Mons") == "America/Sao_Paulo"
      assert DailyOverview.normalize_timezone("'; DROP TABLE readings; --") == "America/Sao_Paulo"
      assert DailyOverview.normalize_timezone(nil) == "America/Sao_Paulo"
    end

    test "slices days on local midnight instead of UTC midnight" do
      meter = device_fixture(%{name: "Grid Meter", ref: "GRID-TZ"})

      # 2026-11-30 01:30:00 UTC is 2026-11-29 22:30:00 in America/Sao_Paulo (UTC-3)
      insert_reading!(meter, ~U[2026-11-30 01:30:00Z], %{pt: 800.0, ept_g: 10.0, ept_c: 20.0})

      # 2026-11-30 03:05:00 UTC is 2026-11-30 00:05:00 in America/Sao_Paulo (bucket 1, hour 0)
      insert_reading!(meter, ~U[2026-11-30 03:05:00Z], %{pt: 600.0, ept_g: 10.0, ept_c: 21.5})

      sp_nov_29 = DailyOverview.load(~D[2026-11-29], timezone: "America/Sao_Paulo")
      sp_nov_30 = DailyOverview.load(~D[2026-11-30], timezone: "America/Sao_Paulo")

      assert [%{id: id_29}] = sp_nov_29.devices
      assert id_29 == meter.id
      # 22:30 = (22 * 60 + 30) / 5 = bucket 270
      assert [%{points: [[270, 800.0]]}] = sp_nov_29.power_chart.series

      assert [%{id: id_30, summary: summary_30}] = sp_nov_30.devices
      assert id_30 == meter.id
      # 00:05 = bucket 1
      assert [%{points: [[1, 600.0]]}] = sp_nov_30.power_chart.series
      # Pre-midnight baseline from 22:30 local (ept_c = 20.0) -> 21.5 - 20.0 = 1.5 kWh
      assert_in_delta summary_30.imported_kwh, 1.5, 0.0001
      assert_in_delta summary_30.exported_kwh, 0.0, 0.0001
    end
  end

  describe "wiring-agnostic multi-device classification and SQL bucketing" do
    test "classifies meters purely by readings, aligns 5-minute AVG(pt) buckets, and keeps meters separate" do
      bidir = device_fixture(%{name: "Main Utility Grid", ref: "GRID-01"})
      load_a = device_fixture(%{name: "Workshop Subpanel", ref: "LOAD-A"})
      load_b = device_fixture(%{name: "HVAC Chiller", ref: "LOAD-B"})

      # Pre-midnight baselines (Nov 29 23:55 BRT = Nov 30 02:55 UTC)
      insert_reading!(bidir, ~U[2026-11-30 02:55:00Z], %{pt: 400.0, ept_g: 100.0, ept_c: 50.0})
      insert_reading!(load_a, ~U[2026-11-30 02:55:00Z], %{pt: 200.0, ept: 500.0})

      # Hour 12 BRT (15:00 UTC): asynchronous pushes ~45s apart inside same 5-minute bucket (12:00-12:04 -> bucket 144)
      insert_reading!(bidir, ~U[2026-11-30 15:00:10Z], %{pt: -2000.0, ept_g: 104.0, ept_c: 51.0})
      insert_reading!(bidir, ~U[2026-11-30 15:00:55Z], %{pt: -2400.0, ept_g: 105.0, ept_c: 51.0})

      insert_reading!(load_a, ~U[2026-11-30 15:00:30Z], %{pt: 900.0, ept: 502.5})
      insert_reading!(load_a, ~U[2026-11-30 15:01:15Z], %{pt: 1100.0, ept: 503.0})

      # load_b has no pre-midnight baseline -> falls back to hour_max - hour_min
      insert_reading!(load_b, ~U[2026-11-30 15:02:00Z], %{pt: 1500.0, ept: 10.0})
      insert_reading!(load_b, ~U[2026-11-30 15:40:00Z], %{pt: 1700.0, ept: 11.2})

      overview = DailyOverview.load(~D[2026-11-30], timezone: "America/Sao_Paulo")

      assert length(overview.devices) == 3

      # Bidirectional ordered first, unidirectional alphabetically after
      [d_bidir, d_hvac, d_workshop] = overview.devices

      assert d_bidir.id == bidir.id
      assert d_bidir.mode == :bidirectional
      assert_in_delta d_bidir.summary.exported_kwh, 5.0, 0.0001
      assert_in_delta d_bidir.summary.imported_kwh, 1.0, 0.0001
      assert d_bidir.summary.net_direction == :export
      assert_in_delta d_bidir.summary.net_magnitude_kwh, 4.0, 0.0001

      assert d_hvac.id == load_b.id
      assert d_hvac.mode == :unidirectional
      assert_in_delta d_hvac.summary.consumed_kwh, 1.2, 0.0001

      assert d_workshop.id == load_a.id
      assert d_workshop.mode == :unidirectional
      assert_in_delta d_workshop.summary.consumed_kwh, 3.0, 0.0001

      # 5-minute SQL AVG(pt) alignment at bucket 144 (12:00 local)
      bidir_series = Enum.find(overview.power_chart.series, &(&1.id == bidir.id))
      workshop_series = Enum.find(overview.power_chart.series, &(&1.id == load_a.id))

      assert bidir_series.points == [[144, -2200.0]]
      assert workshop_series.points == [[144, 1000.0]]

      # Hourly chart has 4 independent non-stacked series: exported, imported, HVAC, Workshop
      assert length(overview.hourly_chart.series) == 4
      exported_s = Enum.find(overview.hourly_chart.series, &(&1.id == "#{bidir.id}:exported"))
      imported_s = Enum.find(overview.hourly_chart.series, &(&1.id == "#{bidir.id}:imported"))
      assert_in_delta Enum.at(exported_s.values, 12), 5.0, 0.001
      assert_in_delta Enum.at(imported_s.values, 12), 1.0, 0.001
    end
  end

  describe "load_range/2 adaptive bucketing and hourly/daily energy grouping" do
    test "uses raw points and hourly deltas for <= 2h ranges, and 30m avg + daily deltas for 7d ranges" do
      meter = device_fixture(%{name: "Workshop Load", ref: "WK-01"})

      # Baseline before range
      insert_reading!(meter, ~U[2026-11-28 11:55:00Z], %{pt: 500.0, ept: 100.0})
      # Day 1 (Nov 28) readings 30s apart
      insert_reading!(meter, ~U[2026-11-28 12:10:00Z], %{pt: 1000.0, ept: 102.0})
      insert_reading!(meter, ~U[2026-11-28 12:10:30Z], %{pt: 1400.0, ept: 103.5})
      # Day 3 (Nov 30) reading
      insert_reading!(meter, ~U[2026-11-30 12:10:00Z], %{pt: 800.0, ept: 110.0})

      # 1h custom range around Nov 28 12:00-13:00 UTC -> raw readings + hourly bars
      short_range =
        TimeRange.build_custom(~U[2026-11-28 12:00:00Z], ~U[2026-11-28 13:00:00Z], "UTC")

      short_overview = DailyOverview.load_range(short_range)
      assert short_overview.bucket_spec.mode == :raw
      assert short_overview.energy_granularity == :hourly
      assert [dev_short] = short_overview.devices
      assert_in_delta dev_short.summary.consumed_kwh, 3.5, 0.001
      assert [%{points: [[_, 1000.0], [_, 1400.0]]}] = short_overview.power_chart.series

      # 7d custom range -> 30-minute AVG power buckets + daily energy bars
      long_range =
        TimeRange.build_custom(~U[2026-11-24 00:00:00Z], ~U[2026-12-01 00:00:00Z], "UTC")

      long_overview = DailyOverview.load_range(long_range)
      assert long_overview.bucket_spec.bucket_seconds == 1_800
      assert long_overview.energy_granularity == :daily
      assert [dev_long] = long_overview.devices
      # 103.5 - 100.0 (Nov 28) + 110.0 - 103.5 (Nov 30) = 10.0 kWh total in range
      assert_in_delta dev_long.summary.consumed_kwh, 10.0, 0.001

      # 11:55 (500.0) in 11:30 bucket, 12:10+12:10:30 (avg 1200.0) in 12:00 bucket, Nov 30 (800.0)
      assert [%{points: [[t1, 500.0], [t2, 1200.0], [t3, 800.0]]}] =
               long_overview.power_chart.series

      assert is_integer(t1) and is_integer(t2) and is_integer(t3)
      assert long_overview.energy_chart.granularity == "daily"
      assert length(long_overview.energy_chart.slots) >= 7
      assert hd(long_overview.energy_chart.slots).short_label == "24/11"
    end
  end
end
