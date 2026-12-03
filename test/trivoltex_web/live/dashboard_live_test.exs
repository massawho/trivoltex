defmodule TrivoltexWeb.DashboardLiveTest do
  use TrivoltexWeb.ConnCase, async: true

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

  describe "empty and standby states" do
    test "renders empty fleet guidance when no devices exist", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/telemetry")

      assert has_element?(view, "#empty-fleet-state")
      refute has_element?(view, "#primary-telemetry-ledger")
    end

    test "renders waiting state when selected device has no readings yet", %{conn: conn} do
      device = device_fixture(%{name: "Main Panel", ref: "MP-01"})

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{device.id}")

      assert has_element?(view, "#waiting-for-readings-state")
      assert render(view) =~ "Main Panel"
      assert render(view) =~ "MP-01"
    end
  end

  describe "data-driven electrical rendering & progressive disclosure" do
    test "adapts dynamically to bidirectional meters with sparse registers and inactive phases",
         %{
           conn: conn
         } do
      device = device_fixture(%{name: "Solar Inverter Meter", ref: "SOL-01"})

      {:ok, _reading} =
        Energy.create_reading(device.ref, %{
          pt: -1850.0,
          pa: -1850.0,
          pb: 0.0,
          pc: nil,
          uarms: 221.5,
          ubrms: 1.2,
          ucrms: nil,
          iarms: 8.4,
          pfa: 0.89,
          pft: 0.89,
          freq: 60.01,
          ept_c: 310.4,
          ept_g: 520.9
        })

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{device.id}")

      assert has_element?(view, "#primary-telemetry-ledger")
      assert has_element?(view, "#power-direction-badge", "Exportando")
      assert has_element?(view, "#metric-pt-value", "-1.85")
      assert has_element?(view, "#metric-ept-c")
      assert has_element?(view, "#metric-ept-g")
      assert has_element?(view, "#metric-energy-net", "Exportação Líquida")
      assert has_element?(view, "#metric-energy-net", "Ger − Con")
      assert has_element?(view, "#metric-energy-net", "210.50 kWh")
      refute has_element?(view, "#metric-ept-total")
      assert has_element?(view, "#pft-warning-badge")

      # Unreported optional fields are hidden cleanly
      refute has_element?(view, "#metric-tpsd")
      refute has_element?(view, "#metric-st")
      refute has_element?(view, "#metric-itrms")

      # Active vs inactive phase handling + system Total row
      assert has_element?(view, "#phase-row-a")
      assert has_element?(view, "#phase-row-total")
      assert has_element?(view, "#phase-row-total", "100%")
      refute has_element?(view, "#phase-row-b")
      refute has_element?(view, "#phase-row-c")
      assert has_element?(view, "#inactive-phases-bar")
      assert has_element?(view, "#inactive-phase-chip-b")
      assert has_element?(view, "#inactive-phase-chip-c")

      # Inspect raw inactive details on demand
      refute has_element?(view, "#inactive-phases-details")
      view |> element("#toggle-inactive-phases-btn") |> render_click()
      assert has_element?(view, "#inactive-phases-details")

      # All secondary diagnostic registers are nil -> Diagnostics button and drawer hidden
      refute has_element?(view, "#diagnostics-drawer-trigger")
      refute has_element?(view, "#diagnostics-drawer")
    end

    test "falls back to ept, shows tpsd, formats signed VAr, and discloses populated groups in slide-over drawer",
         %{conn: conn} do
      device = device_fixture(%{name: "Factory Feeder A", ref: "FAC-01"})

      {:ok, _reading} =
        Energy.create_reading(device.ref, %{
          pt: 4200.0,
          qt: 640.0,
          st: 4250.0,
          pa: 1400.0,
          pb: 1420.0,
          pc: 1380.0,
          qa: 210.0,
          qb: 220.0,
          qc: 210.0,
          uarms: 220.1,
          ubrms: 220.8,
          ucrms: 219.9,
          iarms: 6.4,
          ibrms: 6.5,
          icrms: 6.3,
          itrms: 19.2,
          pfa: 0.98,
          pfb: 0.98,
          pfc: 0.99,
          pft: 0.98,
          freq: 59.98,
          tpsd: 38.4,
          ept: 12_450.75,
          epa: 4150.25,
          eqt: 890.5,
          yuaub: 120.0,
          yuauc: 240.0,
          yubuc: 120.0
        })

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{device.id}")

      assert has_element?(view, "#power-direction-badge", "Importando")
      assert has_element?(view, "#metric-phase-powers")
      assert has_element?(view, "#metric-pa", "1.40")
      assert has_element?(view, "#metric-pb", "1.42")
      assert has_element?(view, "#metric-pc", "1.38")
      assert has_element?(view, "#metric-qt", "+640.0 VAr")
      assert has_element?(view, "#metric-ept-total")
      refute has_element?(view, "#metric-ept-c")
      refute has_element?(view, "#pft-warning-badge")
      assert has_element?(view, "#metric-tpsd")
      assert has_element?(view, "#metric-st")
      assert has_element?(view, "#metric-itrms")

      # All 3 phases active -> no inactive bar, system Total row matches totals
      assert has_element?(view, "#phase-row-a")
      assert has_element?(view, "#phase-row-b")
      assert has_element?(view, "#phase-row-c")
      assert has_element?(view, "#phase-row-total", "19.20 A")
      assert has_element?(view, "#phase-row-total", "4.20 kW")
      assert has_element?(view, "#phase-row-total", "+640.0 VAr")
      assert has_element?(view, "#phase-row-total", "0.980")
      assert has_element?(view, "#phase-row-total", "100%")
      refute has_element?(view, "#inactive-phases-bar")

      # Slide-over diagnostics drawer: closed by default, badge shows populated group count (3)
      assert has_element?(view, "#diagnostics-drawer-trigger")
      assert has_element?(view, "#diagnostics-group-count", "3")
      refute has_element?(view, "#diagnostics-drawer")

      view |> element("#diagnostics-drawer-trigger") |> render_click()

      assert has_element?(view, "#diagnostics-drawer")
      refute has_element?(view, "#register-group-phase-angles")
      assert has_element?(view, "#register-group-line-angles")
      assert has_element?(view, "#register-group-phase-active-energy")
      assert has_element?(view, "#register-group-reactive-energy")

      # Close button dismisses slide-over drawer
      view |> element("#diagnostics-drawer-close") |> render_click()
      refute has_element?(view, "#diagnostics-drawer")
    end

    test "adapts active power and energy totals panel titles to the resolved meter role", %{
      conn: conn
    } do
      consumption_device = device_fixture(%{name: "Subpanel SM-31W", ref: "ROLE-CON-01"})

      {:ok, _r1} =
        Energy.create_reading(consumption_device.ref, %{
          pt: 1450.0,
          uarms: 127.2,
          freq: 60.0,
          ept: 320.5
        })

      {:ok, con_view, _html} = live(conn, ~p"/telemetry?device_id=#{consumption_device.id}")

      assert has_element?(con_view, "#net-power-panel h1", "Potência Ativa Consumida")
      assert has_element?(con_view, "#energy-totals-panel h2", "Total de Energia Consumida")
      assert has_element?(con_view, "#grid-health-panel h2", "Qualidade da Rede")

      bidirectional_device = device_fixture(%{name: "Grid Tie Meter", ref: "ROLE-BI-01"})

      {:ok, _r2} =
        Energy.create_reading(bidirectional_device.ref, %{
          pt: -920.0,
          uarms: 220.4,
          freq: 60.0,
          ept_g: 410.0,
          ept_c: 290.0
        })

      {:ok, bi_view, _html} = live(conn, ~p"/telemetry?device_id=#{bidirectional_device.id}")

      assert has_element?(bi_view, "#net-power-panel h1", "Potência Ativa Líquida")
      assert has_element?(bi_view, "#energy-totals-panel h2", "Totais de Energia")
      assert has_element?(bi_view, "#grid-health-panel h2", "Qualidade da Rede")

      generation_device =
        device_fixture(%{name: "PV String Meter", ref: "ROLE-GEN-01", role: :generation})

      {:ok, _r3} =
        Energy.create_reading(generation_device.ref, %{
          pt: -2100.0,
          uarms: 221.0,
          freq: 60.0,
          ept_g: 850.2
        })

      {:ok, gen_view, _html} = live(conn, ~p"/telemetry?device_id=#{generation_device.id}")

      assert has_element?(gen_view, "#net-power-panel h1", "Potência Ativa Gerada")
      assert has_element?(gen_view, "#energy-totals-panel h2", "Total de Energia Gerada")
      assert has_element?(gen_view, "#grid-health-panel h2", "Qualidade da Rede")
    end
  end

  describe "real-time PubSub streaming, pause/resume toggle, and chart hook updates" do
    test "updates metrics in place and pushes telemetry:append only for the selected device", %{
      conn: conn
    } do
      device_a = device_fixture(%{name: "Meter A", ref: "M-A"})
      device_b = device_fixture(%{name: "Meter B", ref: "M-B"})

      {:ok, _initial} =
        Energy.create_reading(device_a.ref, %{pt: 500.0, uarms: 220.0, pft: 0.97, freq: 60.0})

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{device_a.id}")

      assert has_element?(
               view,
               "#power-trend-chart[phx-hook='TelemetryChart'][phx-update='ignore']"
             )

      assert has_element?(
               view,
               "#voltage-trend-chart[phx-hook='TelemetryChart'][phx-update='ignore']"
             )

      assert has_element?(view, "#last-reading-timestamp[phx-hook='LocalTime']")
      assert has_element?(view, "#metric-pt-value", "500.0")

      # Reading for unselected device should be ignored
      {:ok, _other} = Energy.create_reading(device_b.ref, %{pt: 9999.0, uarms: 230.0})
      assert has_element?(view, "#metric-pt-value", "500.0")

      # Reading for selected device updates in place and pushes incremental chart append
      {:ok, _live_reading} =
        Energy.create_reading(device_a.ref, %{pt: -2100.0, uarms: 222.3, pft: 0.85, freq: 60.02})

      assert_push_event(view, "telemetry:append", %{
        device_id: device_id,
        point: %{pt: -2100.0, uarms: 222.3}
      })

      assert device_id == device_a.id
      assert has_element?(view, "#metric-pt-value", "-2.10")
      assert has_element?(view, "#power-direction-badge", "Exportando")
      assert has_element?(view, "#pft-warning-badge")
    end

    test "freezes UI updates when paused, counts buffered ticks, and refreshes immediately on resume",
         %{conn: conn} do
      device = device_fixture(%{name: "Transient Meter", ref: "TRN-01"})

      {:ok, _r1} =
        Energy.create_reading(device.ref, %{pt: 600.0, uarms: 127.4, pft: 0.96, freq: 60.0})

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{device.id}")
      assert has_element?(view, "#stream-pause-toggle", "AO VIVO")
      assert has_element?(view, "#metric-pt-value", "600.0")

      # Pause stream
      view |> element("#stream-pause-toggle") |> render_click()
      assert has_element?(view, "#stream-pause-toggle", "PAUSADO")
      refute has_element?(view, "#paused-buffer-count")

      # Incoming readings are ingested in backend but UI remains frozen with buffered count
      {:ok, _r2} =
        Energy.create_reading(device.ref, %{pt: 920.0, uarms: 126.1, pft: 0.95, freq: 60.0})

      {:ok, _r3} =
        Energy.create_reading(device.ref, %{pt: 1450.0, uarms: 125.0, pft: 0.94, freq: 60.0})

      assert has_element?(view, "#metric-pt-value", "600.0")
      assert has_element?(view, "#paused-buffer-count", "+2")

      # Resume stream -> immediately refreshes KPIs and reloads full chart series
      view |> element("#stream-pause-toggle") |> render_click()
      assert has_element?(view, "#stream-pause-toggle", "AO VIVO")
      refute has_element?(view, "#paused-buffer-count")
      assert has_element?(view, "#metric-pt-value", "1.45")
      assert_push_event(view, "telemetry:series", %{device_id: resumed_device_id})
      assert resumed_device_id == device.id
    end
  end

  describe "scalable device switcher, unified time range bar, brush zoom, and URL sync" do
    test "searches across many devices, switches device, and syncs ?device_id and ?range", %{
      conn: conn
    } do
      devices =
        for idx <- 1..55 do
          padded = String.pad_leading(Integer.to_string(idx), 3, "0")
          device_fixture(%{name: "Panel #{padded}", ref: "PNL-#{padded}"})
        end

      target = Enum.find(devices, &(&1.ref == "PNL-054"))
      {:ok, _r} = Energy.create_reading(target.ref, %{pt: 780.0, uarms: 220.0, freq: 60.0})

      {:ok, view, _html} = live(conn, ~p"/telemetry")

      # Open switcher -> bounded to 50 initially with load more button
      view |> element("#device-switcher-trigger") |> render_click()
      assert has_element?(view, "#device-switcher-panel")
      assert has_element?(view, "#device-switcher-load-more")

      # Search narrows immediately to matching meter
      view
      |> form("#device-search-form", search: %{q: "PNL-054"})
      |> render_change()

      assert has_element?(view, "#switcher_devices-#{target.id}")
      refute has_element?(view, "#device-switcher-load-more")

      # Selecting device patches URL and loads its telemetry
      view |> element("#switcher_devices-#{target.id}") |> render_click()
      assert_patched(view, ~p"/telemetry?#{[device_id: target.id, range: "1h"]}")
      assert has_element?(view, "#metric-pt-value", "780.0")

      # Open Datadog-style unified period picker popover: all 6 presets are available
      view |> element("#time-range-custom-trigger") |> render_click()
      assert has_element?(view, "#time-range-popover")

      for key <- ~w(15m 1h 6h 24h today 7d) do
        assert has_element?(view, "#range-preset-#{key}")
      end

      # Switching preset patches URL, closes popover, and pushes adaptive bucketed telemetry:series
      view |> element("#range-preset-6h") |> render_click()
      assert_patched(view, ~p"/telemetry?#{[device_id: target.id, range: "6h"]}")
      refute has_element?(view, "#time-range-popover")
      assert_push_event(view, "telemetry:series", %{window_seconds: 21_600, bucket_seconds: 60})

      # Step backward shifts the active 6h window to a pinned custom range
      view |> element("#time-range-step-prev") |> render_click()
      assert has_element?(view, "#time-range-pinned-badge")
      assert has_element?(view, "#time-range-reset-btn")
    end

    test "supports manual custom range picker validation, brush-to-zoom, pinned state, and reset",
         %{conn: conn} do
      device = device_fixture(%{name: "Zoom Meter", ref: "ZM-01"})

      insert_reading!(device, ~U[2026-11-30 13:15:00Z], %{pt: 410.0, uarms: 220.0, freq: 60.0})
      insert_reading!(device, ~U[2026-11-30 14:45:00Z], %{pt: 1250.0, uarms: 221.0, freq: 60.0})

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{device.id}&range=1h")
      assert has_element?(view, "#metric-pt-value", "1.25")
      refute has_element?(view, "#time-range-pinned-badge")

      # Open custom range popover and test validation errors
      view |> element("#time-range-custom-trigger") |> render_click()
      assert has_element?(view, "#time-range-popover")

      # Empty inputs rejected
      view
      |> form("#custom-range-form", range: %{from: "", to: ""})
      |> render_submit()

      assert has_element?(view, "#time-range-error")

      # Reversed range (from >= to) rejected
      view
      |> form("#custom-range-form", range: %{from: "2026-11-30 12:00", to: "2026-11-30 10:00"})
      |> render_submit()

      assert has_element?(view, "#time-range-error")

      # Valid local range (America/Sao_Paulo UTC-3: 10:00..11:00 BRT = 13:00..14:00 UTC)
      view
      |> form("#custom-range-form", range: %{from: "2026-11-30 10:00", to: "2026-11-30 11:00"})
      |> render_submit()

      assert_patched(
        view,
        ~p"/telemetry?#{[device_id: device.id, from: "2026-11-30T13:00:00Z", to: "2026-11-30T14:00:00Z"]}"
      )

      # KPIs and charts re-query strictly to the pinned window (410.0 W, not 1.25 kW)
      assert has_element?(view, "#time-range-pinned-badge")
      assert has_element?(view, "#time-range-reset-btn")
      assert has_element?(view, "#metric-pt-value", "410.0")
      refute has_element?(view, "#stream-pause-toggle")

      # Incoming live PubSub reading is ignored while pinned (does not shift X-axis or overwrite KPI)
      {:ok, _live} = Energy.create_reading(device.ref, %{pt: 9999.0, uarms: 225.0, freq: 60.0})
      _ = :sys.get_state(view.pid)
      assert has_element?(view, "#metric-pt-value", "410.0")

      # Brush-to-zoom from chart pushes select_range and updates URL + pinned window
      render_hook(view, "select_range", %{
        "from" => "2026-11-30T13:10:00.000Z",
        "to" => "2026-11-30T13:20:00.000Z"
      })

      assert_patched(
        view,
        ~p"/telemetry?#{[device_id: device.id, from: "2026-11-30T13:10:00Z", to: "2026-11-30T13:20:00Z"]}"
      )

      assert_push_event(view, "telemetry:series", %{pinned: true, bucket_seconds: 0})

      # Back to Live / reset returns to previous preset (1h) and restores live reading (9.99 kW)
      view |> element("#time-range-reset-btn") |> render_click()
      assert_patched(view, ~p"/telemetry?#{[device_id: device.id, range: "1h"]}")
      refute has_element?(view, "#time-range-pinned-badge")
      assert has_element?(view, "#stream-pause-toggle")
      assert has_element?(view, "#metric-pt-value", "10.00")
    end

    test "recovers gracefully when ?device_id is invalid", %{conn: conn} do
      device = device_fixture(%{name: "Fallback Meter", ref: "FB-01"})

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=not-a-uuid")
      assert render(view) =~ device.name
    end
  end

  describe "signed PF export handling, period rollups, chart switcher, and per-phase Today energy" do
    test "evaluates signed negative PF by magnitude, shows Export indicator, and switches right-hand chart metric",
         %{conn: conn} do
      device = device_fixture(%{name: "BiDir Solar", ref: "BD-SOL"})

      {:ok, _r} =
        Energy.create_reading(device.ref, %{
          pt: -2400.0,
          pa: -1200.0,
          pc: -1200.0,
          uarms: 127.2,
          ubrms: 0.1,
          ucrms: 126.8,
          iarms: 9.5,
          icrms: 9.6,
          pfa: -0.98,
          pfc: -0.99,
          pft: -0.99,
          freq: 60.0,
          ept_g: 500.0,
          ept_c: 120.0
        })

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{device.id}")

      # Healthy negative PF (-0.99) must NOT trigger Low PF warning, and must show Export indicator
      refute has_element?(view, "#pft-warning-badge")
      assert has_element?(view, "#pft-export-badge")
      assert has_element?(view, "#metric-pft", "-0.990")

      # Period rollup elements present; no per-phase energy registers -> TODAY column omitted
      assert has_element?(view, "#energy-rollup-today")
      assert has_element?(view, "#energy-rollup-this-cycle")
      assert has_element?(view, "#energy-rollup-last-cycle")
      refute has_element?(view, "#phase-col-today")

      # Telemetry chart titles (Potência Ativa & Tensão Eficaz (RMS))
      assert has_element?(view, "#telemetry-charts-section", "Potência Ativa")
      assert has_element?(view, "#secondary-chart-title", "Tensão Eficaz (RMS)")
      refute has_element?(view, "#telemetry-charts-section", "Tendência de Potência Ativa")
      refute has_element?(view, "#telemetry-charts-section", "Tendência de Tensão RMS")

      # Multi-metric right-hand chart switcher (Voltage -> Current -> PF -> Voltage)
      assert has_element?(view, "#chart-metric-voltage[aria-pressed='true']")
      assert has_element?(view, "#secondary-chart-unit", "V RMS")

      view |> element("#chart-metric-current") |> render_click()
      assert has_element?(view, "#chart-metric-current[aria-pressed='true']")
      assert has_element?(view, "#secondary-chart-unit", "A RMS")

      assert_push_event(view, "telemetry:metric", %{
        target_id: "voltage-trend-chart",
        metric: "current"
      })

      view |> element("#chart-metric-pf") |> render_click()
      assert has_element?(view, "#chart-metric-pf[aria-pressed='true']")
      assert has_element?(view, "#secondary-chart-unit", "|PF|")

      assert_push_event(view, "telemetry:metric", %{
        target_id: "voltage-trend-chart",
        metric: "pf"
      })
    end

    test "appends per-phase Today kWh column with BRL estimate when epa..epc are populated", %{
      conn: conn
    } do
      device = device_fixture(%{name: "Subpanel SM-31W", ref: "SUB-31W"})
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      earlier = DateTime.add(now, -600, :second)

      insert_reading!(device, earlier, %{
        pt: 1200.0,
        pa: 600.0,
        pc: 600.0,
        uarms: 127.0,
        ubrms: 0.2,
        ucrms: 126.5,
        iarms: 4.8,
        icrms: 4.9,
        pfa: 0.98,
        pfc: 0.97,
        pft: 0.97,
        freq: 60.0,
        ept: 200.0,
        epa: 80.0,
        epc: 120.0
      })

      insert_reading!(device, now, %{
        pt: 1500.0,
        pa: 700.0,
        pc: 800.0,
        uarms: 127.4,
        ubrms: 0.2,
        ucrms: 126.9,
        iarms: 5.5,
        icrms: 6.3,
        pfa: 0.98,
        pfc: 0.97,
        pft: 0.97,
        freq: 60.0,
        ept: 210.0,
        epa: 84.0,
        epc: 126.0
      })

      {:ok, view, _html} = live(conn, ~p"/telemetry?device_id=#{device.id}")

      assert has_element?(view, "#phase-col-today")
      assert has_element?(view, "#phase-today-a", "4.00 kWh")
      assert has_element?(view, "#phase-today-c", "6.00 kWh")
      assert has_element?(view, "#phase-today-total", "10.00 kWh")
      assert has_element?(view, "#phase-today-total", "R$ 11,72")
    end
  end
end
