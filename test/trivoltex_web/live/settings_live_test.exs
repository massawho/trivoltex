defmodule TrivoltexWeb.SettingsLiveTest do
  use TrivoltexWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Trivoltex.EnergyFixtures

  alias Trivoltex.Energy

  describe "SettingsLive" do
    test "renders defaults, validates errors, saves all 7 fields, and restores defaults", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/settings")

      assert has_element?(view, "#nav-settings-link")
      assert has_element?(view, "#settings-form")
      assert has_element?(view, "#settings-estimate-note")

      # Currency select lists BRL, JPY, MYR, EUR, USD first in exact order with BRL default
      option_values =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#settings_currency option")
        |> LazyHTML.attribute("value")

      assert Enum.take(option_values, 5) == ["BRL", "JPY", "MYR", "EUR", "USD"]

      # Validation rejects out-of-range billing_cycle_day and negative cutoff
      view
      |> form("#settings-form",
        settings: %{
          billing_cycle_day: "31",
          inactive_phase_voltage_v: "-1"
        }
      )
      |> render_change()

      assert render(view) =~ "deve ser menor ou igual a 28"

      # Save valid settings (including MYR selection & inactive_phase_voltage_v = 0.0)
      view
      |> form("#settings-form",
        settings: %{
          currency: "MYR",
          import_rate: "0.25",
          export_rate: "0.18",
          billing_cycle_day: "10",
          pf_threshold: "0.95",
          nominal_voltage_v: "220",
          inactive_phase_voltage_v: "0.0"
        }
      )
      |> render_submit()

      saved = Energy.get_settings()
      assert saved.currency == "MYR"
      assert Decimal.equal?(saved.import_rate, Decimal.new("0.25"))
      assert Decimal.equal?(saved.export_rate, Decimal.new("0.18"))
      assert saved.billing_cycle_day == 10
      assert saved.pf_threshold == 0.95
      assert saved.nominal_voltage_v == 220
      assert saved.inactive_phase_voltage_v == 0.0

      # Reset defaults
      view |> element("#reset-settings-btn") |> render_click()
      restored = Energy.get_settings()
      assert restored.currency == "BRL"
      assert Decimal.equal?(restored.import_rate, Decimal.new("1.1719"))
      assert is_nil(restored.export_rate)
      assert restored.billing_cycle_day == 1
      assert restored.pf_threshold == 0.92
      assert restored.nominal_voltage_v == 127
      assert restored.inactive_phase_voltage_v == 5.0
    end

    test "broadcasts settings:updated to open DashboardLive and OverviewLive sessions (currency, PF, and inactive cutoff)",
         %{conn: conn} do
      device = device_fixture(%{name: "Live Solar", ref: "LS-01"})

      {:ok, _r} =
        Energy.create_reading(device.ref, %{
          pt: -1500.0,
          uarms: 127.0,
          ubrms: 0.08,
          pfa: -0.94,
          pft: -0.94,
          freq: 60.0,
          ept_g: 250.0,
          ept_c: 100.0
        })

      {:ok, dash_view, _html} = live(conn, ~p"/telemetry?device_id=#{device.id}")
      {:ok, overview_view, _html} = live(conn, ~p"/")

      # Defaults: BRL, pf_threshold 0.92 (|-0.94| healthy), inactive cutoff 5.0 V (Phase B hidden)
      refute has_element?(dash_view, "#pft-warning-badge")
      assert has_element?(dash_view, "#pft-export-badge")
      assert has_element?(dash_view, "#energy-rollup-today", "R$")
      refute has_element?(dash_view, "#phase-row-b")
      assert has_element?(dash_view, "#inactive-phases-bar", "5.0 V")
      assert has_element?(overview_view, "#summary-card-export-cost-#{device.id}", "R$")

      # Update to USD, pf_threshold 0.96, nominal 220 V, inactive cutoff 0.0 V
      {:ok, _updated} =
        Energy.update_settings(%{
          currency: "USD",
          pf_threshold: 0.96,
          nominal_voltage_v: 220,
          inactive_phase_voltage_v: 0.0
        })

      assert_push_event(dash_view, "telemetry:settings", %{
        pf_threshold: 0.96,
        nominal_voltage_v: 220,
        voltage_low: 202,
        voltage_high: 231,
        inactive_phase_voltage_v: cutoff
      })

      assert cutoff == 0.0

      assert has_element?(dash_view, "#pft-warning-badge")
      assert has_element?(dash_view, "#energy-rollup-today", "$")
      # Phase B (0.08 V) is now visible because inactive_phase_voltage_v == 0.0
      assert has_element?(dash_view, "#phase-row-b")
      assert has_element?(overview_view, "#summary-card-export-cost-#{device.id}", "$")
    end
  end
end
