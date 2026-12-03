defmodule Trivoltex.Energy.AnalyticsChartsTest do
  use Trivoltex.DataCase, async: true

  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy
  alias Trivoltex.Energy.AnalyticsCharts
  alias Trivoltex.Energy.DailyOverview
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Energy.TimeRange
  alias Trivoltex.Repo

  defp insert_reading!(device, inserted_at, attrs) do
    %Reading{device_id: device.id, inserted_at: DateTime.truncate(inserted_at, :second)}
    |> Reading.changeset(attrs)
    |> Repo.insert!()
  end

  describe "Chart 1 — build_consumption_from_points/4 & load_overview_consumption/4" do
    test "includes active phases A and C, omits inactive phase B, and clamps negative export power to 0" do
      range =
        TimeRange.build_custom(
          ~U[2026-11-30 12:00:00Z],
          ~U[2026-11-30 13:00:00Z],
          "America/Sao_Paulo"
        )

      spec = TimeRange.bucket_spec(range)

      points = [
        %{
          t: DateTime.to_unix(~U[2026-11-30 12:05:00Z], :millisecond),
          pt: 1200.0,
          pa: 500.0,
          pb: 0.0,
          pc: 700.0,
          uarms: 127.0,
          ubrms: 0.0,
          ucrms: 126.5
        },
        %{
          t: DateTime.to_unix(~U[2026-11-30 12:10:00Z], :millisecond),
          pt: -2400.0,
          pa: -1200.0,
          pb: 0.0,
          pc: -1200.0,
          uarms: 128.0,
          ubrms: 0.0,
          ucrms: 127.5
        }
      ]

      payload = AnalyticsCharts.build_consumption_from_points(points, range, spec)
      keys = Enum.map(payload.series, & &1.key)

      assert keys == ["total", "phase_a", "phase_c"]
      assert payload.show_phases == true

      total_series = Enum.find(payload.series, &(&1.key == "total"))
      assert Enum.map(total_series.points, &Enum.at(&1, 1)) == [1200.0, 0.0]
    end

    test "OverviewLive plots per-phase lines for a single consumption meter and total-only for multiple consumption meters" do
      dev1 = device_fixture(%{name: "Load Meter 1", ref: "load-1"})
      dev2 = device_fixture(%{name: "Load Meter 2", ref: "load-2"})

      range =
        TimeRange.build_custom(
          ~U[2026-11-30 14:00:00Z],
          ~U[2026-11-30 15:00:00Z],
          "America/Sao_Paulo"
        )

      insert_reading!(dev1, ~U[2026-11-30 14:15:00Z], %{
        pt: 300.0,
        pa: 120.0,
        pb: 0.0,
        pc: 180.0,
        uarms: 127.0,
        ubrms: 0.0,
        ucrms: 127.0,
        ept: 10.0
      })

      single_overview = DailyOverview.load_range(range)
      assert single_overview.consumption_chart.show_phases == true
      assert single_overview.consumption_chart.meter_count == 1
      assert single_overview.consumption_chart.source_mode == "load_consumption"

      assert Enum.map(single_overview.consumption_chart.series, & &1.key) == [
               "total",
               "phase_a",
               "phase_c"
             ]

      insert_reading!(dev2, ~U[2026-11-30 14:15:00Z], %{
        pt: 450.0,
        pa: 200.0,
        pb: 0.0,
        pc: 250.0,
        uarms: 127.0,
        ubrms: 0.0,
        ucrms: 127.0,
        ept: 20.0
      })

      multi_overview = DailyOverview.load_range(range)
      assert multi_overview.consumption_chart.show_phases == false
      assert multi_overview.consumption_chart.meter_count == 2
      assert Enum.map(multi_overview.consumption_chart.series, & &1.key) == ["total"]

      [total_series] = multi_overview.consumption_chart.series
      assert [[_t, total_w]] = total_series.points
      assert_in_delta total_w, 750.0, 0.01
    end

    test "OverviewLive prefers bidirectional main meter over an unconfigured unidirectional RIG and does not double-count" do
      house = device_fixture(%{name: "House Bidir", ref: "house-bidir"})
      rig = device_fixture(%{name: "Idle RIG", ref: "rig-unidir"})

      range =
        TimeRange.build_custom(
          ~U[2026-11-30 03:00:00Z],
          ~U[2026-11-30 05:00:00Z],
          "America/Sao_Paulo"
        )

      # Pre-range baselines
      insert_reading!(house, ~U[2026-11-30 02:55:00Z], %{ept_g: 4000.0, ept_c: 650.0, pt: 850.0})
      insert_reading!(rig, ~U[2026-11-30 02:55:00Z], %{ept: 300.0, pt: 140.0})

      insert_reading!(house, ~U[2026-11-30 03:30:00Z], %{
        pt: 850.0,
        pa: 350.0,
        pc: 500.0,
        uarms: 127.0,
        ucrms: 127.0,
        ept_g: 4000.0,
        ept_c: 650.85
      })

      insert_reading!(rig, ~U[2026-11-30 03:30:00Z], %{
        pt: 140.0,
        pa: 40.0,
        pc: 100.0,
        uarms: 127.0,
        ucrms: 127.0,
        ept: 300.14
      })

      overview = DailyOverview.load_range(range)

      # Chart 1 selects house (850 W), NOT the 140 W RIG
      assert overview.consumption_chart.source_mode == "grid_import"
      assert overview.consumption_chart.meter_count == 1
      total_series = Enum.find(overview.consumption_chart.series, &(&1.key == "total"))
      assert [[_t, total_w]] = total_series.points
      assert_in_delta total_w, 850.0, 0.01

      # Chart 2 uses house ept_c (0.85 kWh) ONLY — NOT 0.85 + 0.14
      assert overview.gen_vs_con_chart.source_mode == "grid_exchange"
      assert_in_delta overview.gen_vs_con_chart.totals.consumption_kwh, 0.85, 0.001
    end

    test "devices with include_in_overview: false are excluded from DailyOverview" do
      rig =
        device_fixture(%{
          name: "Excluded RIG",
          ref: "rig-excluded",
          include_in_overview: false
        })

      range =
        TimeRange.build_custom(
          ~U[2026-11-30 03:00:00Z],
          ~U[2026-11-30 05:00:00Z],
          "America/Sao_Paulo"
        )

      insert_reading!(rig, ~U[2026-11-30 03:30:00Z], %{pt: 140.0, ept: 300.14})

      overview = DailyOverview.load_range(range)
      assert overview.devices == []
      assert overview.excluded_active_count == 1
      assert overview.consumption_chart.series == []
      assert overview.gen_vs_con_chart.points == []
    end
  end

  describe "Chart 2 — load_generation_vs_consumption/2 (TZ alignment, LATERAL baseline & per-phase views)" do
    test "aligns generation and consumption buckets and emits 0.0 (not nil) during zero-generation periods" do
      bidir = device_fixture(%{name: "Main Solar", ref: "solar-1"})

      range =
        TimeRange.build_custom(
          ~U[2026-11-30 03:00:00Z],
          ~U[2026-11-30 06:00:00Z],
          "America/Sao_Paulo"
        )

      insert_reading!(bidir, ~U[2026-11-30 02:55:00Z], %{ept_g: 100.0, ept_c: 50.0, pt: 200.0})
      insert_reading!(bidir, ~U[2026-11-30 03:10:00Z], %{ept_g: 100.0, ept_c: 50.8, pt: 250.0})
      insert_reading!(bidir, ~U[2026-11-30 05:10:00Z], %{ept_g: 102.5, ept_c: 51.0, pt: -1800.0})

      payload = AnalyticsCharts.load_generation_vs_consumption(range, device_id: bidir.id)

      assert_in_delta payload.totals.generation_kwh, 2.5, 0.001
      assert_in_delta payload.totals.consumption_kwh, 1.0, 0.001
      assert_in_delta payload.totals.balance_kwh, 1.5, 0.001

      night_pt =
        Enum.find(payload.points, fn p ->
          is_number(p.consumption) and p.consumption > 0.5 and p.generation == 0.0
        end)

      assert night_pt != nil
      assert night_pt.generation == 0.0
      assert_in_delta night_pt.balance, -0.8, 0.001
    end

    test "aligns :daily (7d) and :hourly (24h) buckets accurately in America/Sao_Paulo with zero 6-hour drift" do
      bidir = device_fixture(%{name: "BRT Solar", ref: "brt-solar"})

      # 7d daily range covering Nov 29 – Dec 01 BRT
      daily_range =
        TimeRange.build_custom(
          ~U[2026-11-28 03:00:00Z],
          ~U[2026-12-02 03:00:00Z],
          "America/Sao_Paulo"
        )

      # Pre-range baseline 48 hours earlier (proves JOIN LATERAL >24h lookback!)
      insert_reading!(bidir, ~U[2026-11-26 02:00:00Z], %{ept_g: 500.0, ept_c: 100.0})

      # Reading at 2026-12-01 01:30:00Z = 2026-11-30 22:30 BRT -> must land on 30/11!
      insert_reading!(bidir, ~U[2026-12-01 01:30:00Z], %{ept_g: 512.5, ept_c: 103.2})

      daily_payload =
        AnalyticsCharts.load_generation_vs_consumption(daily_range, device_id: bidir.id)

      assert daily_payload.granularity == "daily"
      assert_in_delta daily_payload.totals.generation_kwh, 12.5, 0.001
      assert_in_delta daily_payload.totals.consumption_kwh, 3.2, 0.001

      nov30_slot = Enum.find(daily_payload.points, &(&1.label == "30/11"))
      assert nov30_slot != nil
      assert_in_delta nov30_slot.generation, 12.5, 0.001
      assert_in_delta nov30_slot.consumption, 3.2, 0.001

      # Hourly range (24h): reading at 15:30Z = 12:30 BRT must land on "12:00" slot
      hourly_range =
        TimeRange.build_custom(
          ~U[2026-11-30 03:00:00Z],
          ~U[2026-12-01 03:00:00Z],
          "America/Sao_Paulo"
        )

      insert_reading!(bidir, ~U[2026-11-30 15:30:00Z], %{ept_g: 510.0, ept_c: 102.0})

      hourly_payload =
        AnalyticsCharts.load_generation_vs_consumption(hourly_range, device_id: bidir.id)

      assert hourly_payload.granularity == "hourly"
      noon_slot = Enum.find(hourly_payload.points, &(&1.label == "12:00"))
      assert noon_slot != nil
      assert_in_delta noon_slot.generation, 10.0, 0.001
      assert_in_delta noon_slot.consumption, 2.0, 0.001
    end

    test "exposes phase_gen and phase_con views when per-phase energy registers exist" do
      sm3egw = device_fixture(%{name: "SM-3EGW", ref: "sm3egw-1", role: :bidirectional})

      range =
        TimeRange.build_custom(
          ~U[2026-11-30 12:00:00Z],
          ~U[2026-11-30 13:00:00Z],
          "America/Sao_Paulo"
        )

      insert_reading!(sm3egw, ~U[2026-11-30 11:55:00Z], %{
        ept_g: 100.0,
        epa_g: 50.0,
        epc_g: 50.0,
        ept_c: 20.0,
        epa_c: 10.0,
        epc_c: 10.0
      })

      insert_reading!(sm3egw, ~U[2026-11-30 12:15:00Z], %{
        ept_g: 103.0,
        epa_g: 51.8,
        epc_g: 51.2,
        ept_c: 20.5,
        epa_c: 10.2,
        epc_c: 10.3
      })

      payload = AnalyticsCharts.load_generation_vs_consumption(range, device_id: sm3egw.id)
      assert payload.available_views == ["comparison", "phase_gen", "phase_con"]
      assert payload.default_view == "comparison"
      assert_in_delta payload.phase_gen.totals["phase_a"], 1.8, 0.001
      assert_in_delta payload.phase_gen.totals["phase_c"], 1.2, 0.001
      assert_in_delta payload.phase_con.totals["phase_a"], 0.2, 0.001
      assert_in_delta payload.phase_con.totals["phase_c"], 0.3, 0.001
    end

    test "includes phase_gen alongside phase_con in fleet load_consumption overview while keeping single-device register-driven" do
      load_meter = device_fixture(%{name: "Load 3P", ref: "load-3p-1", role: :consumption})

      range =
        TimeRange.build_custom(
          ~U[2026-11-30 12:00:00Z],
          ~U[2026-11-30 13:00:00Z],
          "America/Sao_Paulo"
        )

      insert_reading!(load_meter, ~U[2026-11-30 11:55:00Z], %{
        pt: 500.0,
        ept: 100.0,
        epa: 40.0,
        epc: 60.0
      })

      insert_reading!(load_meter, ~U[2026-11-30 12:15:00Z], %{
        pt: 600.0,
        ept: 101.5,
        epa: 40.6,
        epc: 60.9
      })

      overview = DailyOverview.load_range(range)
      gvc = overview.gen_vs_con_chart

      assert gvc.source_mode == "load_consumption"
      assert gvc.default_view == "comparison"
      assert gvc.available_views == ["comparison", "phase_gen", "phase_con"]
      assert is_nil(gvc.phase_gen)
      assert_in_delta gvc.totals.generation_kwh, 0.0, 0.001
      assert_in_delta gvc.totals.consumption_kwh, 1.5, 0.001
      assert_in_delta gvc.totals.balance_kwh, -1.5, 0.001
      assert_in_delta gvc.phase_con.totals["phase_a"], 0.6, 0.001
      assert_in_delta gvc.phase_con.totals["phase_c"], 0.9, 0.001

      single = AnalyticsCharts.load_generation_vs_consumption(range, device_id: load_meter.id)
      assert single.source_mode == "load_consumption"
      assert single.available_views == ["phase_con"]
      assert single.default_view == "phase_con"
    end

    test "overlays downstream submeter in grid_exchange without double-counting and exposes its per-phase consumption" do
      bidir =
        device_fixture(%{
          name: "SW Bidirec. Lite",
          ref: "bidir-topo-1",
          role: :bidirectional
        })

      sub =
        device_fixture(%{
          name: "SM-31W",
          ref: "sm31w-topo-1",
          role: :consumption,
          parent_device_id: bidir.id
        })

      range =
        TimeRange.build_custom(
          ~U[2026-11-30 12:00:00Z],
          ~U[2026-11-30 13:00:00Z],
          "America/Sao_Paulo"
        )

      # Pre-range baselines
      insert_reading!(bidir, ~U[2026-11-30 11:55:00Z], %{ept_g: 200.0, ept_c: 50.0, pt: 400.0})

      insert_reading!(sub, ~U[2026-11-30 11:55:00Z], %{
        pt: 150.0,
        ept: 80.0,
        epa: 30.0,
        epc: 50.0
      })

      # In-range readings: bidir +3.0 injected / +1.2 imported; sub +0.45 consumed (0.20 A + 0.25 C)
      insert_reading!(bidir, ~U[2026-11-30 12:20:00Z], %{ept_g: 203.0, ept_c: 51.2, pt: -1500.0})

      insert_reading!(sub, ~U[2026-11-30 12:20:00Z], %{
        pt: 220.0,
        ept: 80.45,
        epa: 30.2,
        epc: 50.25
      })

      overview = DailyOverview.load_range(range)
      gvc = overview.gen_vs_con_chart

      # Grid exchange totals use ONLY bidir (never double-counts SM-31W!)
      assert gvc.source_mode == "grid_exchange"
      assert_in_delta gvc.totals.generation_kwh, 3.0, 0.001
      assert_in_delta gvc.totals.consumption_kwh, 1.2, 0.001
      assert_in_delta gvc.totals.balance_kwh, 1.8, 0.001

      # Submeter overlaid as reference series + per-phase consumption fallback
      assert gvc.has_submeter == true
      assert gvc.submeter_label == "SM-31W"
      assert_in_delta gvc.totals.submeter_kwh, 0.45, 0.001
      assert gvc.available_views == ["comparison", "phase_gen", "phase_con"]
      assert_in_delta gvc.phase_con.totals["phase_a"], 0.2, 0.001
      assert_in_delta gvc.phase_con.totals["phase_c"], 0.25, 0.001

      # Overview device metadata exposes parent_device_name for summary card badge
      sub_card = Enum.find(overview.devices, &(&1.id == sub.id))
      assert sub_card.parent_device_id == bidir.id
      assert sub_card.parent_device_name == "SW Bidirec. Lite"
    end
  end

  describe "Chart 3 — generation active & reactive power (qt gating & clamp-before-average)" do
    test "masks reactive power to nil when pt >= 0 on bidirectional meters, and keeps qt unconditionally on dedicated generation meters" do
      bidir = device_fixture(%{name: "Solar Inverter", ref: "inv-1"})

      range =
        TimeRange.build_custom(
          ~U[2026-11-30 13:00:00Z],
          ~U[2026-11-30 14:00:00Z],
          "America/Sao_Paulo"
        )

      insert_reading!(bidir, ~U[2026-11-30 13:10:00Z], %{
        pt: -3200.0,
        qt: -245.5,
        ept_g: 4100.0,
        ept_c: 650.0
      })

      insert_reading!(bidir, ~U[2026-11-30 13:20:00Z], %{
        pt: 400.0,
        qt: 120.0,
        ept_g: 4100.0,
        ept_c: 650.2
      })

      overview = DailyOverview.load_range(range)

      assert overview.generation_device_count == 1
      assert overview.generation_power_chart.source_mode == "grid_injection"

      assert [[_t1, active1, reactive1], [_t2, active2, reactive2]] =
               overview.generation_power_chart.points

      assert_in_delta active1, 3200.0, 0.01
      assert_in_delta reactive1, -245.5, 0.01
      assert_in_delta active2, 0.0, 0.01
      assert is_nil(reactive2)

      # Dedicated :generation meter plots abs(pt) and unconditional qt
      gen_only =
        device_fixture(%{
          name: "Dedicated Inverter",
          ref: "gen-only-1",
          role: :generation
        })

      gen_range =
        TimeRange.build_custom(
          ~U[2026-11-29 13:00:00Z],
          ~U[2026-11-29 14:00:00Z],
          "America/Sao_Paulo"
        )

      insert_reading!(gen_only, ~U[2026-11-29 13:15:00Z], %{pt: 1500.0, qt: 95.0, ept: 80.0})

      gen_overview = DailyOverview.load_range(gen_range)
      assert gen_overview.generation_device_count == 1
      assert gen_overview.generation_power_chart.source_mode == "gross_generation"
      assert [[_t, 1500.0, 95.0]] = gen_overview.generation_power_chart.points
    end

    test "clamps before averaging identically across DashboardLive and OverviewLive in mixed transition buckets" do
      bidir = device_fixture(%{name: "Transition Bidir", ref: "trans-1"})

      # 24h range triggers 5m (300s) :avg buckets
      range =
        TimeRange.build_custom(
          ~U[2026-11-29 12:00:00Z],
          ~U[2026-11-30 12:00:00Z],
          "America/Sao_Paulo"
        )

      # Two readings in the exact same 5-minute bucket: +600 W (import) and -400 W (export)
      insert_reading!(bidir, ~U[2026-11-30 09:01:00Z], %{
        pt: 600.0,
        qt: 300.0,
        ept_g: 10.0,
        ept_c: 5.0
      })

      insert_reading!(bidir, ~U[2026-11-30 09:02:00Z], %{
        pt: -400.0,
        qt: -150.0,
        ept_g: 10.1,
        ept_c: 5.0
      })

      series = Energy.list_telemetry_series(bidir.id, range.from_utc, range.to_utc)

      dash_gen =
        AnalyticsCharts.build_generation_power_from_points(
          series.generation_points,
          range,
          series.bucket_spec,
          role: :bidirectional
        )

      ov = DailyOverview.load_range(range)

      # Clamp-before-average: AVG(max(-600, 0), max(400, 0)) = 200.0 W; qt only from pt < 0 = -150.0 VAr
      assert [[_t1, 200.0, -150.0]] = dash_gen.points
      assert [[_t2, 200.0, -150.0]] = ov.generation_power_chart.points

      # Overview Chart 1 clamp-before-average: AVG(600, 0) = 300.0 W, NULL phases stay omitted
      assert Enum.map(ov.consumption_chart.series, & &1.key) == ["total"]
      [total_series] = ov.consumption_chart.series
      assert [[_t3, 300.0]] = total_series.points
    end
  end
end
