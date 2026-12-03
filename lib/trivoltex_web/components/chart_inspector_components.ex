defmodule TrivoltexWeb.ChartInspectorComponents do
  @moduledoc """
  Reusable Swiss Technical Metrology chart datapoint inspector drawer and
  header trigger button shared across `OverviewLive` and `DashboardLive`.

  Inspects any rendered chart across two tabs:
  1. **Variables & Formula** — the exact electrical registers feeding the chart,
     each with a 1-sentence engineering explanation, unit, series swatch, and
     latest/summary value, plus active source meters and aggregation metadata.
  2. **Plotted Datapoints** — tabular ledger of the actual time-series points
     currently rendered on the canvas (newest first, bounded to 200 rows with a
     one-click raw CSV download link in the footer).
  """

  use TrivoltexWeb, :html

  alias Trivoltex.Energy.Telemetry

  @max_preview_rows 200

  attr :chart_id, :string, required: true
  attr :active, :boolean, default: false
  attr :on_inspect, :string, default: "open_chart_inspector"

  @doc """
  Uniform compact icon button placed in every chart panel header to open the
  datapoint inspector for that specific graph.
  """
  def chart_inspect_button(assigns) do
    ~H"""
    <button
      type="button"
      id={"inspect-#{@chart_id}"}
      phx-click={@on_inspect}
      phx-value-chart={@chart_id}
      aria-haspopup="dialog"
      aria-expanded={to_string(@active)}
      aria-label={gettext("Inspect chart datapoints")}
      title={gettext("Inspect datapoints & register definitions")}
      class={[
        "tv-inspect-btn inline-flex size-5 shrink-0 cursor-pointer items-center justify-center rounded-full bg-transparent p-0 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[var(--tv-focus-ring)]",
        if(@active,
          do: "scale-110 text-[var(--tv-accent)]",
          else: "text-[var(--tv-ink-muted)]"
        )
      ]}
    >
      <.icon name="hero-information-circle-micro" class="size-4" />
    </button>
    """
  end

  attr :spec, :map, default: nil
  attr :tab, :string, default: "variables"
  attr :timezone, :string, required: true
  attr :export_csv_path, :string, default: nil

  @doc """
  Right-hand slide-over inspector drawer matching the Engineering Diagnostics
  drawer vocabulary (`max-w-[540px]`, dimmed backdrop, `X` and `Escape` close).
  """
  def chart_inspector_drawer(assigns) do
    ~H"""
    <%= if @spec do %>
      <div
        id="chart-inspector-backdrop"
        phx-click="close_chart_inspector"
        class="fixed inset-0 z-50 bg-black/35 backdrop-blur-[1px]"
      />
      <aside
        id="chart-inspector-drawer"
        role="dialog"
        aria-modal="true"
        aria-label={gettext("Chart datapoint inspector")}
        phx-window-keydown="close_chart_inspector"
        phx-key="Escape"
        class="fixed inset-y-0 right-0 z-50 flex w-full max-w-[540px] flex-col border-l border-[var(--tv-border-strong)] bg-[var(--tv-surface)] shadow-2xl"
      >
        <%!-- Header --%>
        <div class="flex items-start justify-between gap-3 border-b border-[var(--tv-border)] px-5 py-4">
          <div class="min-w-0">
            <div class="flex flex-wrap items-center gap-2">
              <h2 id="chart-inspector-title" class="text-sm font-semibold text-[var(--tv-ink)]">
                {@spec.title}
              </h2>
              <span
                :if={@spec.bucket_label}
                class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[10px] font-medium text-[var(--tv-ink-secondary)]"
              >
                {@spec.bucket_label}
              </span>
              <span
                id="chart-inspector-point-count"
                class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[10px] font-medium text-[var(--tv-ink-secondary)]"
              >
                {ngettext(
                  "%{count} datapoint",
                  "%{count} datapoints",
                  @spec.total_points,
                  count: @spec.total_points
                )}
              </span>
            </div>
            <p class="mt-1 text-xs text-[var(--tv-ink-muted)]">
              <span class="tv-mono">{@spec.range_label}</span>
              <span aria-hidden="true"> · </span>
              <span class="tv-mono">{@timezone}</span>
            </p>
          </div>

          <button
            type="button"
            id="chart-inspector-close"
            phx-click="close_chart_inspector"
            aria-label={gettext("Close chart inspector")}
            class="cursor-pointer rounded-md p-1.5 text-[var(--tv-ink-muted)] transition-colors hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
          >
            <.icon name="hero-x-mark-micro" class="size-4" />
          </button>
        </div>

        <%!-- Segmented Tab Bar --%>
        <div class="flex items-center justify-between gap-2 border-b border-[var(--tv-border)] bg-[var(--tv-canvas)]/50 px-5 py-2.5">
          <div
            role="tablist"
            aria-label={gettext("Inspector views")}
            class="inline-flex items-center rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] p-0.5 text-xs font-medium"
          >
            <button
              type="button"
              id="chart-inspector-tab-variables"
              role="tab"
              aria-selected={to_string(@tab == "variables")}
              phx-click="select_inspector_tab"
              phx-value-tab="variables"
              class={[
                "cursor-pointer rounded-[4px] px-2.5 py-1 transition-colors duration-150",
                if(@tab == "variables",
                  do: "bg-[var(--tv-surface)] text-[var(--tv-ink)] shadow-xs",
                  else: "text-[var(--tv-ink-muted)] hover:text-[var(--tv-ink)]"
                )
              ]}
            >
              {gettext("Variables")}
              <span class="tv-mono ml-1 text-[10px] text-[var(--tv-ink-muted)]">
                {length(@spec.variables)}
              </span>
            </button>
            <button
              type="button"
              id="chart-inspector-tab-samples"
              role="tab"
              aria-selected={to_string(@tab == "samples")}
              phx-click="select_inspector_tab"
              phx-value-tab="samples"
              class={[
                "cursor-pointer rounded-[4px] px-2.5 py-1 transition-colors duration-150",
                if(@tab == "samples",
                  do: "bg-[var(--tv-surface)] text-[var(--tv-ink)] shadow-xs",
                  else: "text-[var(--tv-ink-muted)] hover:text-[var(--tv-ink)]"
                )
              ]}
            >
              {gettext("Datapoints")}
              <span class="tv-mono ml-1 text-[10px] text-[var(--tv-ink-muted)]">
                {@spec.total_points}
              </span>
            </button>
          </div>

          <span class="tv-mono text-[11px] text-[var(--tv-ink-muted)]">
            {@spec.unit}
          </span>
        </div>

        <%!-- Scrollable Body --%>
        <div class="flex-1 overflow-y-auto">
          <%= if @tab == "variables" do %>
            <div id="chart-inspector-variables-pane" class="divide-y divide-[var(--tv-border)]">
              <%!-- 1-Sentence Graph Summary --%>
              <div class="px-5 py-3.5">
                <p
                  id="chart-inspector-summary"
                  class="text-xs leading-relaxed text-[var(--tv-ink-secondary)]"
                >
                  {@spec.summary}
                </p>
                <div
                  :if={@spec.meters != []}
                  class="mt-2.5 flex flex-wrap items-center gap-1.5"
                >
                  <span class="text-[11px] font-medium text-[var(--tv-ink-muted)]">
                    {gettext("Source:")}
                  </span>
                  <span
                    :for={meter <- @spec.meters}
                    class="inline-flex items-center gap-1 rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-secondary)]"
                  >
                    <span class="font-medium text-[var(--tv-ink)]">{meter.name}</span>
                    <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">{meter.ref}</span>
                  </span>
                </div>
              </div>

              <%!-- Variables & 1-Sentence Explanations --%>
              <div class="px-5 py-4">
                <h3 class="mb-2.5 text-[11px] font-semibold uppercase tracking-wider text-[var(--tv-ink-secondary)]">
                  {gettext("Registers & Variables Used")}
                </h3>

                <ul
                  id="chart-inspector-variable-list"
                  class="divide-y divide-[var(--tv-border)]/70 rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)]/45"
                >
                  <li
                    :for={var <- @spec.variables}
                    id={"inspector-var-#{var.code}"}
                    class="px-3.5 py-2.5"
                  >
                    <div class="flex items-center justify-between gap-2">
                      <div class="flex min-w-0 items-center gap-2">
                        <span
                          class="size-2 shrink-0 rounded-full"
                          style={swatch_style(var.swatch)}
                        />
                        <span class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface)] px-1.5 py-0.5 text-[11px] font-semibold text-[var(--tv-ink)]">
                          {var.code}
                        </span>
                        <span class="truncate text-xs font-medium text-[var(--tv-ink)]">
                          {var.label}
                        </span>
                      </div>
                      <div class="flex shrink-0 items-baseline gap-1.5">
                        <%= if var.latest do %>
                          <span class="tv-mono text-xs font-semibold text-[var(--tv-ink)]">
                            {var.latest}
                          </span>
                          <span
                            :if={var.unit != "" and not String.ends_with?(var.latest, var.unit)}
                            class="tv-mono text-[10px] text-[var(--tv-ink-muted)]"
                          >
                            {var.unit}
                          </span>
                        <% else %>
                          <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">
                            {var.unit}
                          </span>
                        <% end %>
                      </div>
                    </div>
                    <p class="mt-1.5 pl-4 text-xs leading-relaxed text-[var(--tv-ink-secondary)]">
                      {var.explanation}
                    </p>
                  </li>
                </ul>
              </div>
            </div>
          <% else %>
            <%!-- Plotted Datapoints Table --%>
            <div id="chart-inspector-samples-pane" class="flex flex-col">
              <%= if @spec.rows == [] do %>
                <div class="px-5 py-12 text-center text-xs text-[var(--tv-ink-muted)]">
                  {gettext("No datapoints plotted in the selected time range.")}
                </div>
              <% else %>
                <div
                  :if={@spec.truncated?}
                  class="border-b border-[var(--tv-border)] bg-[var(--tv-surface-subtle)]/70 px-5 py-2 text-[11px] text-[var(--tv-ink-muted)]"
                >
                  {gettext("Showing latest %{shown} of %{total} plotted datapoints.",
                    shown: length(@spec.rows),
                    total: @spec.total_points
                  )}
                </div>
                <div class="overflow-x-auto">
                  <table
                    id="chart-inspector-samples-table"
                    class="min-w-full divide-y divide-[var(--tv-border)] text-left text-xs"
                  >
                    <thead class="sticky top-0 bg-[var(--tv-surface-subtle)] text-[10px] font-semibold uppercase tracking-wider text-[var(--tv-ink-muted)]">
                      <tr>
                        <th class="whitespace-nowrap px-4 py-2">{gettext("Timestamp")}</th>
                        <th
                          :for={col <- @spec.columns}
                          class="whitespace-nowrap px-3 py-2 text-right"
                        >
                          {col.label}
                        </th>
                      </tr>
                    </thead>
                    <tbody class="divide-y divide-[var(--tv-border)]/70">
                      <tr
                        :for={{row, idx} <- Enum.with_index(@spec.rows)}
                        class="hover:bg-[var(--tv-surface-subtle)]/45"
                      >
                        <td class="tv-mono whitespace-nowrap px-4 py-1.5 text-[11px] text-[var(--tv-ink-secondary)]">
                          <%= if row.label do %>
                            {row.label}
                          <% else %>
                            <time
                              id={"inspector-ts-#{@spec.chart_id}-#{idx}"}
                              phx-hook="LocalTime"
                              data-unix-ms={row.t}
                              data-timezone={@timezone}
                              data-compact="true"
                            >
                              {format_utc_fallback(row.t)}
                            </time>
                          <% end %>
                        </td>
                        <td
                          :for={val <- row.values}
                          class="tv-mono whitespace-nowrap px-3 py-1.5 text-right text-[11px] font-medium text-[var(--tv-ink)]"
                        >
                          {val}
                        </td>
                      </tr>
                    </tbody>
                  </table>
                </div>
              <% end %>
            </div>
          <% end %>
        </div>

        <%!-- Footer --%>
        <div class="flex items-center justify-between gap-3 border-t border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-5 py-2.5 text-[11px] text-[var(--tv-ink-muted)]">
          <%= if @export_csv_path do %>
            <a
              id="chart-inspector-export-csv"
              href={@export_csv_path}
              download
              class="inline-flex items-center gap-1.5 font-medium text-[var(--tv-accent-ink)] hover:underline"
            >
              <.icon name="hero-arrow-down-tray-micro" class="size-3.5" />
              <span>{gettext("Export raw CSV for period")}</span>
            </a>
          <% else %>
            <span>{gettext("Values reflect current chart aggregation")}</span>
          <% end %>
          <span class="tv-mono shrink-0">{gettext("ESC to close")}</span>
        </div>
      </aside>
    <% end %>
    """
  end

  # ============================================================================
  # Spec Builders (one per chart type across OverviewLive & DashboardLive)
  # ============================================================================

  @doc """
  Builds an inspection spec for Chart 1 (`consumption_phase_chart`).
  """
  def build_consumption_spec(chart_id, payload, opts \\ []) do
    source_mode = Map.get(payload, :source_mode, "load_consumption")
    series = Map.get(payload, :series, [])
    series_by_key = Map.new(series, &{&1.key, &1})

    title =
      if source_mode == "grid_import",
        do: gettext("Grid Import (Total & Per Phase)"),
        else: gettext("Cumulative Consumed Energy (Total & Per Phase)")

    summary =
      if source_mode == "grid_import" do
        gettext(
          "Plots utility grid import power (W / kW) clamped to non-negative values; drops to 0 W whenever solar surplus is exported."
        )
      else
        gettext(
          "Plots active electrical load power (W / kW) across the total circuit and each energized phase channel."
        )
      end

    pt_explanation =
      if source_mode == "grid_import" do
        gettext(
          "Total active power clamped to positive values (max(pt, 0)) to isolate utility grid import."
        )
      else
        gettext("Total active power consumed across all energized phases of the monitored load.")
      end

    variables =
      [
        %{
          code: "pt",
          label:
            if(source_mode == "grid_import",
              do: gettext("Total Grid Import"),
              else: gettext("Total Active Power")
            ),
          unit: "W",
          swatch: "--tv-chart-total",
          latest: latest_series_power(series_by_key["total"]),
          explanation: pt_explanation
        }
      ]
      |> maybe_add_phase_consumption_var(
        series_by_key["phase_a"],
        "pa",
        gettext("Phase A Active Power"),
        "--tv-phase-a",
        gettext("Non-negative active power drawn on Phase A (L1) while energized.")
      )
      |> maybe_add_phase_consumption_var(
        series_by_key["phase_b"],
        "pb",
        gettext("Phase B Active Power"),
        "--tv-phase-b",
        gettext("Non-negative active power drawn on Phase B (L2) while energized.")
      )
      |> maybe_add_phase_consumption_var(
        series_by_key["phase_c"],
        "pc",
        gettext("Phase C Active Power"),
        "--tv-phase-c",
        gettext("Non-negative active power drawn on Phase C (L3) while energized.")
      )
      |> maybe_add_voltage_gate_var(Map.get(payload, :show_phases, false), payload)

    {columns, rows, total_points, truncated?} = build_series_table(series, &format_power_cell/1)

    %{
      chart_id: chart_id,
      title: title,
      summary: summary,
      unit: "W / kW",
      bucket_label: Keyword.get(opts, :bucket_label),
      range_label: Keyword.get(opts, :range_label, ""),
      meters: Keyword.get(opts, :meters, []),
      variables: variables,
      columns: columns,
      rows: rows,
      total_points: total_points,
      truncated?: truncated?
    }
  end

  @doc """
  Builds an inspection spec for Chart 2 (`generation_vs_consumption_chart`).
  """
  def build_gen_vs_con_spec(chart_id, payload, opts \\ []) do
    source_mode = Map.get(payload, :source_mode, "grid_exchange")
    default_view = Map.get(payload, :default_view, "comparison")
    points = Map.get(payload, :points, [])
    phase_gen = Map.get(payload, :phase_gen)
    phase_con = Map.get(payload, :phase_con)
    totals = Map.get(payload, :totals, %{})

    title =
      case {source_mode, default_view} do
        {_, "phase_con"} -> gettext("Consumed Energy by Phase")
        {_, "phase_gen"} -> gettext("Grid Injection/Supply by Phase")
        {"grid_exchange", _} -> gettext("Grid Injection vs. Grid Import")
        {"generation_vs_load", _} -> gettext("Total Generation vs. Load Consumption")
        {"gross_generation", _} -> gettext("PV Generation Energy")
        {"load_consumption", _} -> gettext("Energy Balance")
        _ -> gettext("Grid Injection vs. Grid Import")
      end

    summary =
      case source_mode do
        "grid_exchange" ->
          gettext(
            "Computes interval energy deltas (kWh) from bidirectional odometer registers, contrasting utility grid injection against grid import."
          )

        "generation_vs_load" ->
          gettext(
            "Computes interval energy deltas (kWh) comparing dedicated PV generation meters against load consumption circuits."
          )

        "gross_generation" ->
          gettext(
            "Computes interval energy deltas (kWh) produced by the dedicated generation meter."
          )

        _ ->
          gettext("Computes interval energy deltas (kWh) consumed across the monitored load.")
      end

    variables =
      build_gvc_variables(source_mode, totals, phase_gen, phase_con, payload)

    {columns, rows, total_points, truncated?} =
      build_gvc_table(points, source_mode, default_view, phase_gen, phase_con, payload)

    %{
      chart_id: chart_id,
      title: title,
      summary: summary,
      unit: "kWh",
      bucket_label: Map.get(payload, :bucket_label),
      range_label: Keyword.get(opts, :range_label, ""),
      meters: Keyword.get(opts, :meters, []),
      variables: variables,
      columns: columns,
      rows: rows,
      total_points: total_points,
      truncated?: truncated?
    }
  end

  @doc """
  Builds an inspection spec for Chart 3 (`generation_power_chart`).
  """
  def build_generation_power_spec(chart_id, payload, opts \\ []) do
    source_mode = Map.get(payload, :source_mode, "grid_injection")
    points = Map.get(payload, :points, [])

    title =
      if source_mode == "gross_generation",
        do: gettext("Generation — Active & Reactive Power"),
        else: gettext("Grid Injection — Active & Reactive Power")

    summary =
      if source_mode == "gross_generation" do
        gettext(
          "Overlays active generation power (W / kW) and reactive power (VAr / kVAr) on aligned dual axes sharing a 0 baseline."
        )
      else
        gettext(
          "Overlays grid-injected active power (W / kW) and reactive power (VAr / kVAr) gated strictly to export intervals (pt < 0)."
        )
      end

    latest_pt = latest_tuple_value(points, 1)
    latest_qt = latest_tuple_value(points, 2)

    variables = [
      %{
        code: "pt",
        label:
          if(source_mode == "gross_generation",
            do: gettext("Active Generation"),
            else: gettext("Active Grid Injection")
          ),
        unit: "W",
        swatch: "--tv-export",
        latest: format_power_cell(latest_pt),
        explanation:
          if(source_mode == "gross_generation",
            do:
              gettext(
                "Absolute total active power (|pt|) generated directly by the dedicated generation meter."
              ),
            else:
              gettext(
                "Inverted total active power clamped to export intervals (max(-pt, 0)) showing surplus injected into the grid."
              )
          )
      },
      %{
        code: "qt",
        label: gettext("Total Reactive Power"),
        unit: "VAr",
        swatch: "--tv-reactive",
        latest: format_reactive_cell(latest_qt),
        explanation:
          if(source_mode == "gross_generation",
            do:
              gettext(
                "Signed total reactive power exchanged by the solar inverter alongside active generation."
              ),
            else:
              gettext(
                "Signed total reactive power sampled strictly during active grid injection (pt < 0) so nighttime load VAr is excluded."
              )
          )
      }
    ]

    columns = [
      %{key: "active", label: gettext("Active (W)")},
      %{key: "reactive", label: gettext("Reactive (VAr)")}
    ]

    total_points = length(points)
    truncated? = total_points > @max_preview_rows

    rows =
      points
      |> Enum.reverse()
      |> Enum.take(@max_preview_rows)
      |> Enum.map(fn [t, active_w, reactive_var] ->
        %{
          t: t,
          label: nil,
          values: [format_power_cell(active_w), format_reactive_cell(reactive_var)]
        }
      end)

    %{
      chart_id: chart_id,
      title: title,
      summary: summary,
      unit: "W / kW · VAr / kVAr",
      bucket_label: Keyword.get(opts, :bucket_label),
      range_label: Keyword.get(opts, :range_label, ""),
      meters: Keyword.get(opts, :meters, []),
      variables: variables,
      columns: columns,
      rows: rows,
      total_points: total_points,
      truncated?: truncated?
    }
  end

  @doc """
  Builds an inspection spec for `OverviewLive`'s multi-meter Power Distribution chart (`daily-power-chart`).
  """
  def build_daily_power_spec(chart_id, payload, opts \\ []) do
    series = Map.get(payload, :series, [])

    variables = [
      %{
        code: "pt",
        label: gettext("Net Active Power (per meter)"),
        unit: "W",
        swatch: "--tv-export",
        latest: latest_multi_meter_pt(series),
        explanation:
          gettext(
            "Signed net active power plotted independently for each included meter; negative values shade emerald (export) and positive values shade amber (import)."
          )
      }
    ]

    {columns, rows, total_points, truncated?} = build_daily_power_table(series)

    %{
      chart_id: chart_id,
      title: gettext("Power Distribution"),
      summary:
        gettext(
          "Compares net active power curves (pt) side by side across all active meters included in Overview without summing across circuits."
        ),
      unit: "W / kW",
      bucket_label: Keyword.get(opts, :bucket_label),
      range_label: Keyword.get(opts, :range_label, ""),
      meters:
        Enum.map(series, fn s ->
          %{name: s.name, ref: s.ref}
        end),
      variables: variables,
      columns: columns,
      rows: rows,
      total_points: total_points,
      truncated?: truncated?
    }
  end

  @doc """
  Builds an inspection spec for `DashboardLive`'s Active Power Trend (`power-trend-chart`).
  """
  def build_telemetry_power_spec(chart_id, points, opts \\ []) do
    inactive_v = Keyword.get(opts, :inactive_voltage_v, 5.0)
    has_pa? = phase_active_in_points?(points, :pa, :uarms, inactive_v)
    has_pb? = phase_active_in_points?(points, :pb, :ubrms, inactive_v)
    has_pc? = phase_active_in_points?(points, :pc, :ucrms, inactive_v)

    variables =
      [
        %{
          code: "pt",
          label: gettext("Total Active Power"),
          unit: "W",
          swatch: "--tv-chart-total",
          latest: latest_point_field(points, :pt, &format_power_cell/1),
          explanation:
            gettext(
              "Net three-phase active power across all phases; positive values import from the grid and negative values export surplus."
            )
        }
      ]
      |> maybe_append_var(has_pa?, %{
        code: "pa",
        label: gettext("Phase A Active Power"),
        unit: "W",
        swatch: "--tv-phase-a",
        latest: latest_point_field(points, :pa, &format_power_cell/1),
        explanation:
          gettext("Instantaneous active power on Phase A (L1), signed by power flow direction.")
      })
      |> maybe_append_var(has_pb?, %{
        code: "pb",
        label: gettext("Phase B Active Power"),
        unit: "W",
        swatch: "--tv-phase-b",
        latest: latest_point_field(points, :pb, &format_power_cell/1),
        explanation:
          gettext("Instantaneous active power on Phase B (L2), signed by power flow direction.")
      })
      |> maybe_append_var(has_pc?, %{
        code: "pc",
        label: gettext("Phase C Active Power"),
        unit: "W",
        swatch: "--tv-phase-c",
        latest: latest_point_field(points, :pc, &format_power_cell/1),
        explanation:
          gettext("Instantaneous active power on Phase C (L3), signed by power flow direction.")
      })
      |> maybe_append_var(has_pa? or has_pb? or has_pc?, %{
        code: "u*rms",
        label: gettext("Inactive Phase Gate"),
        unit: "V",
        swatch: "--tv-ink-muted",
        latest: "< #{Telemetry.format_number(inactive_v, 1)} V",
        explanation:
          gettext(
            "Phase RMS voltages (uarms, ubrms, ucrms) suppress unenergized phase curves below the configured threshold."
          )
      })

    col_defs =
      [{:pt, "pt", &format_power_cell/1}]
      |> maybe_append_col(has_pa?, {:pa, "pa", &format_power_cell/1})
      |> maybe_append_col(has_pb?, {:pb, "pb", &format_power_cell/1})
      |> maybe_append_col(has_pc?, {:pc, "pc", &format_power_cell/1})

    {columns, rows, total_points, truncated?} = build_telemetry_points_table(points, col_defs)

    %{
      chart_id: chart_id,
      title: gettext("Active Power"),
      summary:
        gettext(
          "Tracks signed total and per-phase active power (W / kW) for the selected meter over the active time window."
        ),
      unit: "W / kW",
      bucket_label: Keyword.get(opts, :bucket_label),
      range_label: Keyword.get(opts, :range_label, ""),
      meters: Keyword.get(opts, :meters, []),
      variables: variables,
      columns: columns,
      rows: rows,
      total_points: total_points,
      truncated?: truncated?
    }
  end

  @doc """
  Builds an inspection spec for `DashboardLive`'s switchable secondary trend
  (`voltage-trend-chart`), adapting automatically to `"voltage"`, `"current"`, or `"pf"`.
  """
  def build_telemetry_secondary_spec(chart_id, metric, points, opts \\ []) do
    inactive_v = Keyword.get(opts, :inactive_voltage_v, 5.0)

    case metric do
      "current" ->
        has_it? = any_point_number?(points, :itrms)
        has_ia? = phase_active_in_points?(points, :iarms, :uarms, inactive_v)
        has_ib? = phase_active_in_points?(points, :ibrms, :ubrms, inactive_v)
        has_ic? = phase_active_in_points?(points, :icrms, :ucrms, inactive_v)

        variables =
          []
          |> maybe_append_var(has_it?, %{
            code: "itrms",
            label: gettext("Total RMS Current"),
            unit: "A",
            swatch: "--tv-chart-total",
            latest: latest_point_field(points, :itrms, &format_current_cell/1),
            explanation:
              gettext(
                "Combined total RMS electrical current across all phases reported by the meter."
              )
          })
          |> maybe_append_var(has_ia?, %{
            code: "iarms",
            label: gettext("Phase A RMS Current"),
            unit: "A",
            swatch: "--tv-phase-a",
            latest: latest_point_field(points, :iarms, &format_current_cell/1),
            explanation:
              gettext("True RMS electrical current flowing through the Phase A (L1) conductor.")
          })
          |> maybe_append_var(has_ib?, %{
            code: "ibrms",
            label: gettext("Phase B RMS Current"),
            unit: "A",
            swatch: "--tv-phase-b",
            latest: latest_point_field(points, :ibrms, &format_current_cell/1),
            explanation:
              gettext("True RMS electrical current flowing through the Phase B (L2) conductor.")
          })
          |> maybe_append_var(has_ic?, %{
            code: "icrms",
            label: gettext("Phase C RMS Current"),
            unit: "A",
            swatch: "--tv-phase-c",
            latest: latest_point_field(points, :icrms, &format_current_cell/1),
            explanation:
              gettext("True RMS electrical current flowing through the Phase C (L3) conductor.")
          })

        col_defs =
          []
          |> maybe_append_col(has_it?, {:itrms, "itrms", &format_current_cell/1})
          |> maybe_append_col(has_ia?, {:iarms, "iarms", &format_current_cell/1})
          |> maybe_append_col(has_ib?, {:ibrms, "ibrms", &format_current_cell/1})
          |> maybe_append_col(has_ic?, {:icrms, "icrms", &format_current_cell/1})

        {columns, rows, total_points, truncated?} = build_telemetry_points_table(points, col_defs)

        %{
          chart_id: chart_id,
          title: gettext("RMS Current Trend"),
          summary:
            gettext(
              "Monitors per-phase and total RMS current (A) to surface phase imbalance and conductor loading."
            ),
          unit: "A",
          bucket_label: Keyword.get(opts, :bucket_label),
          range_label: Keyword.get(opts, :range_label, ""),
          meters: Keyword.get(opts, :meters, []),
          variables: variables,
          columns: columns,
          rows: rows,
          total_points: total_points,
          truncated?: truncated?
        }

      "pf" ->
        has_pft? = any_point_number?(points, :pft)
        has_pfa? = phase_active_in_points?(points, :pfa, :uarms, inactive_v)
        has_pfb? = phase_active_in_points?(points, :pfb, :ubrms, inactive_v)
        has_pfc? = phase_active_in_points?(points, :pfc, :ucrms, inactive_v)

        variables =
          []
          |> maybe_append_var(has_pft?, %{
            code: "pft",
            label: gettext("System Power Factor"),
            unit: "PF",
            swatch: "--tv-chart-total",
            latest: latest_point_field(points, :pft, &format_pf_cell/1),
            explanation:
              gettext(
                "Ratio of total active to apparent power; magnitudes below the alert threshold highlight reactive losses."
              )
          })
          |> maybe_append_var(has_pfa?, %{
            code: "pfa",
            label: gettext("Phase A Power Factor"),
            unit: "PF",
            swatch: "--tv-phase-a",
            latest: latest_point_field(points, :pfa, &format_pf_cell/1),
            explanation:
              gettext(
                "Power factor on Phase A (L1), where a negative sign indicates export quadrant flow."
              )
          })
          |> maybe_append_var(has_pfb?, %{
            code: "pfb",
            label: gettext("Phase B Power Factor"),
            unit: "PF",
            swatch: "--tv-phase-b",
            latest: latest_point_field(points, :pfb, &format_pf_cell/1),
            explanation:
              gettext(
                "Power factor on Phase B (L2), where a negative sign indicates export quadrant flow."
              )
          })
          |> maybe_append_var(has_pfc?, %{
            code: "pfc",
            label: gettext("Phase C Power Factor"),
            unit: "PF",
            swatch: "--tv-phase-c",
            latest: latest_point_field(points, :pfc, &format_pf_cell/1),
            explanation:
              gettext(
                "Power factor on Phase C (L3), where a negative sign indicates export quadrant flow."
              )
          })

        col_defs =
          []
          |> maybe_append_col(has_pft?, {:pft, "pft", &format_pf_cell/1})
          |> maybe_append_col(has_pfa?, {:pfa, "pfa", &format_pf_cell/1})
          |> maybe_append_col(has_pfb?, {:pfb, "pfb", &format_pf_cell/1})
          |> maybe_append_col(has_pfc?, {:pfc, "pfc", &format_pf_cell/1})

        {columns, rows, total_points, truncated?} = build_telemetry_points_table(points, col_defs)

        %{
          chart_id: chart_id,
          title: gettext("Power Factor Trend"),
          summary:
            gettext(
              "Tracks system and per-phase power factor against the configured threshold to diagnose reactive demand."
            ),
          unit: "PF",
          bucket_label: Keyword.get(opts, :bucket_label),
          range_label: Keyword.get(opts, :range_label, ""),
          meters: Keyword.get(opts, :meters, []),
          variables: variables,
          columns: columns,
          rows: rows,
          total_points: total_points,
          truncated?: truncated?
        }

      _voltage ->
        has_ua? = phase_active_in_points?(points, :uarms, :uarms, inactive_v)
        has_ub? = phase_active_in_points?(points, :ubrms, :ubrms, inactive_v)
        has_uc? = phase_active_in_points?(points, :ucrms, :ucrms, inactive_v)

        variables =
          []
          |> maybe_append_var(has_ua?, %{
            code: "uarms",
            label: gettext("Phase A RMS Voltage"),
            unit: "V",
            swatch: "--tv-phase-a",
            latest: latest_point_field(points, :uarms, &format_voltage_cell/1),
            explanation:
              gettext(
                "True RMS line-to-neutral voltage on Phase A (L1) checked against nominal compliance bands."
              )
          })
          |> maybe_append_var(has_ub?, %{
            code: "ubrms",
            label: gettext("Phase B RMS Voltage"),
            unit: "V",
            swatch: "--tv-phase-b",
            latest: latest_point_field(points, :ubrms, &format_voltage_cell/1),
            explanation:
              gettext(
                "True RMS line-to-neutral voltage on Phase B (L2) checked against nominal compliance bands."
              )
          })
          |> maybe_append_var(has_uc?, %{
            code: "ucrms",
            label: gettext("Phase C RMS Voltage"),
            unit: "V",
            swatch: "--tv-phase-c",
            latest: latest_point_field(points, :ucrms, &format_voltage_cell/1),
            explanation:
              gettext(
                "True RMS line-to-neutral voltage on Phase C (L3) checked against nominal compliance bands."
              )
          })

        col_defs =
          []
          |> maybe_append_col(has_ua?, {:uarms, "uarms", &format_voltage_cell/1})
          |> maybe_append_col(has_ub?, {:ubrms, "ubrms", &format_voltage_cell/1})
          |> maybe_append_col(has_uc?, {:ucrms, "ucrms", &format_voltage_cell/1})

        {columns, rows, total_points, truncated?} = build_telemetry_points_table(points, col_defs)

        %{
          chart_id: chart_id,
          title: gettext("RMS Voltage"),
          summary:
            gettext(
              "Monitors line-to-neutral RMS voltage (V) on each energized phase relative to configured compliance bounds."
            ),
          unit: "V",
          bucket_label: Keyword.get(opts, :bucket_label),
          range_label: Keyword.get(opts, :range_label, ""),
          meters: Keyword.get(opts, :meters, []),
          variables: variables,
          columns: columns,
          rows: rows,
          total_points: total_points,
          truncated?: truncated?
        }
    end
  end

  # ============================================================================
  # Private Helpers
  # ============================================================================

  defp build_gvc_variables(source_mode, totals, phase_gen, phase_con, payload) do
    gen_total = Map.get(totals, :generation_kwh)
    con_total = Map.get(totals, :consumption_kwh)
    sub_total = Map.get(totals, :submeter_kwh)
    has_submeter? = Map.get(payload, :has_submeter, false)
    submeter_label = Map.get(payload, :submeter_label) || gettext("Submeter Load")

    base =
      case source_mode do
        "grid_exchange" ->
          [
            %{
              code: "ept_g",
              label: gettext("Grid Injection Energy"),
              unit: "kWh",
              swatch: "--tv-export",
              latest: format_kwh_cell(gen_total),
              explanation:
                gettext(
                  "Cumulative active energy injected into the utility grid, plotted as per-interval odometer deltas (Δ ept_g)."
                )
            },
            %{
              code: "ept_c",
              label: gettext("Grid Import Energy"),
              unit: "kWh",
              swatch: "--tv-import",
              latest: format_kwh_cell(con_total),
              explanation:
                gettext(
                  "Cumulative active energy supplied by the utility grid, plotted as per-interval odometer deltas (Δ ept_c)."
                )
            }
          ]

        "generation_vs_load" ->
          [
            %{
              code: "ept_g",
              label: gettext("PV Generation Energy"),
              unit: "kWh",
              swatch: "--tv-export",
              latest: format_kwh_cell(gen_total),
              explanation:
                gettext(
                  "Cumulative active energy produced by the generation meter, plotted as interval odometer deltas."
                )
            },
            %{
              code: "ept_c / ept",
              label: gettext("Load Consumption Energy"),
              unit: "kWh",
              swatch: "--tv-import",
              latest: format_kwh_cell(con_total),
              explanation:
                gettext(
                  "Cumulative active energy consumed by monitored load circuits, plotted as interval odometer deltas."
                )
            }
          ]

        "gross_generation" ->
          [
            %{
              code: "ept_g / ept",
              label: gettext("PV Generation Energy"),
              unit: "kWh",
              swatch: "--tv-export",
              latest: format_kwh_cell(gen_total),
              explanation:
                gettext(
                  "Cumulative active energy generated by the dedicated solar meter, plotted as interval odometer deltas."
                )
            }
          ]

        _ ->
          [
            %{
              code: "ept / ept_c",
              label: gettext("Load Consumption Energy"),
              unit: "kWh",
              swatch: "--tv-import",
              latest: format_kwh_cell(con_total),
              explanation:
                gettext(
                  "Cumulative active energy drawn by the load circuit, plotted as per-interval odometer deltas."
                )
            }
          ]
      end

    base
    |> maybe_append_var(has_submeter?, %{
      code: "ept (sub)",
      label: submeter_label,
      unit: "kWh",
      swatch: "--tv-phase-b",
      latest: format_kwh_cell(sub_total),
      explanation:
        gettext(
          "Downstream submeter consumed energy overlaid for reference without adding to the upstream utility grid balance."
        )
    })
    |> maybe_append_var(not is_nil(phase_gen), %{
      code: "epa_g..epc_g",
      label: gettext("Per-Phase Grid Injection/Supply Energy"),
      unit: "kWh",
      swatch: "--tv-phase-a",
      latest: nil,
      explanation:
        gettext(
          "Per-phase cumulative grid injection/supply energy counters powering the Injection/Supply by Phase breakdown tab."
        )
    })
    |> maybe_append_var(not is_nil(phase_con), %{
      code: "epa_c..epc_c / epa..epc",
      label: gettext("Per-Phase Consumed Energy"),
      unit: "kWh",
      swatch: "--tv-phase-b",
      latest: nil,
      explanation:
        gettext(
          "Per-phase cumulative consumed energy counters powering the Consumed by Phase breakdown tab."
        )
    })
  end

  defp build_gvc_table(points, source_mode, default_view, phase_gen, phase_con, payload) do
    cond do
      default_view == "phase_con" and is_map(phase_con) ->
        build_phase_energy_table(phase_con)

      default_view == "phase_gen" and is_map(phase_gen) ->
        build_phase_energy_table(phase_gen)

      true ->
        has_submeter? = Map.get(payload, :has_submeter, false)
        submeter_col_label = Map.get(payload, :submeter_label) || gettext("Submeter (kWh)")

        active_points =
          Enum.filter(points, fn p ->
            is_number(Map.get(p, :generation)) or is_number(Map.get(p, :consumption)) or
              is_number(Map.get(p, :submeter))
          end)

        gen_col_label =
          if source_mode == "grid_exchange",
            do: gettext("Injected (kWh)"),
            else: gettext("Generated (kWh)")

        con_col_label =
          if source_mode == "grid_exchange",
            do: gettext("Imported (kWh)"),
            else: gettext("Consumed (kWh)")

        columns =
          [
            %{key: "generation", label: gen_col_label},
            %{key: "consumption", label: con_col_label},
            %{key: "balance", label: gettext("Balance (kWh)")}
          ] ++ if(has_submeter?, do: [%{key: "submeter", label: submeter_col_label}], else: [])

        total_points = length(active_points)
        truncated? = total_points > @max_preview_rows

        rows =
          active_points
          |> Enum.reverse()
          |> Enum.take(@max_preview_rows)
          |> Enum.map(fn p ->
            base_vals = [
              format_kwh_cell(Map.get(p, :generation)),
              format_kwh_cell(Map.get(p, :consumption)),
              format_signed_kwh_cell(Map.get(p, :balance))
            ]

            vals =
              if has_submeter?,
                do: base_vals ++ [format_kwh_cell(Map.get(p, :submeter))],
                else: base_vals

            %{
              t: p.t,
              label: Map.get(p, :full_label) || Map.get(p, :label),
              values: vals
            }
          end)

        {columns, rows, total_points, truncated?}
    end
  end

  defp build_phase_energy_table(phase_view) do
    pts = Map.get(phase_view, :points, [])

    active_pts =
      Enum.filter(pts, fn p ->
        Enum.any?([:total, :phase_a, :phase_b, :phase_c], &is_number(Map.get(p, &1)))
      end)

    col_defs =
      [
        {:total, gettext("Total (kWh)")},
        {:phase_a, gettext("Phase A")},
        {:phase_b, gettext("Phase B")},
        {:phase_c, gettext("Phase C")}
      ]
      |> Enum.filter(fn {key, _} -> Enum.any?(active_pts, &is_number(Map.get(&1, key))) end)

    columns = Enum.map(col_defs, fn {key, label} -> %{key: Atom.to_string(key), label: label} end)
    total_points = length(active_pts)
    truncated? = total_points > @max_preview_rows

    rows =
      active_pts
      |> Enum.reverse()
      |> Enum.take(@max_preview_rows)
      |> Enum.map(fn p ->
        %{
          t: p.t,
          label: Map.get(p, :full_label) || Map.get(p, :label),
          values: Enum.map(col_defs, fn {key, _} -> format_kwh_cell(Map.get(p, key)) end)
        }
      end)

    {columns, rows, total_points, truncated?}
  end

  defp build_series_table(series, formatter) do
    columns =
      Enum.map(series, fn s ->
        %{key: s.key, label: series_column_label(s.key)}
      end)

    by_time =
      Enum.reduce(series, %{}, fn s, acc ->
        Enum.reduce(Map.get(s, :points, []), acc, fn [t, val], inner ->
          Map.update(inner, t, %{s.key => val}, &Map.put(&1, s.key, val))
        end)
      end)

    sorted_times = by_time |> Map.keys() |> Enum.sort(:desc)
    total_points = length(sorted_times)
    truncated? = total_points > @max_preview_rows

    rows =
      sorted_times
      |> Enum.take(@max_preview_rows)
      |> Enum.map(fn t ->
        row_map = Map.fetch!(by_time, t)

        %{
          t: t,
          label: nil,
          values: Enum.map(series, fn s -> formatter.(Map.get(row_map, s.key)) end)
        }
      end)

    {columns, rows, total_points, truncated?}
  end

  defp build_daily_power_table(series) do
    columns =
      Enum.map(series, fn s ->
        %{key: s.id, label: s.name}
      end)

    by_time =
      Enum.reduce(series, %{}, fn s, acc ->
        Enum.reduce(Map.get(s, :points, []), acc, fn [t, val], inner ->
          Map.update(inner, t, %{s.id => val}, &Map.put(&1, s.id, val))
        end)
      end)

    sorted_times = by_time |> Map.keys() |> Enum.sort(:desc)
    total_points = length(sorted_times)
    truncated? = total_points > @max_preview_rows

    rows =
      sorted_times
      |> Enum.take(@max_preview_rows)
      |> Enum.map(fn t ->
        row_map = Map.fetch!(by_time, t)

        %{
          t: t,
          label: nil,
          values: Enum.map(series, fn s -> format_power_cell(Map.get(row_map, s.id)) end)
        }
      end)

    {columns, rows, total_points, truncated?}
  end

  defp build_telemetry_points_table(points, col_defs) do
    columns =
      Enum.map(col_defs, fn {key, label, _fmt} ->
        %{key: Atom.to_string(key), label: label}
      end)

    total_points = length(points)
    truncated? = total_points > @max_preview_rows

    rows =
      points
      |> Enum.reverse()
      |> Enum.take(@max_preview_rows)
      |> Enum.map(fn p ->
        %{
          t: p.t,
          label: nil,
          values: Enum.map(col_defs, fn {key, _label, fmt} -> fmt.(Map.get(p, key)) end)
        }
      end)

    {columns, rows, total_points, truncated?}
  end

  defp maybe_add_phase_consumption_var(vars, nil, _code, _label, _swatch, _explanation), do: vars

  defp maybe_add_phase_consumption_var(vars, series, code, label, swatch, explanation) do
    vars ++
      [
        %{
          code: code,
          label: label,
          unit: "W",
          swatch: swatch,
          latest: latest_series_power(series),
          explanation: explanation
        }
      ]
  end

  defp maybe_add_voltage_gate_var(vars, false, _payload), do: vars

  defp maybe_add_voltage_gate_var(vars, true, payload) do
    cutoff = Map.get(payload, :inactive_phase_voltage_v, 5.0)

    vars ++
      [
        %{
          code: "u*rms",
          label: gettext("Inactive Phase Gate"),
          unit: "V",
          swatch: "--tv-ink-muted",
          latest: "< #{Telemetry.format_number(cutoff, 1)} V",
          explanation:
            gettext(
              "Phase RMS voltages (uarms, ubrms, ucrms) filter out unenergized channels below the configured cutoff."
            )
        }
      ]
  end

  defp maybe_append_var(vars, true, var), do: vars ++ [var]
  defp maybe_append_var(vars, false, _var), do: vars

  defp maybe_append_col(cols, true, col), do: cols ++ [col]
  defp maybe_append_col(cols, false, _col), do: cols

  defp any_point_number?(points, key) do
    Enum.any?(points, &is_number(Map.get(&1, key)))
  end

  defp phase_active_in_points?(points, key, voltage_key, inactive_v) do
    has_val? = any_point_number?(points, key)

    if not has_val? do
      false
    else
      has_voltage? = any_point_number?(points, voltage_key)

      if has_voltage? do
        Enum.any?(points, fn p ->
          u = Map.get(p, voltage_key)
          is_number(u) and u >= inactive_v
        end)
      else
        true
      end
    end
  end

  defp latest_series_power(nil), do: nil

  defp latest_series_power(%{points: pts}) when is_list(pts) do
    pts
    |> Enum.reverse()
    |> Enum.find_value(fn
      [_t, val] when is_number(val) -> format_power_cell(val)
      _ -> nil
    end)
  end

  defp latest_series_power(_), do: nil

  defp latest_multi_meter_pt(series) do
    case series do
      [single] -> latest_series_power(single)
      _ -> nil
    end
  end

  defp latest_tuple_value(points, idx) do
    points
    |> Enum.reverse()
    |> Enum.find_value(fn row ->
      val = Enum.at(row, idx)
      if is_number(val), do: val, else: nil
    end)
  end

  defp latest_point_field(points, key, formatter) do
    points
    |> Enum.reverse()
    |> Enum.find_value(fn p ->
      val = Map.get(p, key)
      if is_number(val), do: formatter.(val), else: nil
    end)
  end

  defp series_column_label("total"), do: gettext("Total")
  defp series_column_label("phase_a"), do: gettext("Phase A")
  defp series_column_label("phase_b"), do: gettext("Phase B")
  defp series_column_label("phase_c"), do: gettext("Phase C")
  defp series_column_label(other), do: other

  defp swatch_style(css_var) when is_binary(css_var), do: "background-color: var(#{css_var})"
  defp swatch_style(_), do: "background-color: var(--tv-ink-muted)"

  defp format_power_cell(val) when is_number(val) do
    {num, unit} = Telemetry.format_power(val)
    "#{num} #{unit}"
  end

  defp format_power_cell(_), do: "—"

  defp format_reactive_cell(val) when is_number(val) do
    {num, unit} = Telemetry.format_reactive_power(val)
    "#{num} #{unit}"
  end

  defp format_reactive_cell(_), do: "—"

  defp format_voltage_cell(val) when is_number(val),
    do: "#{Telemetry.format_number(val, 1)} V"

  defp format_voltage_cell(_), do: "—"

  defp format_current_cell(val) when is_number(val),
    do: "#{Telemetry.format_number(val, 2)} A"

  defp format_current_cell(_), do: "—"

  defp format_pf_cell(val) when is_number(val),
    do: Telemetry.format_number(val, 3)

  defp format_pf_cell(_), do: "—"

  defp format_kwh_cell(val) when is_number(val) do
    decimals = if abs(val) > 0 and abs(val) < 0.1, do: 3, else: 2
    Telemetry.format_number(val, decimals)
  end

  defp format_kwh_cell(_), do: "—"

  defp format_signed_kwh_cell(val) when is_number(val) do
    sign = if val > 0, do: "+", else: ""
    "#{sign}#{format_kwh_cell(val)}"
  end

  defp format_signed_kwh_cell(_), do: "—"

  defp format_utc_fallback(ms) when is_integer(ms) do
    case DateTime.from_unix(ms, :millisecond) do
      {:ok, dt} -> Calendar.strftime(dt, "%d/%m %H:%M:%S")
      _ -> "—"
    end
  end

  defp format_utc_fallback(_), do: "—"
end
