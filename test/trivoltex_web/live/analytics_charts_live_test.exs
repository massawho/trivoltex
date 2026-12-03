defmodule TrivoltexWeb.AnalyticsChartsLiveTest do
  use TrivoltexWeb.ConnCase, async: false
  use Gettext, backend: TrivoltexWeb.Gettext

  import Phoenix.LiveViewTest
  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Repo

  defp insert_reading!(device, inserted_at, attrs) do
    %Reading{device_id: device.id, inserted_at: DateTime.truncate(inserted_at, :second)}
    |> Reading.changeset(attrs)
    |> Repo.insert!()
  end

  describe "Consolidated 4-chart placement & visibility across OverviewLive and DashboardLive" do
    test "DashboardLive renders 2x2 non-bar grid for bidirectional device and hides generation power for load-only device",
         %{conn: conn} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      bidir = device_fixture(%{name: "Bidir Meter", ref: "bidir-live-1"})
      load_with_phases = device_fixture(%{name: "Load Meter", ref: "load-live-1"})
      load_no_phases = device_fixture(%{name: "Simple Load", ref: "load-simple-1"})

      insert_reading!(bidir, DateTime.add(now, -60, :second), %{
        pt: -2500.0,
        pa: -1250.0,
        pc: -1250.0,
        qt: -180.0,
        uarms: 127.0,
        ucrms: 127.0,
        ept_g: 4200.0,
        ept_c: 655.0
      })

      insert_reading!(load_with_phases, DateTime.add(now, -60, :second), %{
        pt: 320.0,
        pa: 120.0,
        pc: 200.0,
        qt: 45.0,
        uarms: 127.0,
        ucrms: 127.0,
        ept: 312.0,
        epa: 112.0,
        epc: 200.0
      })

      insert_reading!(load_no_phases, DateTime.add(now, -60, :second), %{
        pt: 150.0,
        ept: 40.0
      })

      # Bidirectional device: 2x2 grid (Power, Voltage/Current/PF, Energy kWh, Injection Active+Reactive)
      {:ok, bidir_view, html} = live(conn, ~p"/telemetry?device_id=#{bidir.id}&range=1h")
      assert has_element?(bidir_view, "#power-trend-chart")
      assert has_element?(bidir_view, "#voltage-trend-chart")
      assert has_element?(bidir_view, "#device-gen-vs-con-chart")
      assert has_element?(bidir_view, "#device-generation-power-chart")
      refute has_element?(bidir_view, "#dashboard-consumption-chart")
      # Item #14: unqualified Inductive/Capacitive labels removed from Chart 3 i18n
      refute html =~ "\"inductive\""
      refute html =~ "\"capacitive\""

      # Load meter with per-phase energy (SM-31W): shows per-phase kWh chart, hides generation power chart
      {:ok, load_view, _html} =
        live(conn, ~p"/telemetry?device_id=#{load_with_phases.id}&range=1h")

      assert has_element?(load_view, "#power-trend-chart")
      assert has_element?(load_view, "#device-gen-vs-con-chart")
      refute has_element?(load_view, "#device-generation-power-chart")
      refute has_element?(load_view, "#dashboard-consumption-chart")

      # Simple load meter without per-phase energy: hides both Row 2 charts
      {:ok, simple_view, _html} =
        live(conn, ~p"/telemetry?device_id=#{load_no_phases.id}&range=1h")

      refute has_element?(simple_view, "#device-gen-vs-con-chart")
      refute has_element?(simple_view, "#device-generation-power-chart")
    end

    test "OverviewLive renders 4 non-bar charts and removes the legacy bar chart", %{conn: conn} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      bidir = device_fixture(%{name: "Overview Bidir", ref: "ov-bidir-1"})
      load_only = device_fixture(%{name: "Overview Load", ref: "ov-load-1"})

      insert_reading!(bidir, DateTime.add(now, -120, :second), %{
        pt: -1800.0,
        qt: -90.0,
        ept_g: 120.0,
        ept_c: 30.0
      })

      insert_reading!(load_only, DateTime.add(now, -120, :second), %{
        pt: 210.0,
        pa: 80.0,
        pc: 130.0,
        uarms: 127.0,
        ucrms: 127.0,
        ept: 45.0
      })

      {:ok, view, _html} = live(conn, ~p"/?range=today")
      assert has_element?(view, "#overview-consumption-chart")
      assert has_element?(view, "#overview-gen-vs-con-chart")
      assert has_element?(view, "#overview-generation-power-chart")
      assert has_element?(view, "#daily-power-chart")
      refute has_element?(view, "#hourly-energy-chart")
    end

    test "OverviewLive in load_consumption mode renders Energy Balance title, phase_gen tab, and updated i18n labels",
         %{conn: conn} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      load_meter =
        device_fixture(%{name: "Overview 3P Load", ref: "ov-load-3p", role: :consumption})

      insert_reading!(load_meter, DateTime.add(now, -300, :second), %{
        pt: 400.0,
        pa: 150.0,
        pc: 250.0,
        uarms: 127.0,
        ucrms: 127.0,
        ept: 50.0,
        epa: 20.0,
        epc: 30.0
      })

      insert_reading!(load_meter, DateTime.add(now, -60, :second), %{
        pt: 420.0,
        pa: 160.0,
        pc: 260.0,
        uarms: 127.0,
        ucrms: 127.0,
        ept: 50.5,
        epa: 20.2,
        epc: 30.3
      })

      {:ok, view, html} = live(conn, ~p"/?range=1h")

      assert has_element?(
               view,
               "#overview-gen-vs-con-chart-panel h2",
               gettext("Energy Balance")
             )

      chart =
        html
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#overview-gen-vs-con-chart")

      [raw_payload] = LazyHTML.attribute(chart, "data-initial-payload")
      [raw_i18n] = LazyHTML.attribute(chart, "data-i18n")

      payload = Jason.decode!(raw_payload)
      i18n = Jason.decode!(raw_i18n)

      assert payload["source_mode"] == "load_consumption"
      assert payload["default_view"] == "comparison"
      assert payload["available_views"] == ["comparison", "phase_gen", "phase_con"]

      assert i18n["tabComparison"] == gettext("Grid Injection/Supply vs. Load Consumption")
      assert i18n["tabPhaseGen"] == gettext("Injection/Supply by Phase")
      assert i18n["tabPhaseCon"] == gettext("Consumed by Phase")
      assert i18n["gridInjectionSupply"] == gettext("Grid Injection / Supply")

      assert i18n["noPhaseGenData"] ==
               gettext("No per-phase grid injection/supply registers recorded in this range")
    end
  end

  describe "DashboardLive live updates, debounced avg refresh, legend reset & sticky visibility" do
    test "raw mode appends live points (masking qt when pt >= 0), debounces Chart 2 refresh, and keeps charts sticky on transient nil frames",
         %{conn: conn} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      bidir = device_fixture(%{name: "Live Bidir", ref: "live-bidir-1"})

      insert_reading!(bidir, DateTime.add(now, -120, :second), %{
        pt: -1500.0,
        qt: -100.0,
        ept_g: 100.0,
        ept_c: 50.0
      })

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{bidir.id}&range=1h")

      # Live importing reading (pt >= 0): qt must be masked to nil in generation_power:append
      {:ok, _r1} =
        Energy.create_reading(bidir.ref, %{
          pt: 600.0,
          qt: 210.0,
          ept_g: 100.0,
          ept_c: 50.4
        })

      assert_push_event(view, "generation_power:append", %{
        target_id: "device-generation-power-chart",
        point: [_t, active_w, nil]
      })

      assert active_w == 0.0

      # Flush debounced timer -> Chart 2 live-updates with live_refresh: true
      send(view.pid, :flush_live_refresh)
      _ = :sys.get_state(view.pid)

      assert_push_event(view, "gen_vs_con:update", %{
        target_id: "device-gen-vs-con-chart",
        reset_legend: false,
        live_refresh: true
      })

      # Transient nil ept_g/ept_c reading must NOT hide either chart (sticky visibility)
      {:ok, _r2} = Energy.create_reading(bidir.ref, %{pt: -800.0, qt: -50.0})
      _ = :sys.get_state(view.pid)
      assert has_element?(view, "#device-gen-vs-con-chart")
      assert has_element?(view, "#device-generation-power-chart")
    end

    test "avg mode (6h) suppresses raw live appends and refreshes via debounced SQL update",
         %{conn: conn} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      bidir = device_fixture(%{name: "Avg Bidir", ref: "avg-bidir-1"})

      insert_reading!(bidir, DateTime.add(now, -300, :second), %{
        pt: -2000.0,
        qt: -120.0,
        ept_g: 200.0,
        ept_c: 60.0
      })

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{bidir.id}&range=6h")

      {:ok, _r} =
        Energy.create_reading(bidir.ref, %{
          pt: -2100.0,
          qt: -130.0,
          ept_g: 200.5,
          ept_c: 60.0
        })

      _ = :sys.get_state(view.pid)
      refute_push_event(view, "telemetry:append", %{})
      refute_push_event(view, "generation_power:append", %{})

      send(view.pid, :flush_live_refresh)
      _ = :sys.get_state(view.pid)

      assert_push_event(view, "telemetry:series", %{live_refresh: true, reset_legend: false})
      assert_push_event(view, "gen_vs_con:update", %{live_refresh: true, reset_legend: false})

      assert_push_event(view, "generation_power:update", %{
        live_refresh: true,
        reset_legend: false
      })
    end

    test "switching devices pushes reset_legend: true on chart updates", %{conn: conn} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      d1 = device_fixture(%{name: "Alpha Bidir", ref: "alpha-1"})
      d2 = device_fixture(%{name: "Beta Bidir", ref: "beta-1"})

      insert_reading!(d1, DateTime.add(now, -60, :second), %{pt: -1000.0, ept_g: 10.0, ept_c: 5.0})

      insert_reading!(d2, DateTime.add(now, -60, :second), %{pt: -1200.0, ept_g: 20.0, ept_c: 8.0})

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{d1.id}&range=1h")
      d2_id = d2.id
      view |> render_click("select_device", %{"id" => d2_id})

      assert_push_event(view, "telemetry:series", %{device_id: ^d2_id, reset_legend: true})
      assert_push_event(view, "gen_vs_con:update", %{reset_legend: true})
      assert_push_event(view, "generation_power:update", %{reset_legend: true})
    end
  end
end
