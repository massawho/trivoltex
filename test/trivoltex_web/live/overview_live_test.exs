defmodule TrivoltexWeb.OverviewLiveTest do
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

  describe "navigation and empty states" do
    test "renders unified time-range bar and empty fleet state when no devices exist", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#nav-overview-link")
      assert has_element?(view, "#nav-telemetry-link")
      assert has_element?(view, "#overview-time-range[phx-hook='TimeRangePicker']")
      assert has_element?(view, "#overview-empty-fleet")
      refute has_element?(view, "#daily-summary-strip")
    end

    test "renders empty range state with Back to Live when historical ?date= has no readings", %{
      conn: conn
    } do
      _device = device_fixture(%{name: "Main Meter", ref: "M-01"})

      {:ok, view, _html} = live(conn, ~p"/?date=2026-01-15")

      assert has_element?(view, "#overview-empty-day")
      assert has_element?(view, "#overview-historical-badge")
      assert has_element?(view, "#time-range-pinned-badge")
      assert has_element?(view, "#empty-day-today-btn")
      refute has_element?(view, "#daily-summary-strip")
    end
  end

  describe "daily summary strip, honest labels, and dual charts" do
    test "renders bidirectional export/import/net balance cards and distinct unidirectional load cards",
         %{conn: conn} do
      grid = device_fixture(%{name: "Utility Bidirectional", ref: "GRID-01"})
      hvac = device_fixture(%{name: "HVAC Subpanel", ref: "HVAC-01"})
      ev = device_fixture(%{name: "EV Charger", ref: "EV-01"})

      # Selected date: 2026-11-28 in America/Sao_Paulo
      # Pre-midnight baselines (Nov 27 23:55 BRT = Nov 28 02:55 UTC)
      insert_reading!(grid, ~U[2026-11-28 02:55:00Z], %{pt: 300.0, ept_g: 500.0, ept_c: 200.0})
      insert_reading!(hvac, ~U[2026-11-28 02:55:00Z], %{pt: 450.0, ept: 100.0})

      # Readings during Nov 28 BRT
      insert_reading!(grid, ~U[2026-11-28 15:00:00Z], %{pt: -3200.0, ept_g: 518.4, ept_c: 206.1})
      insert_reading!(hvac, ~U[2026-11-28 15:00:00Z], %{pt: 1200.0, ept: 109.75})
      insert_reading!(ev, ~U[2026-11-28 21:00:00Z], %{pt: 3600.0, ept: 40.0})
      insert_reading!(ev, ~U[2026-11-28 21:45:00Z], %{pt: 3600.0, ept: 43.25})

      {:ok, view, html} = live(conn, ~p"/?date=2026-11-28")

      assert has_element?(view, "#daily-summary-strip")
      assert has_element?(view, "#summary-card-export-#{grid.id}", "18.40")
      assert has_element?(view, "#summary-card-import-#{grid.id}", "6.10")
      assert has_element?(view, "#summary-card-net-#{grid.id}", "12.30")
      assert has_element?(view, "#summary-card-consumed-#{hvac.id}", "9.75")
      assert has_element?(view, "#summary-card-consumed-#{ev.id}", "3.25")
      assert has_element?(view, "#summary-card-export-cost-#{grid.id}", "Custo estimado R$")
      assert has_element?(view, "#summary-card-import-cost-#{grid.id}", "Custo estimado R$")
      assert has_element?(view, "#summary-card-net-cost-#{grid.id}", "Custo estimado R$")
      assert has_element?(view, "#summary-card-consumed-cost-#{hvac.id}", "Custo estimado R$")

      # Honest wiring-agnostic copy: never claims "Total Solar Generation"
      refute html =~ "Total Solar Generation"
      refute html =~ "Geração Solar Total"

      # Consolidated 4-chart non-bar HiDPI Canvas hooks wired with phx-update="ignore"
      assert has_element?(
               view,
               "#daily-power-chart[phx-hook='DailyPowerChart'][phx-update='ignore']"
             )

      assert has_element?(
               view,
               "#overview-consumption-chart[phx-hook='ConsumptionLineChart'][phx-update='ignore']"
             )

      assert has_element?(
               view,
               "#overview-gen-vs-con-chart[phx-hook='GenerationConsumptionChart'][phx-update='ignore']"
             )

      assert has_element?(
               view,
               "#overview-generation-power-chart[phx-hook='GenerationPowerChart'][phx-update='ignore']"
             )

      refute has_element?(view, "#hourly-energy-chart")
    end

    test "refreshes consumption chart over PubSub when inactive_phase_voltage_v setting changes",
         %{conn: conn} do
      meter = device_fixture(%{name: "Phase Meter", ref: "PM-SET-1"})

      {:ok, _r} =
        Energy.create_reading(meter.ref, %{
          pt: 500.0,
          pa: 200.0,
          pb: 100.0,
          pc: 200.0,
          uarms: 127.0,
          ubrms: 15.0,
          ucrms: 127.0,
          ept: 10.0
        })

      {:ok, view, _html} = live(conn, ~p"/?range=1h")

      assert has_element?(
               view,
               "#overview-consumption-chart-panel",
               "Energia consumida acumulada (Total e por Fase)"
             )

      {:ok, _updated} = Energy.update_settings(%{inactive_phase_voltage_v: 20.0})
      _ = :sys.get_state(view.pid)

      assert_push_event(view, "overview:update", %{
        consumption_chart: %{inactive_phase_voltage_v: 20.0, series: series}
      })

      assert Enum.map(series, & &1.key) == ["total", "phase_a", "phase_c"]
    end

    test "shows excluded-meters notice when all active meters have include_in_overview: false",
         %{conn: conn} do
      rig =
        device_fixture(%{name: "RIG", ref: "RIG-EXCL-1", include_in_overview: false})

      {:ok, _r} = Energy.create_reading(rig.ref, %{pt: 140.0, ept: 10.0})

      {:ok, view, _html} = live(conn, ~p"/?range=today")
      assert has_element?(view, "#overview-empty-day")
      refute has_element?(view, "#daily-summary-strip")
    end
  end

  describe "unified time range presets, custom picker, brush zoom, timezone, and live PubSub" do
    test "switches presets with adaptive bucketing and hourly vs daily bar granularity", %{
      conn: conn
    } do
      meter = device_fixture(%{name: "Main Feeder", ref: "MF-01"})
      {:ok, _r} = Energy.create_reading(meter.ref, %{pt: 600.0, ept: 10.0})

      {:ok, view, _html} = live(conn, ~p"/")

      # Default is Today (live)
      assert has_element?(view, "#time-range-preset-pill")
      assert has_element?(view, "#overview-live-badge")
      refute has_element?(view, "#time-range-pinned-badge")

      # Open Datadog-style picker and switch to 15m -> raw power readings + hourly energy bars
      view |> element("#time-range-custom-trigger") |> render_click()
      assert has_element?(view, "#range-preset-today[aria-pressed='true']")
      view |> element("#range-preset-15m") |> render_click()
      assert_patched(view, ~p"/?#{[range: "15m"]}")

      assert_push_event(view, "overview:update", %{
        power_chart: %{bucket_mode: "raw", bucket_seconds: 0},
        energy_chart: %{granularity: "hourly"}
      })

      # Open picker and switch to 7d -> 30-minute AVG buckets + daily energy bars
      view |> element("#time-range-custom-trigger") |> render_click()
      view |> element("#range-preset-7d") |> render_click()
      assert_patched(view, ~p"/?#{[range: "7d"]}")

      assert_push_event(view, "overview:update", %{
        power_chart: %{bucket_mode: "avg", bucket_seconds: 1_800},
        energy_chart: %{granularity: "daily"}
      })

      # Step backward shifts from 7d to the preceding 7-day window
      view |> element("#time-range-step-prev") |> render_click()
      assert has_element?(view, "#time-range-pinned-badge")
    end

    test "supports manual custom range picker validation, brush zoom, and synchronized KPI re-query",
         %{conn: conn} do
      load = device_fixture(%{name: "Workshop Load", ref: "WK-01"})

      # Baseline before 10:00 UTC
      insert_reading!(load, ~U[2026-11-28 09:50:00Z], %{pt: 300.0, ept: 50.0})
      # Morning window (10:00..11:00 UTC): +4.0 kWh
      insert_reading!(load, ~U[2026-11-28 10:30:00Z], %{pt: 1200.0, ept: 54.0})
      # Afternoon window (15:00..16:00 UTC): +10.0 kWh
      insert_reading!(load, ~U[2026-11-28 15:30:00Z], %{pt: 2400.0, ept: 64.0})

      {:ok, view, _html} = live(conn, ~p"/?date=2026-11-28")
      render_hook(view, "set_timezone", %{"tz" => "UTC"})
      assert has_element?(view, "#summary-card-consumed-#{load.id}", "14.00")

      # Brush-to-zoom into morning window (10:00..11:00 UTC) -> KPI re-queries to 4.00 kWh!
      render_hook(view, "select_range", %{
        "from" => "2026-11-28T10:00:00.000Z",
        "to" => "2026-11-28T11:00:00.000Z"
      })

      assert_patched(
        view,
        ~p"/?#{[from: "2026-11-28T10:00:00Z", to: "2026-11-28T11:00:00Z"]}"
      )

      assert has_element?(view, "#time-range-pinned-badge")
      assert has_element?(view, "#summary-card-consumed-#{load.id}", "4.00")

      # Open manual picker, reject invalid range, then apply afternoon window
      view |> element("#time-range-custom-trigger") |> render_click()
      assert has_element?(view, "#time-range-popover")

      view
      |> form("#custom-range-form", range: %{from: "2026-11-28 16:00", to: "2026-11-28 15:00"})
      |> render_submit()

      assert has_element?(view, "#time-range-error")

      view
      |> form("#custom-range-form", range: %{from: "2026-11-28 15:00", to: "2026-11-28 16:00"})
      |> render_submit()

      assert_patched(
        view,
        ~p"/?#{[from: "2026-11-28T15:00:00Z", to: "2026-11-28T16:00:00Z"]}"
      )

      assert has_element?(view, "#summary-card-consumed-#{load.id}", "10.00")

      # Reset returns to live Today
      view |> element("#time-range-reset-btn") |> render_click()
      assert_patched(view, ~p"/?#{[range: "today"]}")
      refute has_element?(view, "#time-range-pinned-badge")
      assert has_element?(view, "#overview-live-badge")
    end

    test "reloads overview when browser reports a different timezone", %{conn: conn} do
      meter = device_fixture(%{name: "TZ Meter", ref: "TZ-01"})
      insert_reading!(meter, ~U[2026-11-30 01:30:00Z], %{pt: 950.0, ept: 12.0})

      # In America/Sao_Paulo, 01:30 UTC is Nov 29 -> Nov 30 is empty
      {:ok, view, _html} = live(conn, ~p"/?date=2026-11-30")
      assert has_element?(view, "#overview-empty-day")

      # Switch browser timezone to UTC -> 01:30 UTC now belongs to Nov 30
      render_hook(view, "set_timezone", %{"tz" => "UTC"})

      assert has_element?(view, "#summary-card-consumed-#{meter.id}")
      assert has_element?(view, "#overview-timezone-label", "UTC")
    end

    test "debounces multi-meter live PubSub bursts when live and pauses updates when pinned",
         %{conn: conn} do
      grid = device_fixture(%{name: "Live Grid", ref: "LIVE-GRID"})
      load = device_fixture(%{name: "Live Load", ref: "LIVE-LOAD"})

      {:ok, _r1} = Energy.create_reading(grid.ref, %{pt: 500.0, ept_g: 10.0, ept_c: 20.0})
      {:ok, _r2} = Energy.create_reading(load.ref, %{pt: 300.0, ept: 5.0})

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#summary-card-export-#{grid.id}", "0.00")

      # Multi-meter burst while live -> schedules a single debounced refresh
      {:ok, _r3} = Energy.create_reading(grid.ref, %{pt: -1400.0, ept_g: 12.5, ept_c: 20.4})
      {:ok, _r4} = Energy.create_reading(load.ref, %{pt: 420.0, ept: 6.2})

      send(view.pid, :flush_live_refresh)
      _ = :sys.get_state(view.pid)

      assert has_element?(view, "#summary-card-export-#{grid.id}", "2.50")
      assert has_element?(view, "#summary-card-import-#{grid.id}", "0.40")
      assert has_element?(view, "#summary-card-consumed-#{load.id}", "1.20")
      assert_push_event(view, "overview:update", %{power_chart: _, energy_chart: _})

      # Pin to a historical range -> unsubscribes and ignores subsequent live readings
      render_hook(view, "select_range", %{
        "from" => "2026-01-10T00:00:00.000Z",
        "to" => "2026-01-10T02:00:00.000Z"
      })

      assert has_element?(view, "#overview-historical-badge")
      assert has_element?(view, "#time-range-pinned-badge")

      {:ok, _r5} = Energy.create_reading(grid.ref, %{pt: -2000.0, ept_g: 15.0, ept_c: 20.4})
      _ = :sys.get_state(view.pid)
      refute has_element?(view, "#summary-card-export-#{grid.id}")
    end
  end
end
