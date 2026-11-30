defmodule TrivoltexWeb.OverviewLiveTest do
  use TrivoltexWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy
  alias Trivoltex.Energy.DailyOverview
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Repo

  defp insert_reading!(device, inserted_at, attrs) do
    %Reading{device_id: device.id, inserted_at: DateTime.truncate(inserted_at, :second)}
    |> Reading.changeset(attrs)
    |> Repo.insert!()
  end

  describe "navigation and empty states" do
    test "renders Overview link in top nav and empty fleet state when no devices exist", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#nav-overview-link")
      assert has_element?(view, "#nav-telemetry-link")
      assert has_element?(view, "#overview-control-bar[phx-hook='OverviewTimezone']")
      assert has_element?(view, "#overview-empty-fleet")
      refute has_element?(view, "#daily-summary-strip")
    end

    test "renders empty day state when devices exist but have no readings on selected date", %{
      conn: conn
    } do
      _device = device_fixture(%{name: "Main Meter", ref: "M-01"})

      {:ok, view, _html} = live(conn, ~p"/?date=2026-01-15")

      assert has_element?(view, "#overview-empty-day")
      assert has_element?(view, "#overview-historical-badge")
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

      # Honest wiring-agnostic copy: never claims "Total Solar Generation"
      refute html =~ "Total Solar Generation"
      refute html =~ "Geração Solar Total"

      # Both HiDPI Canvas chart hooks wired with phx-update="ignore"
      assert has_element?(
               view,
               "#daily-power-chart[phx-hook='DailyPowerChart'][phx-update='ignore']"
             )

      assert has_element?(
               view,
               "#hourly-energy-chart[phx-hook='HourlyEnergyChart'][phx-update='ignore']"
             )
    end
  end

  describe "date navigation, URL sync, timezone hook, and live PubSub behavior" do
    test "steps between dates via Prev, Next, Today, and date input while syncing ?date=", %{
      conn: conn
    } do
      today = DailyOverview.local_today("America/Sao_Paulo")
      yesterday = Date.add(today, -1)

      {:ok, view, _html} = live(conn, ~p"/")

      # On Today: Next and Today buttons disabled, LIVE/STANDBY shown
      assert has_element?(view, "#date-next-btn[disabled]")
      assert has_element?(view, "#date-today-btn[disabled]")
      assert has_element?(view, "#overview-live-badge")

      # Step to yesterday -> patches URL, enables Next & Today, shows HISTORICAL
      view |> element("#date-prev-btn") |> render_click()
      assert_patched(view, ~p"/?#{[date: Date.to_iso8601(yesterday)]}")
      refute has_element?(view, "#date-next-btn[disabled]")
      refute has_element?(view, "#date-today-btn[disabled]")
      assert has_element?(view, "#overview-historical-badge")

      # Date input change patches URL
      target_date = Date.add(today, -5)

      view
      |> form("#overview-date-form", day: %{date: Date.to_iso8601(target_date)})
      |> render_change()

      assert_patched(view, ~p"/?#{[date: Date.to_iso8601(target_date)]}")

      # Quick Today button returns to today
      view |> element("#date-today-btn") |> render_click()
      assert_patched(view, ~p"/?#{[date: Date.to_iso8601(today)]}")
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

    test "debounces multi-meter live PubSub bursts on Today and disables live updates on past dates",
         %{conn: conn} do
      grid = device_fixture(%{name: "Live Grid", ref: "LIVE-GRID"})
      load = device_fixture(%{name: "Live Load", ref: "LIVE-LOAD"})

      {:ok, _r1} = Energy.create_reading(grid.ref, %{pt: 500.0, ept_g: 10.0, ept_c: 20.0})
      {:ok, _r2} = Energy.create_reading(load.ref, %{pt: 300.0, ept: 5.0})

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#summary-card-export-#{grid.id}", "0.00")

      # Multi-meter burst on Today -> schedules a single debounced refresh
      {:ok, _r3} = Energy.create_reading(grid.ref, %{pt: -1400.0, ept_g: 12.5, ept_c: 20.4})
      {:ok, _r4} = Energy.create_reading(load.ref, %{pt: 420.0, ept: 6.2})

      # Flush the debounced refresh deterministically without sleeping
      send(view.pid, :flush_live_refresh)
      _ = :sys.get_state(view.pid)

      assert has_element?(view, "#summary-card-export-#{grid.id}", "2.50")
      assert has_element?(view, "#summary-card-import-#{grid.id}", "0.40")
      assert has_element?(view, "#summary-card-consumed-#{load.id}", "1.20")
      assert_push_event(view, "overview:update", %{power_chart: _, hourly_chart: _})

      # Navigate to a past date -> unsubscribes and ignores subsequent live readings
      view |> element("#date-prev-btn") |> render_click()
      assert has_element?(view, "#overview-historical-badge")

      {:ok, _r5} = Energy.create_reading(grid.ref, %{pt: -2000.0, ept_g: 15.0, ept_c: 20.4})
      _ = :sys.get_state(view.pid)
      refute has_element?(view, "#summary-card-export-#{grid.id}")
    end
  end
end
