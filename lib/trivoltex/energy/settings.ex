defmodule Trivoltex.Energy.Settings do
  @moduledoc """
  Persistent application-level currency, tariff, billing cycle, and electrical
  analysis threshold settings stored as a single-row configuration record.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, Uniq.UUID, autogenerate: true, version: 7}
  @foreign_key_type :binary_id

  @default_currency "BRL"
  @default_import_rate Decimal.new("1.1719")
  @default_billing_cycle_day 1
  @default_pf_threshold 0.92
  @default_nominal_voltage_v 127
  @default_inactive_phase_voltage_v 5.0

  @currency_options [
    {"BRL — R$ (Brazilian Real)", "BRL"},
    {"JPY — ¥ (Japanese Yen)", "JPY"},
    {"MYR — RM (Malaysian Ringgit)", "MYR"},
    {"EUR — € (Euro)", "EUR"},
    {"USD — $ (US Dollar)", "USD"},
    {"GBP — £ (British Pound)", "GBP"},
    {"CAD — Canadian Dollar", "CAD"},
    {"AUD — Australian Dollar", "AUD"},
    {"CHF — Swiss Franc", "CHF"},
    {"CNY — Chinese Yuan", "CNY"},
    {"MXN — Mexican Peso", "MXN"},
    {"ARS — Argentine Peso", "ARS"},
    {"INR — Indian Rupee", "INR"},
    {"KRW — South Korean Won", "KRW"},
    {"SGD — Singapore Dollar", "SGD"},
    {"NZD — New Zealand Dollar", "NZD"},
    {"ZAR — South African Rand", "ZAR"}
  ]

  @currency_presets Enum.map(@currency_options, &elem(&1, 1))

  @currency_specs %{
    "BRL" => %{symbol: "R$", decimals: 2, thousands: ".", decimal: ",", space: true},
    "JPY" => %{symbol: "¥", decimals: 0, thousands: ",", decimal: ".", space: false},
    "MYR" => %{symbol: "RM", decimals: 2, thousands: ",", decimal: ".", space: true},
    "EUR" => %{symbol: "€", decimals: 2, thousands: ".", decimal: ",", space: true},
    "USD" => %{symbol: "$", decimals: 2, thousands: ",", decimal: ".", space: false},
    "GBP" => %{symbol: "£", decimals: 2, thousands: ",", decimal: ".", space: false}
  }

  schema "app_settings" do
    field :singleton, :boolean, default: true
    field :currency, :string, default: @default_currency
    field :import_rate, :decimal, default: @default_import_rate
    field :export_rate, :decimal
    field :billing_cycle_day, :integer, default: @default_billing_cycle_day
    field :pf_threshold, :float, default: @default_pf_threshold
    field :nominal_voltage_v, :integer, default: @default_nominal_voltage_v
    field :inactive_phase_voltage_v, :float, default: @default_inactive_phase_voltage_v

    timestamps(type: :utc_datetime)
  end

  def currency_presets, do: @currency_presets

  def currency_options(current_code \\ nil) do
    if is_binary(current_code) and current_code != "" and current_code not in @currency_presets do
      @currency_options ++ [{current_code, current_code}]
    else
      @currency_options
    end
  end

  def defaults do
    %{
      currency: @default_currency,
      import_rate: @default_import_rate,
      export_rate: nil,
      billing_cycle_day: @default_billing_cycle_day,
      pf_threshold: @default_pf_threshold,
      nominal_voltage_v: @default_nominal_voltage_v,
      inactive_phase_voltage_v: @default_inactive_phase_voltage_v
    }
  end

  @doc false
  def changeset(settings, attrs) do
    settings
    |> cast(attrs, [
      :currency,
      :import_rate,
      :export_rate,
      :billing_cycle_day,
      :pf_threshold,
      :nominal_voltage_v,
      :inactive_phase_voltage_v
    ])
    |> normalize_currency()
    |> validate_required([
      :currency,
      :import_rate,
      :billing_cycle_day,
      :pf_threshold,
      :nominal_voltage_v,
      :inactive_phase_voltage_v
    ])
    |> validate_format(:currency, ~r/^[A-Z]{3}$/, message: "must be a 3-letter ISO 4217 code")
    |> validate_number(:import_rate, greater_than_or_equal_to: 0)
    |> validate_number(:export_rate, greater_than_or_equal_to: 0)
    |> validate_number(:billing_cycle_day,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 28
    )
    |> validate_number(:pf_threshold,
      greater_than: 0.0,
      less_than_or_equal_to: 1.0
    )
    |> validate_number(:nominal_voltage_v, greater_than: 0)
    |> validate_number(:inactive_phase_voltage_v, greater_than_or_equal_to: 0.0)
    |> unique_constraint(:singleton)
  end

  defp normalize_currency(changeset) do
    case get_change(changeset, :currency) do
      val when is_binary(val) ->
        put_change(changeset, :currency, val |> String.trim() |> String.upcase())

      _ ->
        changeset
    end
  end

  @doc """
  Returns the effective per-kWh rate for exported energy, falling back to
  `import_rate` when `export_rate` is `nil`.
  """
  def effective_export_rate(%__MODULE__{export_rate: nil, import_rate: rate}), do: rate
  def effective_export_rate(%__MODULE__{export_rate: %Decimal{} = rate}), do: rate

  @doc """
  Returns the display symbol for an ISO 4217 currency code (e.g., `"BRL"` -> `"R$"`).
  """
  def currency_symbol(%__MODULE__{currency: code}), do: currency_symbol(code)

  def currency_symbol(code) when is_binary(code) do
    normalized = code |> String.trim() |> String.upcase()

    case Map.get(@currency_specs, normalized) do
      %{symbol: symbol} -> symbol
      nil -> normalized
    end
  end

  def currency_symbol(_), do: @default_currency

  @doc """
  Returns the nominal RMS voltage compliance band (`116–133 V` for `127 V`,
  `202–231 V` for `220 V`, and `-8% / +5%` for other custom nominal voltages).
  """
  def voltage_compliance_band(%__MODULE__{nominal_voltage_v: 127}) do
    %{nominal: 127, low: 116, high: 133}
  end

  def voltage_compliance_band(%__MODULE__{nominal_voltage_v: 220}) do
    %{nominal: 220, low: 202, high: 231}
  end

  def voltage_compliance_band(%__MODULE__{nominal_voltage_v: nominal})
      when is_integer(nominal) and nominal > 0 do
    %{
      nominal: nominal,
      low: round(nominal * 0.92),
      high: round(nominal * 1.05)
    }
  end

  def voltage_compliance_band(_) do
    %{nominal: 127, low: 116, high: 133}
  end

  @doc """
  Computes an estimated monetary amount for `kwh` at `rate` (Decimal or number).
  Returns `nil` when `kwh` or `rate` is `nil`.
  """
  def estimate_cost(nil, _rate), do: nil
  def estimate_cost(_kwh, nil), do: nil

  def estimate_cost(kwh, %Decimal{} = rate) when is_number(kwh) do
    kwh * Decimal.to_float(rate)
  end

  def estimate_cost(kwh, rate) when is_number(kwh) and is_number(rate) do
    kwh * rate * 1.0
  end

  @doc """
  Formats a numeric monetary amount using the configured ISO 4217 currency code.

  ## Examples

      iex> Settings.format_currency(1234.5, "BRL")
      "R$ 1.234,50"

      iex> Settings.format_currency(1234.5, "USD")
      "$1,234.56"

      iex> Settings.format_currency(1234.6, "JPY")
      "¥1,235"

      iex> Settings.format_currency(1234.5, "CAD")
      "CAD 1,234.50"
  """
  def format_currency(nil, _currency), do: "—"

  def format_currency(amount, %__MODULE__{currency: code}) do
    format_currency(amount, code)
  end

  def format_currency(%Decimal{} = amount, currency) do
    amount |> Decimal.to_float() |> format_currency(currency)
  end

  def format_currency(amount, currency) when is_number(amount) do
    code =
      if is_binary(currency) and String.trim(currency) != "" do
        currency |> String.trim() |> String.upcase()
      else
        @default_currency
      end

    spec =
      Map.get(@currency_specs, code, %{
        symbol: code,
        decimals: 2,
        thousands: ",",
        decimal: ".",
        space: true
      })

    sign = if amount < 0, do: "-", else: ""
    formatted_number = format_number_parts(abs(amount) * 1.0, spec)
    sep = if spec.space, do: " ", else: ""

    "#{sign}#{spec.symbol}#{sep}#{formatted_number}"
  end

  defp format_number_parts(abs_val, %{decimals: 0, thousands: thousands}) do
    abs_val
    |> round()
    |> Integer.to_string()
    |> group_thousands(thousands)
  end

  defp format_number_parts(abs_val, %{
         decimals: decimals,
         thousands: thousands,
         decimal: decimal
       }) do
    formatted = :erlang.float_to_binary(abs_val, decimals: decimals)
    [int_part, frac_part] = String.split(formatted, ".")
    "#{group_thousands(int_part, thousands)}#{decimal}#{frac_part}"
  end

  defp group_thousands(int_str, sep) do
    int_str
    |> String.reverse()
    |> String.graphemes()
    |> Enum.chunk_every(3)
    |> Enum.map_join(sep, &Enum.join/1)
    |> String.reverse()
  end

  @doc """
  Serializes chart-relevant settings for LiveView `push_event` / data attributes.
  """
  def to_chart_payload(%__MODULE__{} = settings) do
    band = voltage_compliance_band(settings)

    %{
      nominal_voltage_v: band.nominal,
      voltage_low: band.low,
      voltage_high: band.high,
      pf_threshold: settings.pf_threshold,
      inactive_phase_voltage_v: settings.inactive_phase_voltage_v
    }
  end
end
