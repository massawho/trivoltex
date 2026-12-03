defmodule TrivoltexWeb.EnergyChartComponents do
  @moduledoc """
  Reusable time-series chart components shared between `OverviewLive` (fleet summary)
  and `DashboardLive` (per-device telemetry) with normalized data payloads.
  """

  use Phoenix.Component
  use Gettext, backend: TrivoltexWeb.Gettext

  import TrivoltexWeb.ChartInspectorComponents, only: [chart_inspect_button: 1]

  attr :id, :string, required: true
  attr :payload, :map, required: true
  attr :bucket_label, :string, default: nil
  attr :range_label, :string, default: nil
  attr :sync_group, :string, default: "consumption"
  attr :height_class, :string, default: "h-[248px]"
  attr :inspected_chart, :string, default: nil
  attr :class, :string, default: nil

  @doc """
  Gráfico 1: Multi-series line chart showing Total & Per-Phase Consumption / Grid Import (W / kW).
  """
  def consumption_phase_chart(assigns) do
    source_mode = Map.get(assigns.payload, :source_mode, "load_consumption")
    assigns = assign(assigns, :source_mode, source_mode)

    ~H"""
    <section
      id={"#{@id}-panel"}
      aria-label={consumption_title(@source_mode)}
      class={[
        "rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4 sm:p-5",
        @class
      ]}
    >
      <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
        <div class="flex flex-wrap items-center gap-2">
          <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
            {consumption_title(@source_mode)}
          </h2>
          <span
            :if={@bucket_label}
            class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-secondary)]"
          >
            {@bucket_label}
          </span>
          <span
            :if={not Map.get(@payload, :show_phases, true) and Map.get(@payload, :meter_count, 0) > 1}
            class="rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-muted)]"
          >
            {gettext("Aggregated across %{count} consumption meters",
              count: Map.get(@payload, :meter_count, 0)
            )}
          </span>
        </div>
        <div class="flex items-center gap-2 text-xs text-[var(--tv-ink-muted)]">
          <span :if={@range_label} class="tv-mono hidden sm:inline">{@range_label}</span>
          <span :if={@range_label} aria-hidden="true" class="hidden sm:inline">·</span>
          <span class="tv-mono">W / kW</span>
          <.chart_inspect_button chart_id={@id} active={@inspected_chart == @id} />
        </div>
      </div>

      <p
        :if={@source_mode == "grid_import"}
        class="mb-2.5 text-[11px] text-[var(--tv-ink-muted)]"
      >
        {gettext("Utility grid import only (pt > 0); drops to 0 W during solar injection.")}
      </p>

      <div
        id={@id}
        phx-hook="ConsumptionLineChart"
        phx-update="ignore"
        data-sync-group={@sync_group}
        data-height-class={@height_class}
        data-initial-payload={Jason.encode!(@payload)}
        data-i18n={Jason.encode!(consumption_i18n())}
      />
    </section>
    """
  end

  attr :id, :string, required: true
  attr :payload, :map, required: true
  attr :range_label, :string, default: nil
  attr :sync_group, :string, default: "overview"
  attr :height_class, :string, default: "h-[248px]"
  attr :inspected_chart, :string, default: nil
  attr :class, :string, default: nil

  @doc """
  Gráfico 2: Data-driven non-bar Energy (`kWh`) chart supporting:
  - `"comparison"` (Grid Injection vs. Grid Import / Generation vs. Load Consumption)
  - `"phase_gen"` (Injected Energy per Phase `epa_g..ept_g`, when present)
  - `"phase_con"` (Consumed Energy per Phase `epa_c..ept_c` or `epa..ept`, when present)
  """
  def generation_vs_consumption_chart(assigns) do
    source_mode = Map.get(assigns.payload, :source_mode, "grid_exchange")
    default_view = Map.get(assigns.payload, :default_view, "comparison")
    granularity = Map.get(assigns.payload, :granularity)

    assigns =
      assigns
      |> assign(:source_mode, source_mode)
      |> assign(:default_view, default_view)
      |> assign(:granularity, granularity)

    ~H"""
    <section
      id={"#{@id}-panel"}
      aria-label={energy_chart_title(@source_mode, @default_view)}
      class={[
        "rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4 sm:p-5",
        @class
      ]}
    >
      <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
        <div class="flex flex-wrap items-center gap-2">
          <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
            {energy_chart_title(@source_mode, @default_view)}
          </h2>
          <span
            :if={Map.get(@payload, :bucket_label)}
            title={
              if(@granularity == "5m",
                do: gettext("Meter odometer deltas (0.01 kWh step resolution)"),
                else: nil
              )
            }
            class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-secondary)]"
          >
            {Map.get(@payload, :bucket_label)}
          </span>
        </div>
        <div class="flex items-center gap-2 text-xs text-[var(--tv-ink-muted)]">
          <span :if={@range_label} class="tv-mono hidden sm:inline">{@range_label}</span>
          <span :if={@range_label} aria-hidden="true" class="hidden sm:inline">·</span>
          <span class="tv-mono">kWh</span>
          <.chart_inspect_button chart_id={@id} active={@inspected_chart == @id} />
        </div>
      </div>

      <p
        :if={@source_mode == "grid_exchange" and @default_view == "comparison"}
        class="mb-2.5 text-[11px] text-[var(--tv-ink-muted)]"
      >
        {gettext("Bidirectional meter: grid import (ept_c) pauses while exporting solar surplus.")}
      </p>

      <div
        id={@id}
        phx-hook="GenerationConsumptionChart"
        phx-update="ignore"
        data-sync-group={@sync_group}
        data-height-class={@height_class}
        data-initial-payload={Jason.encode!(@payload)}
        data-i18n={Jason.encode!(gen_vs_con_i18n())}
      />
    </section>
    """
  end

  attr :id, :string, required: true
  attr :payload, :map, required: true
  attr :bucket_label, :string, default: nil
  attr :range_label, :string, default: nil
  attr :device_count, :integer, default: 1
  attr :sync_group, :string, default: "overview"
  attr :height_class, :string, default: "h-[248px]"
  attr :inspected_chart, :string, default: nil
  attr :class, :string, default: nil

  @doc """
  Gráfico 3: Dual-series line chart showing Active Power (W/kW) and Reactive Power (VAr/kVAr).
  """
  def generation_power_chart(assigns) do
    source_mode = Map.get(assigns.payload, :source_mode, "grid_injection")
    assigns = assign(assigns, :source_mode, source_mode)

    ~H"""
    <section
      id={"#{@id}-panel"}
      aria-label={generation_power_title(@source_mode)}
      class={[
        "rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4 sm:p-5",
        @class
      ]}
    >
      <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
        <div class="flex flex-wrap items-center gap-2">
          <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
            {generation_power_title(@source_mode)}
          </h2>
          <span
            :if={@bucket_label}
            class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-secondary)]"
          >
            {@bucket_label}
          </span>
          <span
            :if={@device_count > 1}
            class="rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-muted)]"
          >
            {ngettext(
              "Aggregated across %{count} generation meter",
              "Aggregated across %{count} generation meters",
              @device_count,
              count: @device_count
            )}
          </span>
        </div>
        <div class="flex items-center gap-2 text-xs text-[var(--tv-ink-muted)]">
          <span :if={@range_label} class="tv-mono hidden sm:inline">{@range_label}</span>
          <span :if={@range_label} aria-hidden="true" class="hidden sm:inline">·</span>
          <span class="tv-mono">W / kW · VAr / kVAr</span>
          <.chart_inspect_button chart_id={@id} active={@inspected_chart == @id} />
        </div>
      </div>

      <div
        id={@id}
        phx-hook="GenerationPowerChart"
        phx-update="ignore"
        data-sync-group={@sync_group}
        data-height-class={@height_class}
        data-initial-payload={Jason.encode!(@payload)}
        data-i18n={Jason.encode!(generation_power_i18n())}
      />
    </section>
    """
  end

  defp consumption_title("grid_import"), do: gettext("Grid Import (Total & Per Phase)")
  defp consumption_title(_), do: gettext("Cumulative Consumed Energy (Total & Per Phase)")

  defp energy_chart_title(_mode, "phase_con"), do: gettext("Consumed Energy by Phase")
  defp energy_chart_title(_mode, "phase_gen"), do: gettext("Grid Injection/Supply by Phase")
  defp energy_chart_title("grid_exchange", _), do: gettext("Grid Injection vs. Grid Import")

  defp energy_chart_title("generation_vs_load", _),
    do: gettext("Total Generation vs. Load Consumption")

  defp energy_chart_title("gross_generation", _), do: gettext("PV Generation Energy")
  defp energy_chart_title("load_consumption", _), do: gettext("Energy Balance")
  defp energy_chart_title(_, _), do: gettext("Grid Injection vs. Grid Import")

  defp generation_power_title("gross_generation"),
    do: gettext("Generation — Active & Reactive Power")

  defp generation_power_title(_),
    do: gettext("Grid Injection — Active & Reactive Power")

  defp consumption_i18n do
    %{
      totalConsumption: gettext("Total Consumption"),
      gridImportTotal: gettext("Grid Import"),
      phaseA: gettext("Phase A"),
      phaseB: gettext("Phase B"),
      phaseC: gettext("Phase C"),
      allPill: gettext("All"),
      showAllSeries: gettext("Show all series"),
      clickToIsolate: gettext("Click to isolate"),
      clickToToggle: gettext("Click to toggle"),
      allHidden: gettext("All series hidden — click a legend item or All to display"),
      emptyState: gettext("No consumption samples recorded in this range"),
      ariaLabel: gettext("Total consumption and per-phase active power line chart"),
      sampleOne: gettext("1 sample"),
      samplesMany: gettext("%{count} samples", count: "%{count}"),
      now: gettext("NOW")
    }
  end

  defp gen_vs_con_i18n do
    %{
      totalGeneration: gettext("Total Generation"),
      totalConsumption: gettext("Total Consumption"),
      gridInjection: gettext("Grid Injection"),
      gridInjectionSupply: gettext("Grid Injection / Supply"),
      gridSupply: gettext("Grid Import"),
      loadConsumption: gettext("Load Consumption"),
      grossGeneration: gettext("PV Generation"),
      submeter: gettext("Submeters"),
      total: gettext("Total"),
      phaseA: gettext("Phase A"),
      phaseB: gettext("Phase B"),
      phaseC: gettext("Phase C"),
      tabComparison: gettext("Grid Injection/Supply vs. Load Consumption"),
      tabComparisonGenLoad: gettext("Gen vs. Load"),
      tabPhaseGen: gettext("Injection/Supply by Phase"),
      tabPhaseCon: gettext("Consumed by Phase"),
      balance: gettext("Balance"),
      surplus: gettext("Surplus"),
      deficit: gettext("Deficit"),
      allPill: gettext("All"),
      showAllSeries: gettext("Show all series"),
      clickToIsolate: gettext("Click to isolate"),
      clickToToggle: gettext("Click to toggle"),
      allHidden: gettext("All series hidden — click a legend item or All to display"),
      emptyState: gettext("No generation or consumption data recorded in this range"),
      noPhaseGenData:
        gettext("No per-phase grid injection/supply registers recorded in this range"),
      ariaLabel: gettext("Energy time series chart")
    }
  end

  defp generation_power_i18n do
    %{
      activePower: gettext("Active Power"),
      activeInjection: gettext("Active Injection"),
      reactivePower: gettext("Reactive Power"),
      allPill: gettext("All"),
      showAllSeries: gettext("Show all series"),
      clickToIsolate: gettext("Click to isolate"),
      clickToToggle: gettext("Click to toggle"),
      allHidden: gettext("All series hidden — click a legend item or All to display"),
      emptyState: gettext("No generation power samples recorded in this range"),
      ariaLabel: gettext("Generation active and reactive power time series chart"),
      sampleOne: gettext("1 sample"),
      samplesMany: gettext("%{count} samples", count: "%{count}"),
      now: gettext("NOW")
    }
  end
end
