defmodule Trivoltex.Energy.SettingsTest do
  use Trivoltex.DataCase, async: false

  alias Trivoltex.Energy
  alias Trivoltex.Energy.Settings

  describe "get_settings/0 and update_settings/1" do
    test "auto-creates a singleton row with MG / Brazil Nov 2026 defaults on first read" do
      settings = Energy.get_settings()

      assert settings.currency == "BRL"
      assert Decimal.equal?(settings.import_rate, Decimal.new("1.1719"))
      assert is_nil(settings.export_rate)
      assert settings.billing_cycle_day == 1
      assert settings.pf_threshold == 0.92
      assert settings.nominal_voltage_v == 127
      assert settings.inactive_phase_voltage_v == 5.0

      # Subsequent reads return the same row
      assert Energy.get_settings().id == settings.id
    end

    test "normalizes currency, updates all 7 fields, and broadcasts settings:updated via PubSub" do
      Energy.subscribe_settings()
      _initial = Energy.get_settings()

      {:ok, updated} =
        Energy.update_settings(%{
          currency: "  usd ",
          import_rate: "0.1850",
          export_rate: "0.1200",
          billing_cycle_day: 15,
          pf_threshold: 0.95,
          nominal_voltage_v: 220,
          inactive_phase_voltage_v: 0.0
        })

      assert updated.currency == "USD"
      assert Decimal.equal?(updated.import_rate, Decimal.new("0.1850"))
      assert Decimal.equal?(updated.export_rate, Decimal.new("0.1200"))
      assert updated.billing_cycle_day == 15
      assert updated.pf_threshold == 0.95
      assert updated.nominal_voltage_v == 220
      assert updated.inactive_phase_voltage_v == 0.0

      assert_receive {:settings_updated,
                      %Settings{
                        id: id,
                        currency: "USD",
                        nominal_voltage_v: 220,
                        inactive_phase_voltage_v: cutoff
                      }}

      assert id == updated.id
      assert cutoff == 0.0
    end

    test "rejects invalid currency, negative rates, out-of-range cycle day, PF, voltage, and cutoff" do
      {:error, changeset} =
        Energy.update_settings(%{
          currency: "US1",
          import_rate: "-0.50",
          export_rate: "-1.00",
          billing_cycle_day: 29,
          pf_threshold: 0.0,
          nominal_voltage_v: 0,
          inactive_phase_voltage_v: -0.5
        })

      errors = errors_on(changeset)
      assert errors[:currency]
      assert errors[:import_rate]
      assert errors[:export_rate]
      assert errors[:billing_cycle_day]
      assert errors[:pf_threshold]
      assert errors[:nominal_voltage_v]
      assert errors[:inactive_phase_voltage_v]

      # Also verify lower bound of billing_cycle_day (0) and upper bound of pf_threshold (> 1.0)
      {:error, cs2} =
        Energy.update_settings(%{
          currency: "AB",
          billing_cycle_day: 0,
          pf_threshold: 1.05
        })

      errors2 = errors_on(cs2)
      assert errors2[:currency]
      assert errors2[:billing_cycle_day]
      assert errors2[:pf_threshold]
    end
  end

  describe "pure helpers & currency formatting" do
    test "effective_export_rate/1 falls back to import_rate when export_rate is nil" do
      s1 = %Settings{import_rate: Decimal.new("1.1719"), export_rate: nil}
      assert Decimal.equal?(Settings.effective_export_rate(s1), Decimal.new("1.1719"))

      s2 = %Settings{
        import_rate: Decimal.new("1.1719"),
        export_rate: Decimal.new("0.8500")
      }

      assert Decimal.equal?(Settings.effective_export_rate(s2), Decimal.new("0.8500"))
    end

    test "voltage_compliance_band/1 maps 127 V, 220 V, and custom nominal voltages" do
      assert Settings.voltage_compliance_band(%Settings{nominal_voltage_v: 127}) == %{
               nominal: 127,
               low: 116,
               high: 133
             }

      assert Settings.voltage_compliance_band(%Settings{nominal_voltage_v: 220}) == %{
               nominal: 220,
               low: 202,
               high: 231
             }

      assert Settings.voltage_compliance_band(%Settings{nominal_voltage_v: 240}) == %{
               nominal: 240,
               low: 221,
               high: 252
             }
    end

    test "format_currency/2 formats BRL, USD, EUR, GBP, JPY, MYR, and custom ISO fallbacks" do
      assert Settings.format_currency(nil, "BRL") == "—"
      assert Settings.format_currency(0.0, "BRL") == "R$ 0,00"
      assert Settings.format_currency(1234.5, "BRL") == "R$ 1.234,50"
      assert Settings.format_currency(-42.1, "BRL") == "-R$ 42,10"

      assert Settings.format_currency(1234.56, "USD") == "$1,234.56"
      assert Settings.format_currency(1234.56, "EUR") == "€ 1.234,56"
      assert Settings.format_currency(1234.56, "GBP") == "£1,234.56"
      assert Settings.format_currency(1234.6, "JPY") == "¥1,235"
      assert Settings.format_currency(1234.56, "MYR") == "RM 1,234.56"

      # Custom 3-letter ISO code fallback
      assert Settings.format_currency(1234.5, "CAD") == "CAD 1,234.50"
      assert Settings.format_currency(1234.5, " aud ") == "AUD 1,234.50"
    end
  end
end
