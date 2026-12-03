defmodule TrivoltexWeb.OverviewLive do
  use TrivoltexWeb, :live_view

  import TrivoltexWeb.ChartInspectorComponents
  import TrivoltexWeb.EnergyChartComponents
  import TrivoltexWeb.TimeRangeComponents

  alias Trivoltex.Energy
  alias Trivoltex.Energy.AnalyticsCharts
  alias Trivoltex.Energy.CsvExport
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Energy.Settings
  alias Trivoltex.Energy.Telemetry
  alias Trivoltex.Energy.TimeRange

  @default_live_debounce_ms 1_500
  @default_preset "today"

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Energy.subscribe_settings()
      Energy.subscribe_devices()
    end

    default_tz = TimeRange.default_timezone()
    initial_range = TimeRange.build_preset(@default_preset, default_tz, DateTime.utc_now(), true)
    fleet_total_count = Energy.count_devices("")
    settings = Energy.get_settings()

    socket =
      socket
      |> assign(:page_title, gettext("Daily Overview"))
      |> assign(:settings, settings)
      |> assign(:timezone, default_tz)
      |> assign(:time_range, initial_range)
      |> assign(:previous_preset, @default_preset)
      |> assign(:presets, TimeRange.presets())
      |> assign(:range_picker_open, false)
      |> assign(:range_form, range_form_for(initial_range))
      |> assign(:range_error, nil)
      |> assign(:viewing_today?, true)
      |> assign(:is_live?, true)
      |> assign(:bucket_spec, TimeRange.bucket_spec(initial_range))
      |> assign(:energy_granularity, TimeRange.energy_granularity(initial_range))
      |> assign(:fleet_total_count, fleet_total_count)
      |> assign(:excluded_active_count, 0)
      |> assign(:devices, [])
      |> assign(:last_reading_at, nil)
      |> assign(:power_chart, empty_power_chart(initial_range))
      |> assign(:energy_chart, empty_energy_chart(initial_range))
      |> assign(
        :consumption_chart,
        AnalyticsCharts.empty_consumption_payload(
          initial_range,
          TimeRange.bucket_spec(initial_range)
        )
      )
      |> assign(
        :gen_vs_con_chart,
        AnalyticsCharts.empty_generation_vs_consumption_payload(initial_range)
      )
      |> assign(
        :generation_power_chart,
        AnalyticsCharts.empty_generation_power_payload(
          initial_range,
          TimeRange.bucket_spec(initial_range)
        )
      )
      |> assign(:generation_device_count, 0)
      |> assign(:inspected_chart, nil)
      |> assign(:inspector_tab, "variables")
      |> assign(:has_loaded?, false)
      |> assign(:subscribed?, false)
      |> assign(:refresh_timer_ref, nil)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tz = socket.assigns.timezone

    {time_range, had_canonical_param?} =
      TimeRange.from_params(params,
        default_preset: @default_preset,
        timezone: tz,
        today_full_day?: true
      )

    range_changed? = time_range_changed?(socket.assigns.time_range, time_range)
    should_load? = not socket.assigns.has_loaded? or range_changed?

    next_previous_preset =
      if time_range.mode == :preset and is_binary(time_range.preset) do
        time_range.preset
      else
        socket.assigns.previous_preset
      end

    needs_url_sync? = connected?(socket) and not had_canonical_param?

    socket =
      socket
      |> assign(:time_range, time_range)
      |> assign(:previous_preset, next_previous_preset)
      |> assign(:range_picker_open, false)
      |> assign(:range_error, nil)
      |> assign(:range_form, range_form_for(time_range))
      |> assign(:page_title, page_title_for(time_range))
      |> maybe_load_overview(should_load?)
      |> sync_live_subscription()
      |> maybe_sync_url(time_range, needs_url_sync?)

    {:noreply, socket}
  end

  @impl true
  def handle_event("set_timezone", %{"tz" => raw_tz}, socket) do
    next_tz = TimeRange.normalize_timezone(raw_tz)

    if next_tz != socket.assigns.timezone do
      next_range = rebuild_range_for_timezone(socket.assigns.time_range, next_tz)

      {:noreply,
       socket
       |> assign(:timezone, next_tz)
       |> assign(:time_range, next_range)
       |> assign(:range_form, range_form_for(next_range))
       |> load_overview()
       |> sync_live_subscription()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("select_range_preset", %{"range" => preset}, socket) do
    next_range = TimeRange.build_preset(preset, socket.assigns.timezone, DateTime.utc_now(), true)

    {:noreply,
     socket
     |> assign(:range_picker_open, false)
     |> assign(:range_error, nil)
     |> push_patch(to: overview_path(next_range))}
  end

  def handle_event("select_range", %{"from" => from_str, "to" => to_str}, socket) do
    case TimeRange.parse_iso_pair(from_str, to_str) do
      {:ok, from_utc, to_utc} ->
        custom_range = TimeRange.build_custom(from_utc, to_utc, socket.assigns.timezone)
        {:noreply, push_patch(socket, to: overview_path(custom_range))}

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("reset_range", _params, socket) do
    preset = socket.assigns.previous_preset || @default_preset
    next_range = TimeRange.build_preset(preset, socket.assigns.timezone, DateTime.utc_now(), true)

    {:noreply,
     socket
     |> assign(:range_picker_open, false)
     |> assign(:range_error, nil)
     |> push_patch(to: overview_path(next_range))}
  end

  def handle_event("shift_range", %{"dir" => dir}, socket) when dir in ["prev", "next"] do
    direction = if dir == "prev", do: :prev, else: :next
    next_range = TimeRange.shift(socket.assigns.time_range, direction, today_full_day?: true)

    {:noreply,
     socket
     |> assign(:range_picker_open, false)
     |> assign(:range_error, nil)
     |> push_patch(to: overview_path(next_range))}
  end

  def handle_event("toggle_range_picker", _params, socket) do
    next_open = not socket.assigns.range_picker_open

    socket =
      if next_open do
        socket
        |> assign(:inspected_chart, nil)
        |> assign(:range_error, nil)
        |> assign(:range_form, range_form_for(socket.assigns.time_range))
        |> assign(:range_picker_open, true)
      else
        socket
        |> assign(:range_picker_open, false)
        |> assign(:range_error, nil)
      end

    {:noreply, socket}
  end

  def handle_event("open_chart_inspector", %{"chart" => chart_id}, socket) do
    if socket.assigns.inspected_chart == chart_id do
      {:noreply, assign(socket, :inspected_chart, nil)}
    else
      {:noreply,
       socket
       |> assign(:range_picker_open, false)
       |> assign(:inspected_chart, chart_id)
       |> assign(:inspector_tab, "variables")}
    end
  end

  def handle_event("close_chart_inspector", _params, socket) do
    {:noreply, assign(socket, :inspected_chart, nil)}
  end

  def handle_event("select_inspector_tab", %{"tab" => tab}, socket)
      when tab in ["variables", "samples"] do
    {:noreply, assign(socket, :inspector_tab, tab)}
  end

  def handle_event("select_inspector_tab", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("close_range_picker", _params, socket) do
    {:noreply,
     socket
     |> assign(:range_picker_open, false)
     |> assign(:range_error, nil)}
  end

  def handle_event("apply_custom_range", %{"range" => params}, socket) do
    from_str = Map.get(params, "from", "")
    to_str = Map.get(params, "to", "")

    case TimeRange.parse_local_range(from_str, to_str, socket.assigns.timezone) do
      {:ok, from_utc, to_utc} ->
        custom_range = TimeRange.build_custom(from_utc, to_utc, socket.assigns.timezone)

        {:noreply,
         socket
         |> assign(:range_picker_open, false)
         |> assign(:range_error, nil)
         |> push_patch(to: overview_path(custom_range))}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:range_form, to_form(%{"from" => from_str, "to" => to_str}, as: :range))
         |> assign(:range_error, translate_range_error(reason))
         |> assign(:range_picker_open, true)}
    end
  end

  @impl true
  def handle_info({:new_reading, %Reading{}}, socket) do
    if socket.assigns.is_live? do
      {:noreply, schedule_debounced_refresh(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:settings_updated, %Settings{} = updated}, socket) do
    voltage_changed? =
      updated.inactive_phase_voltage_v != socket.assigns.settings.inactive_phase_voltage_v

    socket = assign(socket, :settings, updated)

    if voltage_changed? and socket.assigns.has_loaded? do
      socket =
        if socket.assigns.is_live? do
          assign(socket, :time_range, refresh_live_range(socket.assigns.time_range))
        else
          socket
        end

      {:noreply, load_overview(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:device_updated, _device}, socket) do
    if socket.assigns.has_loaded? do
      {:noreply, load_overview(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:flush_live_refresh, socket) do
    socket = assign(socket, :refresh_timer_ref, nil)

    if socket.assigns.is_live? do
      fresh_range = refresh_live_range(socket.assigns.time_range)

      {:noreply,
       socket
       |> assign(:time_range, fresh_range)
       |> load_overview()}
    else
      {:noreply, socket}
    end
  end

  defp maybe_load_overview(socket, false), do: socket
  defp maybe_load_overview(socket, true), do: load_overview(socket)

  defp load_overview(socket) do
    overview =
      Energy.range_overview(socket.assigns.time_range,
        inactive_voltage_v: socket.assigns.settings.inactive_phase_voltage_v
      )

    fleet_total_count = Energy.count_devices("")

    socket =
      socket
      |> assign(:timezone, overview.timezone)
      |> assign(:viewing_today?, overview.viewing_today?)
      |> assign(:is_live?, overview.is_live?)
      |> assign(:bucket_spec, overview.bucket_spec)
      |> assign(:energy_granularity, overview.energy_granularity)
      |> assign(:fleet_total_count, fleet_total_count)
      |> assign(:excluded_active_count, Map.get(overview, :excluded_active_count, 0))
      |> assign(:devices, overview.devices)
      |> assign(:last_reading_at, overview.last_reading_at)
      |> assign(:power_chart, overview.power_chart)
      |> assign(:energy_chart, overview.energy_chart)
      |> assign(:consumption_chart, overview.consumption_chart)
      |> assign(:gen_vs_con_chart, overview.gen_vs_con_chart)
      |> assign(:generation_power_chart, overview.generation_power_chart)
      |> assign(:generation_device_count, overview.generation_device_count)
      |> assign(:has_loaded?, true)

    if connected?(socket) do
      push_event(socket, "overview:update", %{
        power_chart: overview.power_chart,
        energy_chart: overview.energy_chart,
        hourly_chart: overview.energy_chart,
        consumption_chart: overview.consumption_chart,
        gen_vs_con_chart: overview.gen_vs_con_chart,
        generation_power_chart: overview.generation_power_chart
      })
    else
      socket
    end
  end

  defp sync_live_subscription(socket) do
    cond do
      not connected?(socket) ->
        socket

      socket.assigns.is_live? and not socket.assigns.subscribed? ->
        :ok = Energy.subscribe_readings()
        assign(socket, :subscribed?, true)

      not socket.assigns.is_live? and socket.assigns.subscribed? ->
        :ok = Energy.unsubscribe_readings()

        socket
        |> cancel_refresh_timer()
        |> assign(:subscribed?, false)

      true ->
        socket
    end
  end

  defp schedule_debounced_refresh(%{assigns: %{refresh_timer_ref: ref}} = socket)
       when is_reference(ref) do
    socket
  end

  defp schedule_debounced_refresh(socket) do
    delay = Application.get_env(:trivoltex, :overview_live_debounce_ms, @default_live_debounce_ms)
    ref = Process.send_after(self(), :flush_live_refresh, delay)
    assign(socket, :refresh_timer_ref, ref)
  end

  defp cancel_refresh_timer(%{assigns: %{refresh_timer_ref: ref}} = socket)
       when is_reference(ref) do
    Process.cancel_timer(ref)
    assign(socket, :refresh_timer_ref, nil)
  end

  defp cancel_refresh_timer(socket), do: socket

  defp maybe_sync_url(socket, time_range, true) do
    push_patch(socket, to: overview_path(time_range), replace: true)
  end

  defp maybe_sync_url(socket, _time_range, false), do: socket

  defp overview_path(%TimeRange{} = time_range) do
    ~p"/?#{TimeRange.to_query_params(time_range)}"
  end

  defp overview_export_path(%TimeRange{} = time_range) do
    ~p"/exports/readings.csv?#{CsvExport.query_params(time_range, scope: :overview)}"
  end

  defp overview_inspected_spec(%{inspected_chart: nil}), do: nil

  defp overview_inspected_spec(assigns) do
    meters =
      Enum.map(assigns.devices, fn dev ->
        %{name: dev.name, ref: dev.ref}
      end)

    bucket_label = translate_bucket_label(assigns.bucket_spec.label)
    range_label = assigns.time_range.range_label

    case assigns.inspected_chart do
      "overview-consumption-chart" ->
        build_consumption_spec(
          "overview-consumption-chart",
          assigns.consumption_chart,
          bucket_label: bucket_label,
          range_label: range_label,
          meters: meters
        )

      "overview-gen-vs-con-chart" ->
        build_gen_vs_con_spec(
          "overview-gen-vs-con-chart",
          assigns.gen_vs_con_chart,
          range_label: range_label,
          meters: meters
        )

      "overview-generation-power-chart" ->
        build_generation_power_spec(
          "overview-generation-power-chart",
          assigns.generation_power_chart,
          bucket_label: bucket_label,
          range_label: range_label,
          meters: Enum.filter(assigns.devices, &(&1.mode in [:bidirectional, :generation]))
        )

      "daily-power-chart" ->
        build_daily_power_spec(
          "daily-power-chart",
          assigns.power_chart,
          bucket_label: bucket_label,
          range_label: range_label
        )

      _ ->
        nil
    end
  end

  defp time_range_changed?(%TimeRange{mode: :preset} = prev, %TimeRange{mode: :preset} = next) do
    prev.preset != next.preset or prev.timezone != next.timezone
  end

  defp time_range_changed?(%TimeRange{} = prev, %TimeRange{} = next) do
    prev.mode != next.mode or
      prev.preset != next.preset or
      prev.date != next.date or
      prev.from_utc != next.from_utc or
      prev.to_utc != next.to_utc or
      prev.timezone != next.timezone
  end

  defp rebuild_range_for_timezone(%TimeRange{mode: :preset, preset: preset}, tz) do
    TimeRange.build_preset(preset, tz, DateTime.utc_now(), true)
  end

  defp rebuild_range_for_timezone(%TimeRange{mode: :date, date: date}, tz) do
    TimeRange.build_date(date, tz, DateTime.utc_now(), true)
  end

  defp rebuild_range_for_timezone(%TimeRange{mode: :custom, from_utc: f, to_utc: t}, tz) do
    TimeRange.build_custom(f, t, tz)
  end

  defp refresh_live_range(%TimeRange{mode: :preset, preset: preset, timezone: tz}) do
    TimeRange.build_preset(preset, tz, DateTime.utc_now(), true)
  end

  defp refresh_live_range(%TimeRange{mode: :date, date: date, timezone: tz}) do
    TimeRange.build_date(date, tz, DateTime.utc_now(), true)
  end

  defp refresh_live_range(range), do: range

  defp range_form_for(%TimeRange{} = tr) do
    to_form(%{"from" => tr.local_from_str, "to" => tr.local_to_str}, as: :range)
  end

  defp page_title_for(%TimeRange{mode: :date, date: %Date{} = date}) do
    gettext("%{date} · Daily Overview", date: Date.to_iso8601(date))
  end

  defp page_title_for(%TimeRange{pinned?: true, range_label: label}) do
    gettext("%{range} · Overview", range: label)
  end

  defp page_title_for(%TimeRange{preset: "today"}) do
    gettext("Daily Overview")
  end

  defp page_title_for(%TimeRange{preset: preset}) do
    gettext("%{preset} · Overview", preset: translate_preset_label(preset))
  end

  defp empty_power_chart(%TimeRange{} = tr) do
    spec = TimeRange.bucket_spec(tr)

    %{
      from_ms: DateTime.to_unix(tr.from_utc, :millisecond),
      to_ms: DateTime.to_unix(tr.to_utc, :millisecond),
      timezone: tr.timezone,
      is_live: not tr.pinned?,
      viewing_today: tr.preset == "today" and not tr.pinned?,
      bucket_mode: Atom.to_string(spec.mode),
      bucket_seconds: spec.bucket_seconds,
      bucket_label: spec.label,
      series: []
    }
  end

  defp empty_energy_chart(%TimeRange{} = tr) do
    %{
      from_ms: DateTime.to_unix(tr.from_utc, :millisecond),
      to_ms: DateTime.to_unix(tr.to_utc, :millisecond),
      timezone: tr.timezone,
      is_live: not tr.pinned?,
      granularity: Atom.to_string(TimeRange.energy_granularity(tr)),
      slots: [],
      series: []
    }
  end

  defp summary_card_count(devices) do
    Enum.reduce(devices, 0, fn dev, acc ->
      acc + if(dev.mode == :bidirectional, do: 3, else: 1)
    end)
  end

  defp summary_grid_classes(devices) do
    case summary_card_count(devices) do
      1 -> "grid grid-cols-1 gap-3 sm:max-w-md"
      2 -> "grid grid-cols-1 gap-3 sm:grid-cols-2"
      3 -> "grid grid-cols-1 gap-3 sm:grid-cols-3"
      4 -> "grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-4"
      5 -> "grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-5"
      6 -> "grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-3"
      _ -> "grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_nav={:overview} wide={true}>
      <div class="space-y-5">
        <%!-- Sticky Unified Time Range & Live Status Control Bar --%>
        <div class="md:sticky md:top-14 md:z-30 -mx-2 bg-[var(--tv-canvas)] px-2 md:-mt-2.5 md:pt-2.5 pb-1">
          <section
            id="overview-control-bar"
            aria-label={gettext("Time range navigation and overview status")}
            class="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] px-4 py-3"
          >
            <div class="flex min-w-0 flex-wrap items-center gap-2.5 sm:gap-3">
              <.time_range_bar
                id="overview-time-range"
                time_range={@time_range}
                presets={@presets}
                picker_open={@range_picker_open}
                range_form={@range_form}
                range_error={@range_error}
              />

              <%!-- Active Meter Count & Timezone Context --%>
              <div class="hidden items-center gap-2 text-xs text-[var(--tv-ink-muted)] xl:flex">
                <span
                  id="overview-active-meters-count"
                  class="tv-tabular font-medium text-[var(--tv-ink-secondary)]"
                >
                  {ngettext(
                    "%{count} active meter",
                    "%{count} active meters",
                    length(@devices),
                    count: length(@devices)
                  )}
                </span>
                <span aria-hidden="true">·</span>
                <span id="overview-timezone-label" class="tv-mono text-[11px]">
                  {@timezone}
                </span>
              </div>
            </div>

            <%!-- Right Side: CSV Export, Live / Pinned Status & Last Reading Timestamp --%>
            <div class="flex flex-wrap items-center gap-2.5 text-xs">
              <a
                :if={@devices != []}
                id="overview-export-csv-btn"
                href={overview_export_path(@time_range)}
                download
                title={gettext("Download raw readings for this period as CSV")}
                class="inline-flex cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-2.5 py-1.5 text-xs font-medium text-[var(--tv-ink-secondary)] transition-colors duration-150 hover:border-[var(--tv-border-strong)] hover:bg-[var(--tv-surface-hover)] hover:text-[var(--tv-ink)]"
              >
                <.icon name="hero-arrow-down-tray-micro" class="size-3.5 shrink-0" />
                <span>{gettext("Export CSV")}</span>
              </a>

              <div
                id="overview-live-status"
                class="flex flex-wrap items-center gap-2.5 sm:border-l sm:border-[var(--tv-border)] sm:pl-3"
              >
                <%= if @is_live? do %>
                  <span
                    id="overview-live-badge"
                    class={[
                      "inline-flex items-center gap-1.5 rounded border px-2 py-1 text-[11px] font-semibold tracking-wide",
                      if(@last_reading_at,
                        do: "border-[var(--tv-ok-border)] bg-[var(--tv-ok-soft)] text-[var(--tv-ok)]",
                        else:
                          "border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] text-[var(--tv-ink-muted)]"
                      )
                    ]}
                  >
                    <span class={[
                      "size-1.5 rounded-full",
                      if(@last_reading_at,
                        do: "tv-live-dot bg-[var(--tv-ok)]",
                        else: "bg-[var(--tv-ink-muted)]"
                      )
                    ]} />
                    <span>{if(@last_reading_at, do: gettext("LIVE"), else: gettext("STANDBY"))}</span>
                  </span>

                  <%= if @last_reading_at do %>
                    <time
                      id="overview-last-reading"
                      phx-hook="LocalTime"
                      data-unix-ms={DateTime.to_unix(@last_reading_at, :millisecond)}
                      datetime={DateTime.to_iso8601(@last_reading_at)}
                      class="tv-mono text-[var(--tv-ink-secondary)]"
                    >
                      {Telemetry.format_timestamp(@last_reading_at)}
                    </time>
                  <% else %>
                    <span id="overview-last-reading" class="tv-mono text-[var(--tv-ink-muted)]">
                      {gettext("Awaiting readings")}
                    </span>
                  <% end %>
                <% else %>
                  <span
                    id="overview-historical-badge"
                    class="inline-flex items-center gap-1.5 rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-2 py-1 text-[11px] font-semibold tracking-wide text-[var(--tv-ink-secondary)]"
                  >
                    <.icon
                      name="hero-calendar-days-micro"
                      class="size-3.5 text-[var(--tv-ink-muted)]"
                    />
                    <span>{gettext("HISTORICAL")}</span>
                  </span>
                  <span class="tv-mono hidden text-[var(--tv-ink-muted)] 2xl:inline">
                    {gettext("Live updates paused")}
                  </span>
                <% end %>
              </div>
            </div>
          </section>
        </div>

        <%= cond do %>
          <% @fleet_total_count == 0 -> %>
            <.empty_fleet_state />
          <% @devices == [] -> %>
            <.empty_range_state
              time_range={@time_range}
              is_live?={@is_live?}
              excluded_active_count={@excluded_active_count}
            />
          <% true -> %>
            <h1 class="sr-only">{gettext("Energy Overview")}</h1>
            <%!-- Energy Summary Strip (Per-Meter Wiring-Agnostic Cards) --%>
            <section
              id="daily-summary-strip"
              aria-label={gettext("Energy summary by meter")}
              class={summary_grid_classes(@devices)}
            >
              <%= for dev <- @devices do %>
                <%= cond do %>
                  <% dev.mode == :bidirectional -> %>
                    <%!-- 1. Grid Export / Injection (Δ ept_g) --%>
                    <article
                      id={"summary-card-export-#{dev.id}"}
                      class="flex flex-col justify-between rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4"
                    >
                      <div class="flex items-start justify-between gap-2">
                        <div class="min-w-0">
                          <h2 class="text-xs font-semibold text-[var(--tv-ink-secondary)]">
                            {if(@viewing_today?,
                              do: gettext("Exported Today"),
                              else: gettext("Grid Export")
                            )}
                          </h2>
                          <p class="mt-0.5 truncate text-xs text-[var(--tv-ink-muted)]">
                            {dev.name}
                          </p>
                        </div>
                        <span class="inline-flex shrink-0 items-center gap-1 rounded border border-[var(--tv-export-border)] bg-[var(--tv-export-soft)] px-1.5 py-0.5 text-[11px] font-semibold text-[var(--tv-export)]">
                          <.icon name="hero-arrow-up-right-micro" class="size-3" />
                          <span>{gettext("Grid Export")}</span>
                        </span>
                      </div>

                      <div class="mt-4 flex items-baseline gap-1.5">
                        <span class="tv-mono text-2xl font-semibold tracking-[-0.02em] text-[var(--tv-export)] sm:text-[1.75rem] leading-none">
                          {Telemetry.format_number(dev.summary.exported_kwh, 2)}
                        </span>
                        <span class="tv-mono text-xs font-medium text-[var(--tv-ink-secondary)]">
                          kWh
                        </span>
                      </div>
                      <p
                        :if={is_number(dev.summary.exported_kwh)}
                        id={"summary-card-export-cost-#{dev.id}"}
                        class="tv-mono mt-1.5 text-xs text-[var(--tv-ink-secondary)]"
                      >
                        {gettext("Estimated cost %{amount}",
                          amount:
                            Settings.format_currency(
                              Settings.estimate_cost(
                                dev.summary.exported_kwh,
                                Settings.effective_export_rate(@settings)
                              ),
                              @settings
                            )
                        )}
                      </p>

                      <div class="mt-3 flex items-center justify-between border-t border-[var(--tv-border)] pt-2.5 text-[11px] text-[var(--tv-ink-muted)]">
                        <span class="tv-mono">Δ ept_g</span>
                        <span class="tv-mono truncate">{dev.ref}</span>
                      </div>
                    </article>

                    <%!-- 2. Grid Import (Δ ept_c) --%>
                    <article
                      id={"summary-card-import-#{dev.id}"}
                      class="flex flex-col justify-between rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4"
                    >
                      <div class="flex items-start justify-between gap-2">
                        <div class="min-w-0">
                          <h2 class="text-xs font-semibold text-[var(--tv-ink-secondary)]">
                            {if(@viewing_today?,
                              do: gettext("Imported Today"),
                              else: gettext("Grid Import")
                            )}
                          </h2>
                          <p class="mt-0.5 truncate text-xs text-[var(--tv-ink-muted)]">
                            {dev.name}
                          </p>
                        </div>
                        <span class="inline-flex shrink-0 items-center gap-1 rounded border border-[var(--tv-warn-border)] bg-[var(--tv-warn-soft)] px-1.5 py-0.5 text-[11px] font-semibold text-[var(--tv-warn)]">
                          <.icon name="hero-arrow-down-left-micro" class="size-3" />
                          <span>{gettext("Grid Import")}</span>
                        </span>
                      </div>

                      <div class="mt-4 flex items-baseline gap-1.5">
                        <span class="tv-mono text-2xl font-semibold tracking-[-0.02em] text-[var(--tv-warn)] sm:text-[1.75rem] leading-none">
                          {Telemetry.format_number(dev.summary.imported_kwh, 2)}
                        </span>
                        <span class="tv-mono text-xs font-medium text-[var(--tv-ink-secondary)]">
                          kWh
                        </span>
                      </div>
                      <p
                        :if={is_number(dev.summary.imported_kwh)}
                        id={"summary-card-import-cost-#{dev.id}"}
                        class="tv-mono mt-1.5 text-xs text-[var(--tv-ink-secondary)]"
                      >
                        {gettext("Estimated cost %{amount}",
                          amount:
                            Settings.format_currency(
                              Settings.estimate_cost(
                                dev.summary.imported_kwh,
                                @settings.import_rate
                              ),
                              @settings
                            )
                        )}
                      </p>

                      <div class="mt-3 flex items-center justify-between border-t border-[var(--tv-border)] pt-2.5 text-[11px] text-[var(--tv-ink-muted)]">
                        <span class="tv-mono">Δ ept_c</span>
                        <span class="tv-mono truncate">{dev.ref}</span>
                      </div>
                    </article>

                    <%!-- 3. Net Grid Balance (Δ ept_g − Δ ept_c) --%>
                    <article
                      id={"summary-card-net-#{dev.id}"}
                      class="flex flex-col justify-between rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4"
                    >
                      <div class="flex items-start justify-between gap-2">
                        <div class="min-w-0">
                          <h2 class="text-xs font-semibold text-[var(--tv-ink-secondary)]">
                            {gettext("Net Grid Balance")}
                          </h2>
                          <p class="mt-0.5 truncate text-xs text-[var(--tv-ink-muted)]">
                            {dev.name}
                          </p>
                        </div>
                        <.net_balance_badge direction={dev.summary.net_direction} />
                      </div>

                      <div class="mt-4 flex items-baseline gap-1.5">
                        <span class={[
                          "tv-mono text-2xl font-semibold tracking-[-0.02em] sm:text-[1.75rem] leading-none",
                          case dev.summary.net_direction do
                            :export -> "text-[var(--tv-export)]"
                            :import -> "text-[var(--tv-warn)]"
                            _ -> "text-[var(--tv-ink)]"
                          end
                        ]}>
                          {Telemetry.format_number(dev.summary.net_magnitude_kwh, 2)}
                        </span>
                        <span class="tv-mono text-xs font-medium text-[var(--tv-ink-secondary)]">
                          kWh
                        </span>
                      </div>
                      <p
                        :if={
                          is_number(dev.summary.exported_kwh) and is_number(dev.summary.imported_kwh)
                        }
                        id={"summary-card-net-cost-#{dev.id}"}
                        class="tv-mono mt-1.5 text-xs text-[var(--tv-ink-secondary)]"
                      >
                        <% exp_cost =
                          Settings.estimate_cost(
                            dev.summary.exported_kwh,
                            Settings.effective_export_rate(@settings)
                          ) %>
                        <% imp_cost =
                          Settings.estimate_cost(
                            dev.summary.imported_kwh,
                            @settings.import_rate
                          ) %>
                        {gettext("Estimated cost %{amount}",
                          amount: Settings.format_currency(abs(exp_cost - imp_cost), @settings)
                        )}
                      </p>

                      <div class="mt-3 flex items-center justify-between border-t border-[var(--tv-border)] pt-2.5 text-[11px] text-[var(--tv-ink-muted)]">
                        <span class="tv-mono">Δ ept_g − Δ ept_c</span>
                        <span class="tv-mono truncate">{dev.ref}</span>
                      </div>
                    </article>
                  <% dev.mode == :generation -> %>
                    <%!-- Dedicated Generation Meter Card (Δ ept_g / Δ ept) --%>
                    <article
                      id={"summary-card-generated-#{dev.id}"}
                      class="flex flex-col justify-between rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4"
                    >
                      <div class="flex items-start justify-between gap-2">
                        <div class="min-w-0">
                          <h2 class="text-xs font-semibold text-[var(--tv-ink-secondary)]">
                            {if(@viewing_today?,
                              do: gettext("Generated Today"),
                              else: gettext("PV Generation")
                            )}
                          </h2>
                          <p class="mt-0.5 truncate text-xs text-[var(--tv-ink-muted)]">
                            {dev.name}
                          </p>
                        </div>
                        <span class="inline-flex shrink-0 items-center gap-1 rounded border border-[var(--tv-export-border)] bg-[var(--tv-export-soft)] px-1.5 py-0.5 text-[11px] font-semibold text-[var(--tv-export)]">
                          <.icon name="hero-sun-micro" class="size-3" />
                          <span>{gettext("Generation")}</span>
                        </span>
                      </div>

                      <div class="mt-4 flex items-baseline gap-1.5">
                        <span class="tv-mono text-2xl font-semibold tracking-[-0.02em] text-[var(--tv-export)] sm:text-[1.75rem] leading-none">
                          {Telemetry.format_number(dev.summary.generated_kwh, 2)}
                        </span>
                        <span class="tv-mono text-xs font-medium text-[var(--tv-ink-secondary)]">
                          kWh
                        </span>
                      </div>
                      <p
                        :if={is_number(dev.summary.generated_kwh)}
                        id={"summary-card-generated-cost-#{dev.id}"}
                        class="tv-mono mt-1.5 text-xs text-[var(--tv-ink-secondary)]"
                      >
                        {gettext("Estimated cost %{amount}",
                          amount:
                            Settings.format_currency(
                              Settings.estimate_cost(
                                dev.summary.generated_kwh,
                                @settings.export_rate
                              ),
                              @settings
                            )
                        )}
                      </p>

                      <div class="mt-3 flex items-center justify-between border-t border-[var(--tv-border)] pt-2.5 text-[11px] text-[var(--tv-ink-muted)]">
                        <span class="tv-mono">Δ ept_g</span>
                        <span class="tv-mono truncate">{dev.ref}</span>
                      </div>
                    </article>
                  <% true -> %>
                    <%!-- Unidirectional / Load Meter Card (Δ ept) --%>
                    <article
                      id={"summary-card-consumed-#{dev.id}"}
                      class="flex flex-col justify-between rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4"
                    >
                      <div class="flex items-start justify-between gap-2">
                        <div class="min-w-0">
                          <h2 class="flex items-center gap-2 text-xs font-semibold text-[var(--tv-ink-secondary)]">
                            <span
                              class="size-2 shrink-0 rounded-full"
                              style={"background-color: var(#{dev.accent.css_var})"}
                            />
                            <span class="truncate">
                              {if(@viewing_today?,
                                do: gettext("%{name} Today", name: dev.name),
                                else: dev.name
                              )}
                            </span>
                          </h2>
                          <p class="mt-0.5 truncate text-xs text-[var(--tv-ink-muted)]">
                            {if(Map.get(dev, :parent_device_name),
                              do: gettext("Submeter of %{parent}", parent: dev.parent_device_name),
                              else: gettext("Load meter · Consumed")
                            )}
                          </p>
                        </div>
                        <span
                          class="inline-flex shrink-0 items-center rounded border px-1.5 py-0.5 text-[11px] font-semibold"
                          style={"border-color: color-mix(in srgb, var(#{dev.accent.css_var}) 35%, transparent); background-color: color-mix(in srgb, var(#{dev.accent.css_var}) 12%, transparent); color: var(#{dev.accent.css_var})"}
                        >
                          {gettext("Consumed")}
                        </span>
                      </div>

                      <div class="mt-4 flex items-baseline gap-1.5">
                        <span
                          class="tv-mono text-2xl font-semibold tracking-[-0.02em] sm:text-[1.75rem] leading-none"
                          style={"color: var(#{dev.accent.css_var})"}
                        >
                          {Telemetry.format_number(dev.summary.consumed_kwh, 2)}
                        </span>
                        <span class="tv-mono text-xs font-medium text-[var(--tv-ink-secondary)]">
                          kWh
                        </span>
                      </div>
                      <p
                        :if={is_number(dev.summary.consumed_kwh)}
                        id={"summary-card-consumed-cost-#{dev.id}"}
                        class="tv-mono mt-1.5 text-xs text-[var(--tv-ink-secondary)]"
                      >
                        {gettext("Estimated cost %{amount}",
                          amount:
                            Settings.format_currency(
                              Settings.estimate_cost(
                                dev.summary.consumed_kwh,
                                @settings.import_rate
                              ),
                              @settings
                            )
                        )}
                      </p>

                      <div class="mt-3 flex items-center justify-between border-t border-[var(--tv-border)] pt-2.5 text-[11px] text-[var(--tv-ink-muted)]">
                        <span class="tv-mono">Δ ept</span>
                        <span class="tv-mono truncate">{dev.ref}</span>
                      </div>
                    </article>
                <% end %>
              <% end %>
            </section>

            <%!-- Gráfico 1: Consumo Total e Consumo por Fase (reusable non-bar line chart) --%>
            <.consumption_phase_chart
              id="overview-consumption-chart"
              payload={@consumption_chart}
              bucket_label={translate_bucket_label(@bucket_spec.label)}
              range_label={@time_range.range_label}
              sync_group="overview"
              inspected_chart={@inspected_chart}
            />

            <%!-- Gráfico 2 (Geração vs. Consumo) & Gráfico 3 (Geração: Potência Ativa e Reativa) --%>
            <div class={[
              "grid grid-cols-1 gap-5",
              @generation_device_count > 0 && "xl:grid-cols-2"
            ]}>
              <.generation_vs_consumption_chart
                id="overview-gen-vs-con-chart"
                payload={@gen_vs_con_chart}
                range_label={@time_range.range_label}
                sync_group="overview"
                inspected_chart={@inspected_chart}
              />

              <.generation_power_chart
                :if={@generation_device_count > 0}
                id="overview-generation-power-chart"
                payload={@generation_power_chart}
                bucket_label={translate_bucket_label(@bucket_spec.label)}
                range_label={@time_range.range_label}
                device_count={@generation_device_count}
                sync_group="overview"
                inspected_chart={@inspected_chart}
              />
            </div>

            <%!-- Primary Chart: Power Distribution Curve with Adaptive Bucketing --%>
            <section
              id="daily-power-panel"
              aria-label={gettext("Power distribution curve")}
              class="rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4 sm:p-5"
            >
              <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
                <div class="flex flex-wrap items-center gap-2">
                  <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                    {gettext("Power Distribution")}
                  </h2>
                  <span
                    id="overview-power-bucket-badge"
                    class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-secondary)]"
                  >
                    {translate_bucket_label(@bucket_spec.label)}
                  </span>
                </div>
                <div class="flex items-center gap-2 text-xs text-[var(--tv-ink-muted)]">
                  <span class="tv-mono hidden sm:inline">{@time_range.range_label}</span>
                  <span aria-hidden="true" class="hidden sm:inline">·</span>
                  <span class="tv-mono">W / kW</span>
                  <.chart_inspect_button
                    chart_id="daily-power-chart"
                    active={@inspected_chart == "daily-power-chart"}
                  />
                </div>
              </div>

              <div
                id="daily-power-chart"
                phx-hook="DailyPowerChart"
                phx-update="ignore"
                data-initial-payload={Jason.encode!(@power_chart)}
                data-i18n={Jason.encode!(overview_chart_i18n())}
              />
            </section>
        <% end %>

        <.chart_inspector_drawer
          spec={overview_inspected_spec(assigns)}
          tab={@inspector_tab}
          timezone={@timezone}
          export_csv_path={if(@devices != [], do: overview_export_path(@time_range), else: nil)}
        />
      </div>
    </Layouts.app>
    """
  end

  defp net_balance_badge(assigns) do
    ~H"""
    <%= case @direction do %>
      <% :export -> %>
        <span class="inline-flex shrink-0 items-center gap-1 rounded border border-[var(--tv-export-border)] bg-[var(--tv-export-soft)] px-1.5 py-0.5 text-[11px] font-semibold text-[var(--tv-export)]">
          <.icon name="hero-arrow-up-right-micro" class="size-3" />
          <span>{gettext("Net Export")}</span>
        </span>
      <% :import -> %>
        <span class="inline-flex shrink-0 items-center gap-1 rounded border border-[var(--tv-warn-border)] bg-[var(--tv-warn-soft)] px-1.5 py-0.5 text-[11px] font-semibold text-[var(--tv-warn)]">
          <.icon name="hero-arrow-down-left-micro" class="size-3" />
          <span>{gettext("Net Import")}</span>
        </span>
      <% :balanced -> %>
        <span class="inline-flex shrink-0 items-center rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] font-medium text-[var(--tv-ink-secondary)]">
          {gettext("Balanced")}
        </span>
      <% _ -> %>
        <span class="inline-flex shrink-0 items-center rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] font-medium text-[var(--tv-ink-muted)]">
          —
        </span>
    <% end %>
    """
  end

  defp empty_fleet_state(assigns) do
    ~H"""
    <section
      id="overview-empty-fleet"
      class="rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] px-6 py-12 text-center"
    >
      <div class="mx-auto max-w-md">
        <div class="mx-auto flex size-10 items-center justify-center rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] text-[var(--tv-ink-secondary)]">
          <.icon name="hero-cpu-chip" class="size-5" />
        </div>
        <h1 class="mt-4 text-base font-semibold text-[var(--tv-ink)]">
          {gettext("No energy meters registered")}
        </h1>
        <p class="mt-1.5 text-sm text-[var(--tv-ink-secondary)]">
          {gettext(
            "Register your meters to compare daily grid export, grid import, and load distribution side by side."
          )}
        </p>
        <div class="mt-5">
          <.button variant="primary" navigate={~p"/devices/new"}>
            <.icon name="hero-plus-micro" class="size-4" /> {gettext("Register Device")}
          </.button>
        </div>
      </div>
    </section>
    """
  end

  defp empty_range_state(assigns) do
    assigns = assign_new(assigns, :excluded_active_count, fn -> 0 end)

    ~H"""
    <section
      id="overview-empty-day"
      class="rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] px-6 py-12 text-center"
    >
      <div class="mx-auto max-w-md">
        <div class="mx-auto flex size-10 items-center justify-center rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] text-[var(--tv-ink-secondary)]">
          <.icon name="hero-chart-bar-square" class="size-5" />
        </div>
        <h1 class="mt-4 text-base font-semibold text-[var(--tv-ink)]">
          {if(@excluded_active_count > 0,
            do: gettext("All active meters are excluded from Overview"),
            else: gettext("No readings recorded in this time range")
          )}
        </h1>
        <p class="mt-1.5 text-sm text-[var(--tv-ink-secondary)]">
          <%= cond do %>
            <% @excluded_active_count > 0 -> %>
              {ngettext(
                "%{count} active meter reported in this range but is marked as excluded from Overview. Update its settings in Devices or inspect it in Telemetry.",
                "%{count} active meters reported in this range but are marked as excluded from Overview. Update their settings in Devices or inspect them in Telemetry.",
                @excluded_active_count,
                count: @excluded_active_count
              )}
            <% @is_live? -> %>
              {gettext(
                "Subscribed to live meter readings (%{range}, %{tz}). Summary cards and trend charts will appear automatically as meters report.",
                range: @time_range.range_label,
                tz: @time_range.timezone
              )}
            <% true -> %>
              {gettext(
                "No meters pushed telemetry during %{range} (%{tz}). Select another preset or return to live.",
                range: @time_range.range_label,
                tz: @time_range.timezone
              )}
          <% end %>
        </p>
        <div class="mt-5 flex flex-wrap items-center justify-center gap-2.5">
          <.button :if={@excluded_active_count > 0} variant="primary" navigate={~p"/devices"}>
            {gettext("Manage Devices")}
          </.button>
          <button
            :if={@time_range.pinned?}
            type="button"
            id="empty-day-today-btn"
            phx-click="reset_range"
            class="inline-flex cursor-pointer items-center gap-1.5 rounded-md bg-[var(--tv-accent)] px-3.5 py-2 text-xs font-semibold text-white transition-colors hover:bg-[var(--tv-accent-hover)]"
          >
            <.icon name="hero-arrow-uturn-left-micro" class="size-3.5" />
            <span>{gettext("Back to Live")}</span>
          </button>
          <button
            :if={@time_range.preset != "7d"}
            type="button"
            id="empty-day-7d-btn"
            phx-click="select_range_preset"
            phx-value-range="7d"
            class="inline-flex cursor-pointer items-center gap-1.5 rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-3.5 py-2 text-xs font-semibold text-[var(--tv-ink)] transition-colors hover:bg-[var(--tv-surface-hover)]"
          >
            <span>{gettext("Expand to 7d")}</span>
          </button>
        </div>
      </div>
    </section>
    """
  end

  defp overview_chart_i18n do
    %{
      ariaPower: gettext("Active power distribution curve across all meters"),
      ariaHourly: gettext("Energy distribution grouped bar chart in kilowatt-hours"),
      exported: gettext("Exported"),
      imported: gettext("Imported"),
      gridExport: gettext("Grid Export"),
      gridImport: gettext("Grid Import"),
      exportTag: gettext("Export"),
      importTag: gettext("Import"),
      bidirBadge: gettext("Grid"),
      nowLabel: gettext("NOW"),
      emptyNoPower: gettext("No active power samples recorded in this range"),
      emptyNoEnergy: gettext("No energy counter deltas recorded in this range"),
      allHidden: gettext("All series hidden — click a legend item or All to display"),
      allPill: gettext("All"),
      showAllSeries: gettext("Show all series"),
      clickToIsolate: gettext("Click to isolate"),
      clickToToggle: gettext("Click to toggle"),
      activeSamples: gettext("%{count} samples", count: "__COUNT__")
    }
  end
end
