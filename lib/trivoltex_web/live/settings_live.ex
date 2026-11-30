defmodule TrivoltexWeb.SettingsLive do
  use TrivoltexWeb, :live_view

  alias Trivoltex.Energy
  alias Trivoltex.Energy.Settings

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Energy.subscribe_settings()
    end

    settings = Energy.get_settings()

    socket =
      socket
      |> assign(:page_title, gettext("Settings"))
      |> assign(:settings, settings)
      |> assign(:currency_options, currency_options(settings.currency))
      |> assign(:form, to_form(Energy.change_settings(settings)))

    {:ok, socket}
  end

  @impl true
  def handle_event("validate", %{"settings" => settings_params}, socket) do
    changeset =
      socket.assigns.settings
      |> Energy.change_settings(settings_params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"settings" => settings_params}, socket) do
    case Energy.update_settings(socket.assigns.settings, settings_params) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:settings, updated)
         |> assign(:form, to_form(Energy.change_settings(updated)))
         |> put_flash(:info, gettext("Settings saved and applied across open dashboards."))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("reset_defaults", _params, socket) do
    case Energy.update_settings(socket.assigns.settings, Settings.defaults()) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:settings, updated)
         |> assign(:form, to_form(Energy.change_settings(updated)))
         |> put_flash(:info, gettext("Settings restored to defaults."))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  @impl true
  def handle_info({:settings_updated, %Settings{} = updated}, socket) do
    {:noreply,
     socket
     |> assign(:settings, updated)
     |> assign(:form, to_form(Energy.change_settings(updated)))}
  end

  defp active_currency_symbol(form, settings) do
    raw = form[:currency].value || settings.currency
    Settings.currency_symbol(raw)
  end

  defp currency_options(current_code) do
    base = [
      {"BRL — R$ (#{gettext("Brazilian Real")})", "BRL"},
      {"JPY — ¥ (#{gettext("Japanese Yen")})", "JPY"},
      {"MYR — RM (#{gettext("Malaysian Ringgit")})", "MYR"},
      {"EUR — € (#{gettext("Euro")})", "EUR"},
      {"USD — $ (#{gettext("US Dollar")})", "USD"},
      {"GBP — £ (#{gettext("British Pound")})", "GBP"},
      {"CAD — #{gettext("Canadian Dollar")}", "CAD"},
      {"AUD — #{gettext("Australian Dollar")}", "AUD"},
      {"CHF — #{gettext("Swiss Franc")}", "CHF"},
      {"CNY — #{gettext("Chinese Yuan")}", "CNY"},
      {"MXN — #{gettext("Mexican Peso")}", "MXN"},
      {"ARS — #{gettext("Argentine Peso")}", "ARS"},
      {"INR — #{gettext("Indian Rupee")}", "INR"},
      {"KRW — #{gettext("South Korean Won")}", "KRW"},
      {"SGD — #{gettext("Singapore Dollar")}", "SGD"},
      {"NZD — #{gettext("New Zealand Dollar")}", "NZD"},
      {"ZAR — #{gettext("South African Rand")}", "ZAR"}
    ]

    if is_binary(current_code) and current_code != "" and
         current_code not in Settings.currency_presets() do
      base ++ [{current_code, current_code}]
    else
      base
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, :currency_symbol, active_currency_symbol(assigns.form, assigns.settings))

    ~H"""
    <Layouts.app flash={@flash} active_nav={:settings}>
      <div class="mx-auto max-w-3xl space-y-6">
        <header class="flex flex-wrap items-end justify-between gap-4 border-b border-[var(--tv-border)] pb-4">
          <div>
            <h1 class="text-xl font-semibold tracking-[-0.02em] text-[var(--tv-ink)]">
              {gettext("Settings")}
            </h1>
            <p class="mt-1 text-sm text-[var(--tv-ink-secondary)]">
              {gettext(
                "Configure currency, energy tariffs, billing cycle boundaries, and electrical analysis thresholds."
              )}
            </p>
          </div>
          <button
            type="button"
            id="reset-settings-btn"
            phx-click="reset_defaults"
            class="inline-flex cursor-pointer items-center gap-1.5 rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface)] px-3 py-1.5 text-xs font-medium text-[var(--tv-ink-secondary)] transition-colors duration-150 hover:border-[var(--tv-border-strong)] hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
          >
            <.icon name="hero-arrow-path-micro" class="size-3.5" />
            <span>{gettext("Reset defaults")}</span>
          </button>
        </header>

        <.form
          for={@form}
          id="settings-form"
          phx-change="validate"
          phx-submit="save"
          class="space-y-6"
        >
          <%!-- Section 1: Tariff & Billing --%>
          <section
            id="settings-tariff-section"
            class="overflow-hidden rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)]"
          >
            <div class="border-b border-[var(--tv-border)] px-5 py-3.5">
              <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                {gettext("Tariff & Billing")}
              </h2>
              <p class="mt-0.5 text-xs text-[var(--tv-ink-muted)]">
                {gettext(
                  "Used to calculate estimated energy costs and billing cycle rollups across dashboards."
                )}
              </p>
            </div>

            <div class="space-y-5 p-5">
              <div class="grid grid-cols-1 gap-5 sm:grid-cols-2">
                <div>
                  <.input
                    field={@form[:currency]}
                    type="select"
                    options={@currency_options}
                    label={gettext("Currency (ISO 4217)")}
                    class="tv-mono block w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-3 py-2 text-sm text-[var(--tv-ink)] focus:border-[var(--tv-accent)] focus:outline-none"
                  />
                  <p class="-mt-2.5 text-xs text-[var(--tv-ink-muted)]">
                    {gettext("Display currency and number format for estimated energy costs.")}
                  </p>
                </div>

                <div>
                  <.input
                    field={@form[:billing_cycle_day]}
                    type="number"
                    min="1"
                    max="28"
                    step="1"
                    label={gettext("Billing Cycle Day")}
                    class="tv-mono block w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-3 py-2 text-sm text-[var(--tv-ink)] focus:border-[var(--tv-accent)] focus:outline-none"
                  />
                  <p class="-mt-2.5 text-xs text-[var(--tv-ink-muted)]">
                    {gettext("Day of month (1–28) for cycle rollups; day 1 uses calendar months.")}
                  </p>
                </div>
              </div>

              <div class="grid grid-cols-1 gap-5 sm:grid-cols-2">
                <div>
                  <.input
                    field={@form[:import_rate]}
                    type="number"
                    step="0.0001"
                    min="0"
                    label={gettext("Import Rate (%{symbol}/kWh)", symbol: @currency_symbol)}
                    class="tv-mono block w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-3 py-2 text-sm text-[var(--tv-ink)] focus:border-[var(--tv-accent)] focus:outline-none"
                  />
                  <p class="-mt-2.5 text-xs text-[var(--tv-ink-muted)]">
                    {gettext("Effective per-kWh tariff for imported or consumed energy.")}
                  </p>
                </div>

                <div>
                  <.input
                    field={@form[:export_rate]}
                    type="number"
                    step="0.0001"
                    min="0"
                    placeholder={Decimal.to_string(@settings.import_rate)}
                    label={gettext("Export Rate (%{symbol}/kWh)", symbol: @currency_symbol)}
                    class="tv-mono block w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-3 py-2 text-sm text-[var(--tv-ink)] placeholder:text-[var(--tv-ink-muted)] focus:border-[var(--tv-accent)] focus:outline-none"
                  />
                  <p class="-mt-2.5 text-xs text-[var(--tv-ink-muted)]">
                    {gettext("Leave blank to mirror Import Rate 1:1 for exported energy.")}
                  </p>
                </div>
              </div>

              <div
                id="settings-estimate-note"
                class="flex items-start gap-2.5 rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)]/70 px-3.5 py-2.5 text-xs text-[var(--tv-ink-secondary)]"
              >
                <.icon
                  name="hero-information-circle-micro"
                  class="mt-0.5 size-4 shrink-0 text-[var(--tv-ink-muted)]"
                />
                <p>
                  {gettext(
                    "Monetary figures are energy-only estimates (excluding fixed availability charges and public lighting)."
                  )}
                </p>
              </div>
            </div>
          </section>

          <%!-- Section 2: Electrical Thresholds --%>
          <section
            id="settings-electrical-section"
            class="overflow-hidden rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)]"
          >
            <div class="border-b border-[var(--tv-border)] px-5 py-3.5">
              <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                {gettext("Electrical Thresholds")}
              </h2>
              <p class="mt-0.5 text-xs text-[var(--tv-ink-muted)]">
                {gettext(
                  "Controls power factor alerts, voltage tolerance bands, and inactive phase detection."
                )}
              </p>
            </div>

            <div class="grid grid-cols-1 gap-5 p-5 sm:grid-cols-3">
              <div>
                <.input
                  field={@form[:pf_threshold]}
                  type="number"
                  min="0.01"
                  max="1.00"
                  step="0.01"
                  label={gettext("PF Alert Threshold")}
                  class="tv-mono block w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-3 py-2 text-sm text-[var(--tv-ink)] focus:border-[var(--tv-accent)] focus:outline-none"
                />
                <p class="-mt-2.5 text-xs text-[var(--tv-ink-muted)]">
                  {gettext("Flags |PF| below this cutoff (0.01–1.00); ignores export sign.")}
                </p>
              </div>

              <div>
                <.input
                  field={@form[:nominal_voltage_v]}
                  type="select"
                  label={gettext("Nominal Voltage")}
                  options={[
                    {"127 V (116 V – 133 V)", 127},
                    {"220 V (202 V – 231 V)", 220}
                  ]}
                  class="tv-mono block w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-3 py-2 text-sm text-[var(--tv-ink)] focus:border-[var(--tv-accent)] focus:outline-none"
                />
                <p class="-mt-2.5 text-xs text-[var(--tv-ink-muted)]">
                  {gettext("Sets voltage compliance tolerance bands on trend charts.")}
                </p>
              </div>

              <div>
                <.input
                  field={@form[:inactive_phase_voltage_v]}
                  type="number"
                  min="0"
                  step="0.1"
                  label={gettext("Inactive Phase Cutoff (V)")}
                  class="tv-mono block w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-3 py-2 text-sm text-[var(--tv-ink)] focus:border-[var(--tv-accent)] focus:outline-none"
                />
                <p class="-mt-2.5 text-xs text-[var(--tv-ink-muted)]">
                  {gettext("Hides phases below this RMS voltage; set to 0 to show all phases.")}
                </p>
              </div>
            </div>
          </section>

          <footer class="flex items-center justify-end gap-3 pt-1">
            <.button navigate={~p"/telemetry"}>
              {gettext("Back to Telemetry")}
            </.button>
            <.button id="save-settings-btn" variant="primary" phx-disable-with={gettext("Saving...")}>
              <.icon name="hero-check-micro" class="size-4" />
              <span>{gettext("Save Settings")}</span>
            </.button>
          </footer>
        </.form>
      </div>
    </Layouts.app>
    """
  end
end
