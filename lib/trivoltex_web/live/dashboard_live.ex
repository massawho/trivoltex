defmodule TrivoltexWeb.DashboardLive do
  use TrivoltexWeb, :live_view

  import TrivoltexWeb.TimeRangeComponents

  alias Trivoltex.Energy
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Energy.Telemetry
  alias Trivoltex.Energy.TimeRange

  @switcher_page_size 50
  @default_preset "1h"

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Energy.subscribe_readings()
    end

    devices = Energy.search_devices("", limit: @switcher_page_size)
    total_devices = Energy.count_devices("")
    default_tz = TimeRange.default_timezone()
    initial_range = TimeRange.build_preset(@default_preset, default_tz, DateTime.utc_now(), false)

    socket =
      socket
      |> assign(:page_title, gettext("Telemetry"))
      |> assign(:selected_device, nil)
      |> assign(:timezone, default_tz)
      |> assign(:time_range, initial_range)
      |> assign(:previous_preset, @default_preset)
      |> assign(:presets, TimeRange.presets())
      |> assign(:range_picker_open, false)
      |> assign(:range_form, range_form_for(initial_range))
      |> assign(:range_error, nil)
      |> assign(:bucket_spec, TimeRange.bucket_spec(initial_range))
      |> assign(:latest_reading, nil)
      |> assign(:device_has_any_readings?, false)
      |> assign(:chart_points, [])
      |> assign(:has_series_loaded?, false)
      |> assign(:stream_connected?, connected?(socket))
      |> assign(:device_switcher_open, false)
      |> assign(:device_search, "")
      |> assign(:search_form, to_form(%{"q" => ""}, as: :search))
      |> assign(:switcher_limit, @switcher_page_size)
      |> assign(:switcher_shown_count, length(devices))
      |> assign(:switcher_total_count, total_devices)
      |> assign(:fleet_total_count, total_devices)
      |> assign(:diagnostics_open, false)
      |> assign(:stream_paused?, false)
      |> assign(:buffered_readings_count, 0)
      |> assign(:show_inactive_phases, false)
      |> assign_telemetry_projections(nil)
      |> stream(:switcher_devices, devices, reset: true)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tz = socket.assigns.timezone

    {time_range, had_canonical_range?} =
      TimeRange.from_params(params,
        default_preset: @default_preset,
        timezone: tz,
        today_full_day?: false
      )

    requested_device_id = params["device_id"]
    {selected_device, device_needs_sync?} = resolve_device(requested_device_id)

    prev_device_id = socket.assigns.selected_device && socket.assigns.selected_device.id
    next_device_id = selected_device && selected_device.id
    device_changed? = prev_device_id != next_device_id
    range_changed? = time_range_changed?(socket.assigns.time_range, time_range)

    reloading_series? =
      not socket.assigns.has_series_loaded? or
        device_changed? or
        range_changed?

    next_previous_preset =
      if time_range.mode == :preset and is_binary(time_range.preset) do
        time_range.preset
      else
        socket.assigns.previous_preset
      end

    needs_url_sync? =
      device_needs_sync? or
        (not is_nil(selected_device) and params["device_id"] != selected_device.id) or
        not had_canonical_range? or
        Map.has_key?(params, "window")

    socket =
      socket
      |> assign(:selected_device, selected_device)
      |> assign(:time_range, time_range)
      |> assign(:previous_preset, next_previous_preset)
      |> assign(:range_picker_open, false)
      |> assign(:range_error, nil)
      |> assign(:range_form, range_form_for(time_range))
      |> assign(:device_switcher_open, false)
      |> assign(:page_title, page_title_for(selected_device))
      |> maybe_reset_stream_state(reloading_series?, device_changed?)
      |> maybe_load_device_telemetry(selected_device, time_range, reloading_series?)
      |> maybe_close_empty_diagnostics()
      |> maybe_sync_url(selected_device, time_range, needs_url_sync?)

    {:noreply, socket}
  end

  @impl true
  def handle_event("toggle_device_switcher", params, socket) do
    next_open =
      case Map.get(params, "open") do
        val when is_boolean(val) -> val
        "true" -> true
        "false" -> false
        _ -> not socket.assigns.device_switcher_open
      end

    socket =
      if next_open do
        socket
        |> assign(:diagnostics_open, false)
        |> assign(:range_picker_open, false)
        |> refresh_device_stream(socket.assigns.device_search, @switcher_page_size)
        |> assign(:device_switcher_open, true)
      else
        assign(socket, :device_switcher_open, false)
      end

    {:noreply, socket}
  end

  def handle_event("search_devices", %{"search" => %{"q" => query}}, socket) do
    {:noreply,
     socket
     |> assign(:device_search, query)
     |> assign(:search_form, to_form(%{"q" => query}, as: :search))
     |> refresh_device_stream(query, @switcher_page_size)}
  end

  def handle_event("load_more_devices", _params, socket) do
    next_limit = socket.assigns.switcher_limit + @switcher_page_size
    {:noreply, refresh_device_stream(socket, socket.assigns.device_search, next_limit)}
  end

  def handle_event("select_device", %{"id" => device_id}, socket) do
    {:noreply,
     socket
     |> assign(:device_switcher_open, false)
     |> push_patch(to: dashboard_path(device_id, socket.assigns.time_range))}
  end

  def handle_event("set_timezone", %{"tz" => raw_tz}, socket) do
    next_tz = TimeRange.normalize_timezone(raw_tz)

    if next_tz != socket.assigns.timezone do
      next_range = rebuild_range_for_timezone(socket.assigns.time_range, next_tz)

      socket =
        socket
        |> assign(:timezone, next_tz)
        |> assign(:time_range, next_range)
        |> assign(:range_form, range_form_for(next_range))
        |> maybe_load_device_telemetry(socket.assigns.selected_device, next_range, true)

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  def handle_event("select_range_preset", %{"range" => preset}, socket) do
    next_range =
      TimeRange.build_preset(preset, socket.assigns.timezone, DateTime.utc_now(), false)

    case socket.assigns.selected_device do
      nil ->
        {:noreply,
         socket
         |> assign(:time_range, next_range)
         |> assign(:previous_preset, next_range.preset)
         |> assign(:range_picker_open, false)
         |> assign(:range_error, nil)
         |> assign(:range_form, range_form_for(next_range))}

      device ->
        {:noreply,
         socket
         |> assign(:range_picker_open, false)
         |> assign(:range_error, nil)
         |> push_patch(to: dashboard_path(device.id, next_range))}
    end
  end

  def handle_event("select_range", %{"from" => from_str, "to" => to_str}, socket) do
    case TimeRange.parse_iso_pair(from_str, to_str) do
      {:ok, from_utc, to_utc} ->
        custom_range = TimeRange.build_custom(from_utc, to_utc, socket.assigns.timezone)

        case socket.assigns.selected_device do
          nil ->
            {:noreply, assign(socket, :time_range, custom_range)}

          device ->
            {:noreply, push_patch(socket, to: dashboard_path(device.id, custom_range))}
        end

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("reset_range", _params, socket) do
    preset = socket.assigns.previous_preset || @default_preset

    next_range =
      TimeRange.build_preset(preset, socket.assigns.timezone, DateTime.utc_now(), false)

    case socket.assigns.selected_device do
      nil ->
        {:noreply,
         socket
         |> assign(:time_range, next_range)
         |> assign(:range_picker_open, false)
         |> assign(:range_error, nil)
         |> assign(:range_form, range_form_for(next_range))}

      device ->
        {:noreply, push_patch(socket, to: dashboard_path(device.id, next_range))}
    end
  end

  def handle_event("toggle_range_picker", _params, socket) do
    next_open = not socket.assigns.range_picker_open

    socket =
      if next_open do
        socket
        |> assign(:device_switcher_open, false)
        |> assign(:diagnostics_open, false)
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

        socket =
          socket
          |> assign(:range_picker_open, false)
          |> assign(:range_error, nil)

        case socket.assigns.selected_device do
          nil ->
            {:noreply,
             socket
             |> assign(:time_range, custom_range)
             |> assign(:range_form, range_form_for(custom_range))}

          device ->
            {:noreply, push_patch(socket, to: dashboard_path(device.id, custom_range))}
        end

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:range_form, to_form(%{"from" => from_str, "to" => to_str}, as: :range))
         |> assign(:range_error, translate_range_error(reason))
         |> assign(:range_picker_open, true)}
    end
  end

  def handle_event("toggle_diagnostics", _params, socket) do
    next_open =
      if socket.assigns.secondary_groups == [] do
        false
      else
        not socket.assigns.diagnostics_open
      end

    socket =
      socket
      |> assign(:diagnostics_open, next_open)
      |> assign(
        :device_switcher_open,
        if(next_open, do: false, else: socket.assigns.device_switcher_open)
      )
      |> assign(
        :range_picker_open,
        if(next_open, do: false, else: socket.assigns.range_picker_open)
      )

    {:noreply, socket}
  end

  def handle_event("close_diagnostics", _params, socket) do
    {:noreply, assign(socket, :diagnostics_open, false)}
  end

  def handle_event("toggle_stream_pause", _params, socket) do
    if socket.assigns.time_range.pinned? do
      {:noreply, socket}
    else
      if socket.assigns.stream_paused? do
        fresh_range =
          TimeRange.build_preset(
            socket.assigns.time_range.preset || @default_preset,
            socket.assigns.timezone,
            DateTime.utc_now(),
            false
          )

        socket =
          socket
          |> assign(:stream_paused?, false)
          |> assign(:buffered_readings_count, 0)
          |> assign(:time_range, fresh_range)
          |> maybe_load_device_telemetry(socket.assigns.selected_device, fresh_range, true)
          |> maybe_close_empty_diagnostics()

        {:noreply, socket}
      else
        {:noreply,
         socket
         |> assign(:stream_paused?, true)
         |> assign(:buffered_readings_count, 0)}
      end
    end
  end

  def handle_event("toggle_inactive_phases", _params, socket) do
    {:noreply, assign(socket, :show_inactive_phases, not socket.assigns.show_inactive_phases)}
  end

  @impl true
  def handle_info({:new_reading, %Reading{} = reading}, socket) do
    case socket.assigns.selected_device do
      %{id: device_id} when device_id == reading.device_id ->
        cond do
          socket.assigns.time_range.pinned? ->
            {:noreply, assign(socket, :device_has_any_readings?, true)}

          socket.assigns.stream_paused? ->
            {:noreply,
             socket
             |> assign(:device_has_any_readings?, true)
             |> update(:buffered_readings_count, &(&1 + 1))}

          true ->
            point = Telemetry.reading_to_point(reading)

            socket =
              socket
              |> assign(:latest_reading, reading)
              |> assign(:device_has_any_readings?, true)
              |> assign_telemetry_projections(reading)
              |> maybe_close_empty_diagnostics()
              |> push_event("telemetry:append", %{device_id: device_id, point: point})

            {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  defp maybe_reset_stream_state(socket, false, _device_changed?), do: socket

  defp maybe_reset_stream_state(socket, true, device_changed?) do
    socket =
      socket
      |> assign(:stream_paused?, false)
      |> assign(:buffered_readings_count, 0)

    if device_changed? do
      assign(socket, :diagnostics_open, false)
    else
      socket
    end
  end

  defp maybe_close_empty_diagnostics(socket) do
    if socket.assigns.secondary_groups == [] do
      assign(socket, :diagnostics_open, false)
    else
      socket
    end
  end

  defp resolve_device(nil) do
    case Energy.first_device() do
      nil -> {nil, false}
      device -> {device, true}
    end
  end

  defp resolve_device(device_id) do
    case Energy.get_device(device_id) do
      nil ->
        case Energy.first_device() do
          nil -> {nil, true}
          device -> {device, true}
        end

      device ->
        {device, false}
    end
  end

  defp maybe_load_device_telemetry(socket, nil, time_range, _reloading?) do
    socket
    |> assign(:latest_reading, nil)
    |> assign(:device_has_any_readings?, false)
    |> assign(:bucket_spec, TimeRange.bucket_spec(time_range))
    |> assign(:chart_points, [])
    |> assign(:has_series_loaded?, true)
    |> assign_telemetry_projections(nil)
  end

  defp maybe_load_device_telemetry(socket, _device, _time_range, false), do: socket

  defp maybe_load_device_telemetry(socket, device, %TimeRange{} = time_range, true) do
    has_any? = Energy.device_has_readings?(device.id)

    latest =
      if time_range.pinned? do
        Energy.latest_reading_for_device(device.id,
          from: time_range.from_utc,
          to: time_range.to_utc,
          end_exclusive?: time_range.end_exclusive?
        )
      else
        Energy.latest_reading_for_device(device.id)
      end

    %{bucket_spec: bucket_spec, points: points} =
      Energy.list_telemetry_series(device.id, time_range.from_utc, time_range.to_utc,
        end_exclusive?: time_range.end_exclusive?
      )

    socket =
      socket
      |> assign(:latest_reading, latest)
      |> assign(:device_has_any_readings?, has_any?)
      |> assign(:bucket_spec, bucket_spec)
      |> assign(:chart_points, points)
      |> assign(:has_series_loaded?, true)
      |> assign_telemetry_projections(latest)

    if connected?(socket) do
      push_event(socket, "telemetry:series", %{
        device_id: device.id,
        from_ms: DateTime.to_unix(time_range.from_utc, :millisecond),
        to_ms: DateTime.to_unix(time_range.to_utc, :millisecond),
        window_seconds: TimeRange.span_seconds(time_range),
        pinned: time_range.pinned?,
        preset: time_range.preset,
        bucket_seconds: bucket_spec.bucket_seconds,
        bucket_label: bucket_spec.label,
        timezone: time_range.timezone,
        points: points
      })
    else
      socket
    end
  end

  defp maybe_sync_url(socket, nil, _time_range, _needs_sync?), do: socket

  defp maybe_sync_url(socket, device, time_range, needs_sync?) do
    if connected?(socket) and needs_sync? do
      push_patch(socket, to: dashboard_path(device.id, time_range), replace: true)
    else
      socket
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
    TimeRange.build_preset(preset, tz, DateTime.utc_now(), false)
  end

  defp rebuild_range_for_timezone(%TimeRange{mode: :date, date: date}, tz) do
    TimeRange.build_date(date, tz, DateTime.utc_now(), false)
  end

  defp rebuild_range_for_timezone(%TimeRange{mode: :custom, from_utc: f, to_utc: t}, tz) do
    TimeRange.build_custom(f, t, tz)
  end

  defp range_form_for(%TimeRange{} = tr) do
    to_form(%{"from" => tr.local_from_str, "to" => tr.local_to_str}, as: :range)
  end

  defp refresh_device_stream(socket, query, limit) do
    devices = Energy.search_devices(query, limit: limit)
    total_matching = Energy.count_devices(query)
    fleet_total = if String.trim(query) == "", do: total_matching, else: Energy.count_devices("")

    socket
    |> assign(:switcher_limit, limit)
    |> assign(:switcher_shown_count, length(devices))
    |> assign(:switcher_total_count, total_matching)
    |> assign(:fleet_total_count, fleet_total)
    |> stream(:switcher_devices, devices, reset: true)
  end

  defp assign_telemetry_projections(socket, reading) do
    secondary_groups = Telemetry.secondary_groups(reading)

    socket
    |> assign(:power_direction, Telemetry.power_direction(reading))
    |> assign(:energy_summary, Telemetry.energy_summary(reading))
    |> assign(:phase_matrix, Telemetry.phase_matrix(reading))
    |> assign(:secondary_groups, secondary_groups)
    |> assign(:reported_count, Telemetry.reported_register_count(reading))
    |> assign(:total_metric_count, Telemetry.total_metric_count())
    |> assign(
      :secondary_register_count,
      Enum.reduce(secondary_groups, 0, &(&1.populated_count + &2))
    )
  end

  defp dashboard_path(device_id, %TimeRange{} = time_range) do
    ~p"/telemetry?#{[{:device_id, device_id} | TimeRange.to_query_params(time_range)]}"
  end

  defp page_title_for(nil), do: gettext("Telemetry")
  defp page_title_for(device), do: gettext("%{device_name} · Telemetry", device_name: device.name)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_nav={:dashboard} wide={true}>
      <div class="space-y-5">
        <%!-- Sticky Telemetry Control Bar --%>
        <section
          id="telemetry-control-bar"
          aria-label={gettext("Meter selection and time range")}
          class="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] px-4 py-3 md:sticky md:top-16 md:z-30"
        >
          <div class="flex min-w-0 flex-wrap items-center gap-3">
            <%!-- Scalable Searchable Device Switcher --%>
            <div
              id="device-switcher"
              phx-hook="DeviceSwitcher"
              data-open={to_string(@device_switcher_open)}
              class="relative"
            >
              <button
                type="button"
                id="device-switcher-trigger"
                phx-click="toggle_device_switcher"
                aria-haspopup="dialog"
                aria-expanded={to_string(@device_switcher_open)}
                class="group inline-flex max-w-full cursor-pointer items-center gap-2.5 rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-3 py-2 text-left transition-colors duration-150 hover:border-[var(--tv-border-strong)] hover:bg-[var(--tv-surface-hover)]"
              >
                <span class={[
                  "size-2 shrink-0 rounded-full",
                  cond do
                    @time_range.pinned? or @stream_paused? -> "bg-[var(--tv-warn)]"
                    @latest_reading -> "tv-live-dot bg-[var(--tv-ok)]"
                    true -> "bg-[var(--tv-ink-muted)]"
                  end
                ]} />
                <%= if @selected_device do %>
                  <span class="truncate text-sm font-semibold text-[var(--tv-ink)] max-w-[200px] sm:max-w-[280px]">
                    {@selected_device.name}
                  </span>
                  <span class="tv-mono hidden rounded border border-[var(--tv-border)] bg-[var(--tv-surface)] px-1.5 py-0.5 text-[11px] font-medium text-[var(--tv-ink-secondary)] sm:inline-block">
                    {@selected_device.ref}
                  </span>
                <% else %>
                  <span class="text-sm font-medium text-[var(--tv-ink-secondary)]">
                    {gettext("No meter selected")}
                  </span>
                <% end %>
                <span class="tv-mono hidden text-[11px] text-[var(--tv-ink-muted)] md:inline">
                  /
                </span>
                <.icon
                  name="hero-chevron-up-down-micro"
                  class="size-4 shrink-0 text-[var(--tv-ink-muted)] group-hover:text-[var(--tv-ink)]"
                />
              </button>

              <%!-- Top-layer Searchable Switcher Popover (scales to hundreds of devices) --%>
              <%= if @device_switcher_open do %>
                <div
                  id="device-switcher-backdrop"
                  phx-click="toggle_device_switcher"
                  phx-value-open="false"
                  class="fixed inset-0 z-50 bg-black/35 backdrop-blur-[1px]"
                />
                <div
                  id="device-switcher-panel"
                  role="dialog"
                  aria-label={gettext("Switch energy meter")}
                  class="fixed top-20 left-1/2 z-50 w-[min(92vw,480px)] -translate-x-1/2 overflow-hidden rounded-lg border border-[var(--tv-border-strong)] bg-[var(--tv-surface)] shadow-2xl"
                >
                  <div class="border-b border-[var(--tv-border)] p-3">
                    <.form
                      for={@search_form}
                      id="device-search-form"
                      phx-change="search_devices"
                      onsubmit="return false"
                    >
                      <div class="relative">
                        <.icon
                          name="hero-magnifying-glass-micro"
                          class="pointer-events-none absolute top-1/2 left-3 size-4 -translate-y-1/2 text-[var(--tv-ink-muted)]"
                        />
                        <input
                          type="search"
                          id="device-search-input"
                          name={@search_form[:q].name}
                          value={@search_form[:q].value}
                          phx-debounce="150"
                          autocomplete="off"
                          placeholder={
                            ngettext(
                              "Search %{count} meter by name or reference...",
                              "Search %{count} meters by name or reference...",
                              @fleet_total_count,
                              count: @fleet_total_count
                            )
                          }
                          class="w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] py-2 pr-9 pl-9 text-sm text-[var(--tv-ink)] placeholder:text-[var(--tv-ink-muted)] focus:border-[var(--tv-accent)] focus:outline-none"
                        />
                        <button
                          type="button"
                          phx-click="toggle_device_switcher"
                          phx-value-open="false"
                          aria-label={gettext("Close device switcher")}
                          class="absolute top-1/2 right-2 -translate-y-1/2 cursor-pointer rounded p-1 text-[var(--tv-ink-muted)] hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
                        >
                          <.icon name="hero-x-mark-micro" class="size-4" />
                        </button>
                      </div>
                    </.form>
                  </div>

                  <div
                    id="device-switcher-list"
                    phx-update="stream"
                    class="max-h-[340px] divide-y divide-[var(--tv-border)] overflow-y-auto"
                  >
                    <div
                      id="device-switcher-empty"
                      class="hidden only:block px-4 py-8 text-center text-sm text-[var(--tv-ink-muted)]"
                    >
                      {gettext("No meters match \"%{query}\".", query: @device_search)}
                    </div>
                    <button
                      :for={{dom_id, device} <- @streams.switcher_devices}
                      id={dom_id}
                      type="button"
                      phx-click="select_device"
                      phx-value-id={device.id}
                      class={[
                        "flex w-full cursor-pointer items-center justify-between gap-3 px-4 py-2.5 text-left transition-colors duration-100",
                        if(@selected_device && @selected_device.id == device.id,
                          do: "bg-[var(--tv-accent-soft)] text-[var(--tv-ink)]",
                          else: "hover:bg-[var(--tv-surface-subtle)]"
                        )
                      ]}
                    >
                      <div class="min-w-0 flex-1">
                        <div class="truncate text-sm font-medium text-[var(--tv-ink)]">
                          {device.name}
                        </div>
                        <div class="mt-0.5 flex items-center gap-2 text-xs text-[var(--tv-ink-muted)]">
                          <span class="tv-mono">{device.ref}</span>
                          <span :if={device.description && device.description != ""} class="truncate">
                            · {device.description}
                          </span>
                        </div>
                      </div>
                      <%= if @selected_device && @selected_device.id == device.id do %>
                        <.icon
                          name="hero-check-micro"
                          class="size-4 shrink-0 text-[var(--tv-accent)]"
                        />
                      <% end %>
                    </button>
                  </div>

                  <div class="flex items-center justify-between border-t border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-4 py-2 text-xs text-[var(--tv-ink-muted)]">
                    <span class="tv-tabular">
                      {ngettext(
                        "Showing %{shown} of %{count} meter",
                        "Showing %{shown} of %{count} meters",
                        @switcher_total_count,
                        shown: @switcher_shown_count,
                        count: @switcher_total_count
                      )}
                    </span>
                    <div class="flex items-center gap-3">
                      <button
                        :if={@switcher_shown_count < @switcher_total_count}
                        type="button"
                        id="device-switcher-load-more"
                        phx-click="load_more_devices"
                        class="cursor-pointer font-medium text-[var(--tv-accent)] hover:underline"
                      >
                        {gettext("Load more")}
                      </button>
                      <.link
                        navigate={~p"/devices"}
                        class="font-medium text-[var(--tv-ink-secondary)] hover:text-[var(--tv-ink)] hover:underline"
                      >
                        {gettext("Manage devices")}
                      </.link>
                    </div>
                  </div>
                </div>
              <% end %>
            </div>

            <%!-- Active Meter Metadata --%>
            <%= if @selected_device do %>
              <div class="hidden items-center gap-2 text-xs text-[var(--tv-ink-muted)] lg:flex">
                <span class="tv-tabular">
                  {ngettext("%{count} meter", "%{count} meters", @fleet_total_count,
                    count: @fleet_total_count
                  )}
                </span>
                <span aria-hidden="true">·</span>
                <span id="register-coverage" class="tv-mono">
                  {gettext("%{reported}/%{total} registers",
                    reported: @reported_count,
                    total: @total_metric_count
                  )}
                </span>
              </div>
            <% end %>
          </div>

          <div class="flex flex-wrap items-center gap-2.5 sm:gap-3">
            <%!-- Unified Datadog-Style Time Range Picker --%>
            <.time_range_bar
              id="dashboard-time-range"
              time_range={@time_range}
              presets={@presets}
              picker_open={@range_picker_open}
              range_form={@range_form}
              range_error={@range_error}
            />

            <%!-- Diagnostics Slide-Over Drawer Trigger (auto-hidden when all diagnostic registers are nil) --%>
            <button
              :if={@secondary_groups != []}
              type="button"
              id="diagnostics-drawer-trigger"
              phx-click="toggle_diagnostics"
              aria-haspopup="dialog"
              aria-expanded={to_string(@diagnostics_open)}
              class={[
                "inline-flex cursor-pointer items-center gap-1.5 rounded-md border px-2.5 py-1.5 text-xs font-medium transition-colors duration-150",
                if(@diagnostics_open,
                  do:
                    "border-[var(--tv-accent)] bg-[var(--tv-accent-soft)] text-[var(--tv-accent-ink)]",
                  else:
                    "border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] text-[var(--tv-ink-secondary)] hover:border-[var(--tv-border-strong)] hover:bg-[var(--tv-surface-hover)] hover:text-[var(--tv-ink)]"
                )
              ]}
            >
              <.icon name="hero-adjustments-horizontal-micro" class="size-3.5 shrink-0" />
              <span>{gettext("Diagnostics")}</span>
              <span
                id="diagnostics-group-count"
                class="tv-mono rounded bg-[var(--tv-surface)] px-1.5 py-0.5 text-[10px] font-semibold text-[var(--tv-ink-secondary)] border border-[var(--tv-border)]"
              >
                {length(@secondary_groups)}
              </span>
            </button>

            <%!-- Interactive LIVE / PAUSED Stream Control & Local Timestamp --%>
            <div
              id="telemetry-heartbeat"
              class="flex items-center gap-2 text-xs sm:border-l sm:border-[var(--tv-border)] sm:pl-3"
            >
              <button
                :if={not @time_range.pinned?}
                type="button"
                id="stream-pause-toggle"
                phx-click="toggle_stream_pause"
                aria-pressed={to_string(@stream_paused?)}
                title={
                  if(@stream_paused?,
                    do: gettext("Stream paused — click to resume live telemetry"),
                    else: gettext("Live stream active — click to pause updates")
                  )
                }
                class={[
                  "inline-flex cursor-pointer items-center gap-1.5 rounded border px-2 py-1 text-[11px] font-semibold tracking-wide transition-colors duration-150",
                  cond do
                    @stream_paused? ->
                      "border-[var(--tv-warn-border)] bg-[var(--tv-warn-soft)] text-[var(--tv-warn)] hover:brightness-95"

                    @latest_reading ->
                      "border-[var(--tv-ok-border)] bg-[var(--tv-ok-soft)] text-[var(--tv-ok)] hover:brightness-95"

                    true ->
                      "border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] text-[var(--tv-ink-muted)] hover:text-[var(--tv-ink)]"
                  end
                ]}
              >
                <%= if @stream_paused? do %>
                  <.icon name="hero-pause-micro" class="size-3 shrink-0" />
                  <span>{gettext("PAUSED")}</span>
                  <span
                    :if={@buffered_readings_count > 0}
                    id="paused-buffer-count"
                    class="tv-mono rounded bg-[var(--tv-surface)] px-1 py-px text-[10px] font-semibold text-[var(--tv-warn)] border border-[var(--tv-warn-border)]"
                  >
                    +{@buffered_readings_count}
                  </span>
                <% else %>
                  <span class={[
                    "size-1.5 rounded-full",
                    if(@latest_reading,
                      do: "tv-live-dot bg-[var(--tv-ok)]",
                      else: "bg-[var(--tv-ink-muted)]"
                    )
                  ]} />
                  <span>{if(@latest_reading, do: gettext("LIVE"), else: gettext("STANDBY"))}</span>
                <% end %>
              </button>

              <%= if @latest_reading do %>
                <time
                  id="last-reading-timestamp"
                  phx-hook="LocalTime"
                  data-unix-ms={DateTime.to_unix(@latest_reading.inserted_at, :millisecond)}
                  datetime={DateTime.to_iso8601(@latest_reading.inserted_at)}
                  class="tv-mono text-[var(--tv-ink-secondary)]"
                >
                  {Telemetry.format_timestamp(@latest_reading.inserted_at)}
                </time>
              <% else %>
                <span id="last-reading-timestamp" class="tv-mono text-[var(--tv-ink-secondary)]">
                  {if(@time_range.pinned?,
                    do: gettext("No readings in range"),
                    else: gettext("No readings yet")
                  )}
                </span>
              <% end %>
            </div>
          </div>
        </section>

        <%= cond do %>
          <% is_nil(@selected_device) -> %>
            <.empty_fleet_state />
          <% is_nil(@latest_reading) and @time_range.pinned? and @device_has_any_readings? -> %>
            <.empty_range_state device={@selected_device} time_range={@time_range} />
          <% is_nil(@latest_reading) -> %>
            <.waiting_for_readings_state device={@selected_device} />
          <% true -> %>
            <%!-- Primary Operational Ledger Band --%>
            <section
              id="primary-telemetry-ledger"
              aria-label={gettext("Primary electrical telemetry")}
              class="grid grid-cols-1 divide-y divide-[var(--tv-border)] overflow-hidden rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] lg:grid-cols-12 lg:divide-x lg:divide-y-0"
            >
              <%!-- Net Active Power (pt) --%>
              <div id="net-power-panel" class="flex flex-col justify-between p-5 lg:col-span-5">
                <div class="flex items-center justify-between gap-3">
                  <h1 class="flex items-baseline gap-1.5 text-sm font-semibold text-[var(--tv-ink)]">
                    <span>{gettext("Net Active Power")}</span>
                    <span class="tv-mono text-[10px] font-normal text-[var(--tv-ink-muted)]">pt</span>
                  </h1>
                  <.power_direction_badge direction={@power_direction} />
                </div>

                <% {pt_val, pt_unit} = Telemetry.format_power(@latest_reading.pt) %>
                <div class="mt-4 flex items-baseline gap-2">
                  <span
                    id="metric-pt-value"
                    class={[
                      "tv-mono text-4xl font-semibold tracking-[-0.03em] sm:text-[2.75rem] leading-none",
                      case @power_direction do
                        :importing -> "text-[var(--tv-import)]"
                        :exporting -> "text-[var(--tv-export)]"
                        :unavailable -> "text-[var(--tv-ink-muted)]"
                      end
                    ]}
                  >
                    {pt_val}
                  </span>
                  <span class="tv-mono text-base font-medium text-[var(--tv-ink-secondary)]">
                    {pt_unit}
                  </span>
                </div>

                <%!-- Companion Reactive & Apparent Power (shown only when non-nil) --%>
                <div class="mt-5 flex flex-wrap items-center gap-x-6 gap-y-2 border-t border-[var(--tv-border)] pt-3 text-xs">
                  <%= if not is_nil(@latest_reading.qt) do %>
                    <% {qt_val, qt_unit} = Telemetry.format_reactive_power(@latest_reading.qt) %>
                    <div id="metric-qt" class="flex items-baseline gap-1.5">
                      <span class="text-[var(--tv-ink-muted)]">{gettext("Reactive")}</span>
                      <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">qt</span>
                      <span class="tv-mono font-semibold text-[var(--tv-ink)]">
                        {qt_val} {qt_unit}
                      </span>
                    </div>
                  <% end %>

                  <%= if not is_nil(@latest_reading.st) do %>
                    <% {st_val, st_unit} = Telemetry.format_apparent_power(@latest_reading.st) %>
                    <div id="metric-st" class="flex items-baseline gap-1.5">
                      <span class="text-[var(--tv-ink-muted)]">{gettext("Apparent")}</span>
                      <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">st</span>
                      <span class="tv-mono font-semibold text-[var(--tv-ink)]">
                        {st_val} {st_unit}
                      </span>
                    </div>
                  <% end %>

                  <%= if is_nil(@latest_reading.qt) and is_nil(@latest_reading.st) do %>
                    <span class="text-[var(--tv-ink-muted)]">
                      {gettext("Active power register only")}
                    </span>
                  <% end %>
                </div>
              </div>

              <%!-- Energy Totals (Bidirectional ept_c/ept_g or fallback ept) --%>
              <div id="energy-totals-panel" class="flex flex-col justify-between p-5 lg:col-span-4">
                <div class="flex items-center justify-between gap-2">
                  <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                    {gettext("Energy Totals")}
                  </h2>
                  <span class="tv-mono text-xs text-[var(--tv-ink-muted)]">
                    <%= case @energy_summary.mode do %>
                      <% :bidirectional -> %>
                        ept_c · ept_g
                      <% :total -> %>
                        ept
                      <% :unavailable -> %>
                        —
                    <% end %>
                  </span>
                </div>

                <%= case @energy_summary do %>
                  <% %{
                    mode: :bidirectional,
                    consumed: consumed,
                    generated: generated,
                    net_direction: net_direction,
                    net_magnitude: net_magnitude,
                    net_basis: net_basis
                  } -> %>
                    <div class="mt-4 grid grid-cols-2 gap-4">
                      <div id="metric-ept-c">
                        <div class="flex items-center gap-1.5 text-xs text-[var(--tv-ink-muted)]">
                          <.icon
                            name="hero-arrow-down-left-micro"
                            class="size-3.5 text-[var(--tv-import)]"
                          />
                          <span>{gettext("Consumed")}</span>
                        </div>
                        <div class="mt-1 flex items-baseline gap-1">
                          <span class="tv-mono text-2xl font-semibold tracking-[-0.02em] text-[var(--tv-ink)]">
                            {Telemetry.format_number(consumed, 2)}
                          </span>
                          <span class="tv-mono text-xs text-[var(--tv-ink-secondary)]">kWh</span>
                        </div>
                      </div>

                      <div id="metric-ept-g">
                        <div class="flex items-center gap-1.5 text-xs text-[var(--tv-ink-muted)]">
                          <.icon
                            name="hero-arrow-up-right-micro"
                            class="size-3.5 text-[var(--tv-export)]"
                          />
                          <span>{gettext("Generated")}</span>
                        </div>
                        <div class="mt-1 flex items-baseline gap-1">
                          <span class="tv-mono text-2xl font-semibold tracking-[-0.02em] text-[var(--tv-export)]">
                            {Telemetry.format_number(generated, 2)}
                          </span>
                          <span class="tv-mono text-xs text-[var(--tv-ink-secondary)]">kWh</span>
                        </div>
                      </div>
                    </div>

                    <div
                      id="metric-energy-net"
                      class="mt-5 flex items-center justify-between gap-2 border-t border-[var(--tv-border)] pt-3 text-xs"
                    >
                      <div class="flex items-baseline gap-1.5">
                        <%= case net_direction do %>
                          <% :export -> %>
                            <span class="font-semibold text-[var(--tv-export)]">
                              {gettext("Net Export")}
                            </span>
                          <% :import -> %>
                            <span class="font-semibold text-[var(--tv-import)]">
                              {gettext("Net Import")}
                            </span>
                          <% :balanced -> %>
                            <span class="font-medium text-[var(--tv-ink-secondary)]">
                              {gettext("Net Balanced")}
                            </span>
                          <% :unavailable -> %>
                            <span class="text-[var(--tv-ink-muted)]">
                              {gettext("Net Energy Balance")}
                            </span>
                        <% end %>
                        <span :if={net_basis} class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">
                          ({translate_net_basis(net_basis)})
                        </span>
                      </div>
                      <span class={[
                        "tv-mono font-semibold",
                        case net_direction do
                          :export -> "text-[var(--tv-export)]"
                          :import -> "text-[var(--tv-import)]"
                          _ -> "text-[var(--tv-ink)]"
                        end
                      ]}>
                        {if(is_number(net_magnitude),
                          do: "#{Telemetry.format_number(net_magnitude, 2)} kWh",
                          else: "—"
                        )}
                      </span>
                    </div>
                  <% %{mode: :total, total: total} -> %>
                    <div id="metric-ept-total" class="mt-4">
                      <div class="text-xs text-[var(--tv-ink-muted)]">
                        {gettext("Cumulative Active Energy")}
                      </div>
                      <div class="mt-1 flex items-baseline gap-1.5">
                        <span class="tv-mono text-3xl font-semibold tracking-[-0.03em] text-[var(--tv-ink)]">
                          {Telemetry.format_number(total, 2)}
                        </span>
                        <span class="tv-mono text-sm text-[var(--tv-ink-secondary)]">kWh</span>
                      </div>
                    </div>

                    <div class="mt-5 flex items-center justify-between border-t border-[var(--tv-border)] pt-3 text-xs">
                      <span class="text-[var(--tv-ink-muted)]">{gettext("Metering Mode")}</span>
                      <span class="font-medium text-[var(--tv-ink-secondary)]">
                        {gettext("Totalizer")}
                      </span>
                    </div>
                  <% _ -> %>
                    <div class="mt-4 text-sm text-[var(--tv-ink-muted)]">
                      {gettext("Energy accumulation registers not reported by this device.")}
                    </div>
                    <div class="mt-5 border-t border-[var(--tv-border)] pt-3 text-xs text-[var(--tv-ink-muted)]">
                      {gettext("Awaiting ept_c, ept_g, or ept")}
                    </div>
                <% end %>
              </div>

              <%!-- Grid Health: System Power Factor, Grid Frequency, Optional Temp & Total Current --%>
              <div id="grid-health-panel" class="flex flex-col p-5 lg:col-span-3">
                <h2 class="text-sm font-semibold text-[var(--tv-ink)]">{gettext("Grid Health")}</h2>

                <dl class="mt-3 divide-y divide-[var(--tv-border)] text-sm">
                  <%!-- System Power Factor (pft, flagging < 0.92) --%>
                  <% low_pft? = Telemetry.low_power_factor?(@latest_reading.pft) %>
                  <div
                    id="metric-pft"
                    class={[
                      "flex items-center justify-between gap-2 py-2.5",
                      low_pft? && "-mx-2 rounded-md bg-[var(--tv-warn-soft)] px-2"
                    ]}
                  >
                    <dt class="flex items-center gap-1.5 text-xs text-[var(--tv-ink-secondary)]">
                      <span>{gettext("Power Factor")}</span>
                      <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">pft</span>
                    </dt>
                    <dd class="flex items-center gap-2">
                      <span
                        :if={low_pft?}
                        id="pft-warning-badge"
                        class="inline-flex items-center gap-1 rounded border border-[var(--tv-warn-border)] bg-[var(--tv-surface)] px-1.5 py-0.5 text-[11px] font-semibold text-[var(--tv-warn)]"
                      >
                        <.icon name="hero-exclamation-triangle-micro" class="size-3.5" />
                        <span>&lt; 0.92</span>
                      </span>
                      <span class={[
                        "tv-mono font-semibold",
                        cond do
                          low_pft? -> "text-[var(--tv-warn)]"
                          is_nil(@latest_reading.pft) -> "text-[var(--tv-ink-muted)]"
                          true -> "text-[var(--tv-ok)]"
                        end
                      ]}>
                        {Telemetry.format_number(@latest_reading.pft, 3)}
                      </span>
                    </dd>
                  </div>

                  <%!-- Grid Frequency (freq) --%>
                  <div id="metric-freq" class="flex items-center justify-between gap-2 py-2.5">
                    <dt class="flex items-center gap-1.5 text-xs text-[var(--tv-ink-secondary)]">
                      <span>{gettext("Frequency")}</span>
                      <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">freq</span>
                    </dt>
                    <dd class="tv-mono font-semibold text-[var(--tv-ink)]">
                      {if(is_nil(@latest_reading.freq),
                        do: "—",
                        else: "#{Telemetry.format_number(@latest_reading.freq, 2)} Hz"
                      )}
                    </dd>
                  </div>

                  <%!-- Internal Temperature (tpsd, shown only when non-nil) --%>
                  <div
                    :if={not is_nil(@latest_reading.tpsd)}
                    id="metric-tpsd"
                    class="flex items-center justify-between gap-2 py-2.5"
                  >
                    <dt class="flex items-center gap-1.5 text-xs text-[var(--tv-ink-secondary)]">
                      <span>{gettext("Internal Temp")}</span>
                      <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">tpsd</span>
                    </dt>
                    <dd class="tv-mono font-semibold text-[var(--tv-ink)]">
                      {Telemetry.format_number(@latest_reading.tpsd, 1)} °C
                    </dd>
                  </div>

                  <%!-- Total RMS Current (itrms, shown only when non-nil) --%>
                  <div
                    :if={not is_nil(@latest_reading.itrms)}
                    id="metric-itrms"
                    class="flex items-center justify-between gap-2 py-2.5"
                  >
                    <dt class="flex items-center gap-1.5 text-xs text-[var(--tv-ink-secondary)]">
                      <span>{gettext("Total Current")}</span>
                      <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">itrms</span>
                    </dt>
                    <dd class="tv-mono font-semibold text-[var(--tv-ink)]">
                      {Telemetry.format_number(@latest_reading.itrms, 2)} A
                    </dd>
                  </div>
                </dl>
              </div>
            </section>

            <%!-- Synchronized Real-Time Time-Series Charts --%>
            <section
              id="telemetry-charts-section"
              aria-label={gettext("Historical telemetry trends")}
              class="grid grid-cols-1 gap-5 lg:grid-cols-2"
            >
              <div class="rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4 sm:p-5">
                <div class="mb-3 flex items-center justify-between gap-2">
                  <div class="flex items-center gap-2">
                    <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                      {gettext("Active Power Trend")}
                    </h2>
                    <span
                      id="power-bucket-badge"
                      class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-secondary)]"
                    >
                      {translate_bucket_label(@bucket_spec.label)}
                    </span>
                  </div>
                  <span class="tv-mono text-xs text-[var(--tv-ink-muted)]">W / kW</span>
                </div>
                <div
                  id="power-trend-chart"
                  phx-hook="TelemetryChart"
                  phx-update="ignore"
                  data-chart-kind="power"
                  data-device-id={@selected_device.id}
                  data-from-ms={DateTime.to_unix(@time_range.from_utc, :millisecond)}
                  data-to-ms={DateTime.to_unix(@time_range.to_utc, :millisecond)}
                  data-pinned={to_string(@time_range.pinned?)}
                  data-preset={@time_range.preset || ""}
                  data-bucket-seconds={@bucket_spec.bucket_seconds}
                  data-timezone={@time_range.timezone}
                  data-window-seconds={TimeRange.span_seconds(@time_range)}
                  data-initial-points={Jason.encode!(@chart_points)}
                  data-i18n={Jason.encode!(chart_i18n())}
                />
              </div>

              <div class="rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4 sm:p-5">
                <div class="mb-3 flex items-center justify-between gap-2">
                  <div class="flex items-center gap-2">
                    <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                      {gettext("RMS Voltage Trend")}
                    </h2>
                    <span
                      id="voltage-bucket-badge"
                      class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-secondary)]"
                    >
                      {translate_bucket_label(@bucket_spec.label)}
                    </span>
                  </div>
                  <span class="tv-mono text-xs text-[var(--tv-ink-muted)]">V RMS</span>
                </div>
                <div
                  id="voltage-trend-chart"
                  phx-hook="TelemetryChart"
                  phx-update="ignore"
                  data-chart-kind="voltage"
                  data-device-id={@selected_device.id}
                  data-from-ms={DateTime.to_unix(@time_range.from_utc, :millisecond)}
                  data-to-ms={DateTime.to_unix(@time_range.to_utc, :millisecond)}
                  data-pinned={to_string(@time_range.pinned?)}
                  data-preset={@time_range.preset || ""}
                  data-bucket-seconds={@bucket_spec.bucket_seconds}
                  data-timezone={@time_range.timezone}
                  data-window-seconds={TimeRange.span_seconds(@time_range)}
                  data-initial-points={Jason.encode!(@chart_points)}
                  data-i18n={Jason.encode!(chart_i18n())}
                />
              </div>
            </section>

            <%!-- Per-Phase Balance Matrix --%>
            <section
              id="phase-balance-section"
              aria-label={gettext("Per-phase electrical balance")}
              class="overflow-hidden rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)]"
            >
              <div class="flex flex-wrap items-center justify-between gap-4 border-b border-[var(--tv-border)] px-5 py-3.5">
                <div class="flex items-center gap-3">
                  <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                    {gettext("Per-Phase Balance")}
                  </h2>
                  <span class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-2 py-0.5 text-[11px] font-medium text-[var(--tv-ink-secondary)]">
                    {gettext("%{count} active", count: length(@phase_matrix.active_phases))}
                  </span>
                </div>

                <%!-- Proportional Load Distribution Bar across active phases --%>
                <%= if Enum.any?(@phase_matrix.active_phases, &is_number(&1.load_share_pct)) do %>
                  <div class="flex min-w-[220px] flex-1 max-w-md items-center gap-3">
                    <span class="shrink-0 text-xs text-[var(--tv-ink-muted)]">
                      {gettext("Load Share")}
                    </span>
                    <div
                      id="phase-load-bar"
                      class="flex h-2.5 flex-1 overflow-hidden rounded-full bg-[var(--tv-surface-subtle)]"
                    >
                      <div
                        :for={phase <- @phase_matrix.active_phases}
                        :if={is_number(phase.load_share_pct) and phase.load_share_pct > 0}
                        style={"width: #{Float.round(phase.load_share_pct, 1)}%; background-color: #{phase_css_var(phase.key)}"}
                        title={"#{translate_phase_label(phase.key)}: #{Telemetry.format_number(phase.load_share_pct, 1)}%"}
                        class="h-full transition-all duration-200"
                      />
                    </div>
                  </div>
                <% end %>
              </div>

              <%= if @phase_matrix.active_phases != [] do %>
                <div class="overflow-x-auto">
                  <table class="min-w-full divide-y divide-[var(--tv-border)] text-left text-xs sm:text-sm">
                    <thead class="bg-[var(--tv-surface-subtle)] text-[10px] font-semibold uppercase tracking-wider text-[var(--tv-ink-muted)] sm:text-[11px]">
                      <tr>
                        <th class="px-3 py-2.5 sm:px-5">{gettext("Phase")}</th>
                        <th class="px-2.5 py-2.5 text-right sm:px-4">{gettext("Voltage")}</th>
                        <th class="px-2.5 py-2.5 text-right sm:px-4">{gettext("Current")}</th>
                        <th class="px-2.5 py-2.5 text-right sm:px-4">{gettext("Active Power")}</th>
                        <th
                          :if={@phase_matrix.has_reactive_power?}
                          class="px-2.5 py-2.5 text-right sm:px-4"
                        >
                          {gettext("Reactive")}
                        </th>
                        <th
                          :if={@phase_matrix.has_apparent_power?}
                          class="px-2.5 py-2.5 text-right sm:px-4"
                        >
                          {gettext("Apparent")}
                        </th>
                        <th
                          :if={@phase_matrix.has_power_factor?}
                          class="px-2.5 py-2.5 text-right sm:px-4"
                        >
                          {gettext("PF")}
                        </th>
                        <th class="px-3 py-2.5 text-right sm:px-5">{gettext("Share")}</th>
                      </tr>
                    </thead>
                    <tbody class="divide-y divide-[var(--tv-border)]">
                      <tr
                        :for={phase <- @phase_matrix.active_phases}
                        id={"phase-row-#{phase.key}"}
                        class="transition-colors hover:bg-[var(--tv-surface-subtle)]/50"
                      >
                        <td class="whitespace-nowrap px-3 py-2.5 sm:px-5 sm:py-3">
                          <div class="flex items-center gap-2 sm:gap-2.5">
                            <span
                              class="size-2 shrink-0 rounded-full sm:size-2.5"
                              style={"background-color: #{phase_css_var(phase.key)}"}
                            />
                            <span class="font-semibold text-[var(--tv-ink)]">
                              {translate_phase_label(phase.key)}
                            </span>
                            <span class="tv-mono hidden text-xs text-[var(--tv-ink-muted)] sm:inline">
                              {phase.short}
                            </span>
                          </div>
                        </td>

                        <td class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right font-medium text-[var(--tv-ink)] sm:px-4 sm:py-3">
                          {Telemetry.format_number(phase.voltage, 1)} V
                        </td>

                        <td class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right text-[var(--tv-ink)] sm:px-4 sm:py-3">
                          {if(is_nil(phase.current),
                            do: "—",
                            else: "#{Telemetry.format_number(phase.current, 2)} A"
                          )}
                        </td>

                        <td class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right font-semibold text-[var(--tv-ink)] sm:px-4 sm:py-3">
                          <%= if is_nil(phase.active_power) do %>
                            —
                          <% else %>
                            <% {p_val, p_unit} = Telemetry.format_power(phase.active_power) %>
                            <span class={
                              if(phase.active_power < 0, do: "text-[var(--tv-export)]", else: nil)
                            }>
                              {p_val} {p_unit}
                            </span>
                          <% end %>
                        </td>

                        <td
                          :if={@phase_matrix.has_reactive_power?}
                          class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right text-[var(--tv-ink-secondary)] sm:px-4 sm:py-3"
                        >
                          <%= if is_nil(phase.reactive_power) do %>
                            —
                          <% else %>
                            <% {q_val, q_unit} = Telemetry.format_reactive_power(phase.reactive_power) %>
                            {q_val} {q_unit}
                          <% end %>
                        </td>

                        <td
                          :if={@phase_matrix.has_apparent_power?}
                          class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right text-[var(--tv-ink-secondary)] sm:px-4 sm:py-3"
                        >
                          <%= if is_nil(phase.apparent_power) do %>
                            —
                          <% else %>
                            <% {s_val, s_unit} = Telemetry.format_apparent_power(phase.apparent_power) %>
                            {s_val} {s_unit}
                          <% end %>
                        </td>

                        <td
                          :if={@phase_matrix.has_power_factor?}
                          class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right sm:px-4 sm:py-3"
                        >
                          <span class={[
                            "inline-flex items-center gap-1 font-medium",
                            cond do
                              phase.low_pf? ->
                                "rounded bg-[var(--tv-warn-soft)] px-1.5 py-0.5 text-[var(--tv-warn)]"

                              is_nil(phase.power_factor) ->
                                "text-[var(--tv-ink-muted)]"

                              true ->
                                "text-[var(--tv-ink)]"
                            end
                          ]}>
                            <.icon
                              :if={phase.low_pf?}
                              name="hero-exclamation-triangle-micro"
                              class="size-3.5"
                            />
                            {Telemetry.format_number(phase.power_factor, 3)}
                          </span>
                        </td>

                        <td class="tv-mono whitespace-nowrap px-3 py-2.5 text-right text-xs text-[var(--tv-ink-secondary)] sm:px-5 sm:py-3">
                          {if(is_number(phase.load_share_pct),
                            do: "#{Telemetry.format_number(phase.load_share_pct, 1)}%",
                            else: "—"
                          )}
                        </td>
                      </tr>
                    </tbody>

                    <%!-- System Totals Summary Row --%>
                    <tfoot class="border-t border-[var(--tv-border-strong)] bg-[var(--tv-surface-subtle)]/55">
                      <tr id="phase-row-total">
                        <td class="whitespace-nowrap px-3 py-2.5 sm:px-5 sm:py-3">
                          <div class="flex items-center gap-2 sm:gap-2.5">
                            <span class="size-2 shrink-0 rounded-full bg-[var(--tv-ink-muted)]/60 sm:size-2.5" />
                            <span class="font-semibold text-[var(--tv-ink)]">
                              {gettext("Total")}
                            </span>
                            <span class="tv-mono hidden text-xs text-[var(--tv-ink-muted)] sm:inline">
                              Σ
                            </span>
                          </div>
                        </td>

                        <td class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right text-[var(--tv-ink-muted)] sm:px-4 sm:py-3">
                          —
                        </td>

                        <td class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right font-semibold text-[var(--tv-ink)] sm:px-4 sm:py-3">
                          {if(is_nil(@latest_reading.itrms),
                            do: "—",
                            else: "#{Telemetry.format_number(@latest_reading.itrms, 2)} A"
                          )}
                        </td>

                        <td class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right font-semibold text-[var(--tv-ink)] sm:px-4 sm:py-3">
                          <%= if is_nil(@latest_reading.pt) do %>
                            —
                          <% else %>
                            <% {pt_tot_val, pt_tot_unit} = Telemetry.format_power(@latest_reading.pt) %>
                            <span class={
                              if(@latest_reading.pt < 0, do: "text-[var(--tv-export)]", else: nil)
                            }>
                              {pt_tot_val} {pt_tot_unit}
                            </span>
                          <% end %>
                        </td>

                        <td
                          :if={@phase_matrix.has_reactive_power?}
                          class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right font-semibold text-[var(--tv-ink-secondary)] sm:px-4 sm:py-3"
                        >
                          <%= if is_nil(@latest_reading.qt) do %>
                            —
                          <% else %>
                            <% {qt_tot_val, qt_tot_unit} =
                              Telemetry.format_reactive_power(@latest_reading.qt) %>
                            {qt_tot_val} {qt_tot_unit}
                          <% end %>
                        </td>

                        <td
                          :if={@phase_matrix.has_apparent_power?}
                          class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right font-semibold text-[var(--tv-ink-secondary)] sm:px-4 sm:py-3"
                        >
                          <%= if is_nil(@latest_reading.st) do %>
                            —
                          <% else %>
                            <% {st_tot_val, st_tot_unit} =
                              Telemetry.format_apparent_power(@latest_reading.st) %>
                            {st_tot_val} {st_tot_unit}
                          <% end %>
                        </td>

                        <td
                          :if={@phase_matrix.has_power_factor?}
                          class="tv-mono whitespace-nowrap px-2.5 py-2.5 text-right sm:px-4 sm:py-3"
                        >
                          <% total_low_pf? = Telemetry.low_power_factor?(@latest_reading.pft) %>
                          <span class={[
                            "inline-flex items-center gap-1 font-semibold",
                            cond do
                              total_low_pf? ->
                                "rounded bg-[var(--tv-warn-soft)] px-1.5 py-0.5 text-[var(--tv-warn)]"

                              is_nil(@latest_reading.pft) ->
                                "text-[var(--tv-ink-muted)]"

                              true ->
                                "text-[var(--tv-ink)]"
                            end
                          ]}>
                            <.icon
                              :if={total_low_pf?}
                              name="hero-exclamation-triangle-micro"
                              class="size-3.5"
                            />
                            {Telemetry.format_number(@latest_reading.pft, 3)}
                          </span>
                        </td>

                        <td class="tv-mono whitespace-nowrap px-3 py-2.5 text-right text-xs font-semibold text-[var(--tv-ink-secondary)] sm:px-5 sm:py-3">
                          {if(Enum.any?(@phase_matrix.active_phases, &is_number(&1.load_share_pct)),
                            do: "100%",
                            else: "—"
                          )}
                        </td>
                      </tr>
                    </tfoot>
                  </table>
                </div>
              <% else %>
                <div class="px-5 py-6 text-sm text-[var(--tv-ink-muted)]">
                  {gettext(
                    "No energized phase channels detected (all phase RMS voltages are below 5.0 V or unreported)."
                  )}
                </div>
              <% end %>

              <%!-- Collapsed / De-emphasized Inactive Phases Strip --%>
              <%= if @phase_matrix.inactive_phases != [] do %>
                <div
                  id="inactive-phases-bar"
                  class="border-t border-[var(--tv-border)] bg-[var(--tv-surface-subtle)]/70 px-5 py-2.5"
                >
                  <div class="flex flex-wrap items-center justify-between gap-2 text-xs text-[var(--tv-ink-muted)]">
                    <div class="flex flex-wrap items-center gap-2">
                      <span class="font-medium text-[var(--tv-ink-secondary)]">
                        {gettext("Inactive channels (< 5.0 V):")}
                      </span>
                      <span
                        :for={phase <- @phase_matrix.inactive_phases}
                        id={"inactive-phase-chip-#{phase.key}"}
                        class="tv-mono inline-flex items-center gap-1 rounded border border-[var(--tv-border)] bg-[var(--tv-surface)] px-2 py-0.5 text-[11px] text-[var(--tv-ink-muted)]"
                      >
                        <span>{translate_phase_label(phase.key)}</span>
                        <span>·</span>
                        <span>
                          {if(is_nil(phase.voltage),
                            do: gettext("No signal"),
                            else: "#{Telemetry.format_number(phase.voltage, 1)} V"
                          )}
                        </span>
                      </span>
                    </div>

                    <button
                      type="button"
                      id="toggle-inactive-phases-btn"
                      phx-click="toggle_inactive_phases"
                      class="cursor-pointer font-medium text-[var(--tv-ink-secondary)] hover:text-[var(--tv-ink)] hover:underline"
                    >
                      {if(@show_inactive_phases,
                        do: gettext("Hide details"),
                        else: gettext("Inspect raw")
                      )}
                    </button>
                  </div>

                  <div
                    :if={@show_inactive_phases}
                    id="inactive-phases-details"
                    class="mt-2.5 grid grid-cols-1 gap-2 border-t border-[var(--tv-border)] pt-2.5 sm:grid-cols-3"
                  >
                    <div
                      :for={phase <- @phase_matrix.inactive_phases}
                      class="rounded border border-[var(--tv-border)] bg-[var(--tv-surface)] px-3 py-2 text-xs text-[var(--tv-ink-muted)]"
                    >
                      <div class="font-medium text-[var(--tv-ink-secondary)]">
                        {translate_phase_label(phase.key)} ({phase.short})
                      </div>
                      <div class="tv-mono mt-1 flex flex-wrap gap-x-3 gap-y-0.5 text-[11px]">
                        <span>U: {Telemetry.format_number(phase.voltage, 1)} V</span>
                        <span>I: {Telemetry.format_number(phase.current, 2)} A</span>
                        <span>P: {Telemetry.format_number(phase.active_power, 1)} W</span>
                      </div>
                    </div>
                  </div>
                </div>
              <% end %>
            </section>

            <%!-- Right-Hand Slide-Over Engineering Diagnostics Drawer --%>
            <%= if @diagnostics_open and @secondary_groups != [] do %>
              <div
                id="diagnostics-drawer-backdrop"
                phx-click="close_diagnostics"
                class="fixed inset-0 z-50 bg-black/35 backdrop-blur-[1px]"
              />
              <aside
                id="diagnostics-drawer"
                role="dialog"
                aria-modal="true"
                aria-label={gettext("Engineering diagnostics registers")}
                phx-window-keydown="close_diagnostics"
                phx-key="Escape"
                class="fixed inset-y-0 right-0 z-50 flex w-full max-w-[440px] flex-col border-l border-[var(--tv-border-strong)] bg-[var(--tv-surface)] shadow-2xl"
              >
                <div class="flex items-start justify-between gap-3 border-b border-[var(--tv-border)] px-5 py-4">
                  <div class="min-w-0">
                    <div class="flex items-center gap-2">
                      <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                        {gettext("Engineering Diagnostics")}
                      </h2>
                      <span class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[10px] font-medium text-[var(--tv-ink-secondary)]">
                        {ngettext(
                          "%{count} register",
                          "%{count} registers",
                          @secondary_register_count,
                          count: @secondary_register_count
                        )}
                      </span>
                    </div>
                    <p class="mt-0.5 truncate text-xs text-[var(--tv-ink-muted)]">
                      {@selected_device.name} · <span class="tv-mono">{@selected_device.ref}</span>
                    </p>
                  </div>

                  <button
                    type="button"
                    id="diagnostics-drawer-close"
                    phx-click="close_diagnostics"
                    aria-label={gettext("Close diagnostics drawer")}
                    class="cursor-pointer rounded-md p-1.5 text-[var(--tv-ink-muted)] transition-colors hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
                  >
                    <.icon name="hero-x-mark-micro" class="size-4" />
                  </button>
                </div>

                <div class="flex-1 divide-y divide-[var(--tv-border)] overflow-y-auto">
                  <section
                    :for={group <- @secondary_groups}
                    id={"register-group-#{group.id}"}
                    class="px-5 py-4"
                  >
                    <div class="mb-2.5 flex items-baseline justify-between gap-2">
                      <h3 class="text-[11px] font-semibold uppercase tracking-wider text-[var(--tv-ink-secondary)]">
                        {translate_group_title(group.id)}
                      </h3>
                      <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">
                        {group.populated_count}/{length(group.registers)}
                      </span>
                    </div>

                    <dl class="divide-y divide-[var(--tv-border)]/70 rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)]/45">
                      <div
                        :for={reg <- group.registers}
                        id={"register-#{reg.code}"}
                        class="flex items-center justify-between gap-3 px-3 py-2 text-xs"
                      >
                        <dt class="flex min-w-0 items-baseline gap-1.5 text-[var(--tv-ink-secondary)]">
                          <span class="truncate">{translate_register_label(reg.code)}</span>
                          <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">
                            {reg.code}
                          </span>
                        </dt>
                        <dd class={[
                          "tv-mono shrink-0 font-semibold",
                          if(is_nil(reg.value),
                            do: "text-[var(--tv-ink-muted)]",
                            else: "text-[var(--tv-ink)]"
                          )
                        ]}>
                          {if(is_nil(reg.value),
                            do: "—",
                            else: "#{Telemetry.format_number(reg.value, reg.decimals)} #{reg.unit}"
                          )}
                        </dd>
                      </div>
                    </dl>
                  </section>
                </div>

                <div class="flex items-center justify-between border-t border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-5 py-2.5 text-[11px] text-[var(--tv-ink-muted)]">
                  <span>{gettext("Empty register groups hidden automatically")}</span>
                  <span class="tv-mono">{gettext("ESC to close")}</span>
                </div>
              </aside>
            <% end %>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp power_direction_badge(assigns) do
    ~H"""
    <%= case @direction do %>
      <% :importing -> %>
        <span
          id="power-direction-badge"
          class="inline-flex items-center gap-1 rounded border border-[var(--tv-import-border)] bg-[var(--tv-import-soft)] px-2 py-0.5 text-xs font-semibold text-[var(--tv-import)]"
        >
          <.icon name="hero-arrow-down-left-micro" class="size-3.5" />
          <span>{gettext("Importing")}</span>
        </span>
      <% :exporting -> %>
        <span
          id="power-direction-badge"
          class="inline-flex items-center gap-1 rounded border border-[var(--tv-export-border)] bg-[var(--tv-export-soft)] px-2 py-0.5 text-xs font-semibold text-[var(--tv-export)]"
        >
          <.icon name="hero-arrow-up-right-micro" class="size-3.5" />
          <span>{gettext("Exporting")}</span>
        </span>
      <% :unavailable -> %>
        <span
          id="power-direction-badge"
          class="inline-flex items-center rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-2 py-0.5 text-xs font-medium text-[var(--tv-ink-muted)]"
        >
          {gettext("No power data")}
        </span>
    <% end %>
    """
  end

  defp empty_fleet_state(assigns) do
    ~H"""
    <section
      id="empty-fleet-state"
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
            "Register your first device with its external reference ID to begin streaming real-time three-phase telemetry."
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

  defp waiting_for_readings_state(assigns) do
    ~H"""
    <section
      id="waiting-for-readings-state"
      class="rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] px-6 py-12"
    >
      <div class="mx-auto max-w-xl">
        <div class="flex items-center gap-3">
          <div class="flex size-9 shrink-0 items-center justify-center rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] text-[var(--tv-accent)]">
            <.icon name="hero-signal" class="size-5" />
          </div>
          <div>
            <h1 class="text-base font-semibold text-[var(--tv-ink)]">
              {gettext("Waiting for telemetry from %{device_name}", device_name: @device.name)}
            </h1>
            <p class="text-sm text-[var(--tv-ink-secondary)]">
              {gettext(
                "Subscribed to %{topic}. Metrics and trend charts appear automatically on the first reading.",
                topic: "readings:new"
              )}
            </p>
          </div>
        </div>

        <div class="mt-6 rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] p-4">
          <div class="mb-2 flex items-center justify-between text-xs text-[var(--tv-ink-muted)]">
            <span>{gettext("Ingestion Endpoint")}</span>
            <span class="tv-mono">POST /api/v1/readings</span>
          </div>
          <pre class="tv-mono overflow-x-auto text-xs leading-relaxed text-[var(--tv-ink-secondary)]"><code>{sample_payload(@device.ref)}</code></pre>
        </div>
      </div>
    </section>
    """
  end

  defp empty_range_state(assigns) do
    ~H"""
    <section
      id="empty-range-state"
      class="rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] px-6 py-12 text-center"
    >
      <div class="mx-auto max-w-md">
        <div class="mx-auto flex size-10 items-center justify-center rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] text-[var(--tv-ink-secondary)]">
          <.icon name="hero-calendar-days" class="size-5" />
        </div>
        <h1 class="mt-4 text-base font-semibold text-[var(--tv-ink)]">
          {gettext("No telemetry recorded in this time range")}
        </h1>
        <p class="mt-1.5 text-sm text-[var(--tv-ink-secondary)]">
          {gettext(
            "%{device_name} did not report any readings between %{range} (%{tz}).",
            device_name: @device.name,
            range: @time_range.range_label,
            tz: @time_range.timezone
          )}
        </p>
        <div class="mt-5 flex flex-wrap items-center justify-center gap-2.5">
          <button
            type="button"
            id="empty-range-reset-btn"
            phx-click="reset_range"
            class="inline-flex cursor-pointer items-center gap-1.5 rounded-md bg-[var(--tv-accent)] px-3.5 py-2 text-xs font-semibold text-white transition-colors hover:bg-[var(--tv-accent-hover)]"
          >
            <.icon name="hero-arrow-uturn-left-micro" class="size-3.5" />
            <span>{gettext("Back to Live")}</span>
          </button>
        </div>
      </div>
    </section>
    """
  end

  defp chart_i18n do
    %{
      ariaPower: gettext("Active power time series chart"),
      ariaVoltage: gettext("RMS voltage time series chart"),
      sampleOne: gettext("1 sample"),
      sampleOther: gettext("%{count} samples", count: "__COUNT__"),
      emptyNoSamples: gettext("No samples in this time window — waiting for live telemetry"),
      emptyNoChannels: gettext("No active channels reported in this time window"),
      allHidden: gettext("All series hidden — click a legend item or All to display"),
      allPill: gettext("All"),
      showAllSeries: gettext("Show all series"),
      clickToIsolate: gettext("Click to isolate"),
      clickToToggle: gettext("Click to toggle"),
      series: %{
        pt: gettext("Net Pt"),
        pa: gettext("Phase A"),
        pb: gettext("Phase B"),
        pc: gettext("Phase C"),
        uarms: gettext("Ua (L1)"),
        ubrms: gettext("Ub (L2)"),
        ucrms: gettext("Uc (L3)")
      }
    }
  end

  defp translate_net_basis("Gen − Con"), do: gettext("Gen − Con")
  defp translate_net_basis("Con − Gen"), do: gettext("Con − Gen")
  defp translate_net_basis("Gen = Con"), do: gettext("Gen = Con")
  defp translate_net_basis(other), do: other

  defp translate_phase_label(:a), do: gettext("Phase A")
  defp translate_phase_label(:b), do: gettext("Phase B")
  defp translate_phase_label(:c), do: gettext("Phase C")

  defp translate_group_title("phase-angles"), do: gettext("Phase Angles")
  defp translate_group_title("line-angles"), do: gettext("Line-to-Line Angles")
  defp translate_group_title("phase-active-energy"), do: gettext("Per-Phase Active Energy")
  defp translate_group_title("reactive-energy"), do: gettext("Reactive Energy")
  defp translate_group_title(other), do: other

  defp translate_register_label("pga"), do: gettext("Phase A Angle")
  defp translate_register_label("pgb"), do: gettext("Phase B Angle")
  defp translate_register_label("pgc"), do: gettext("Phase C Angle")
  defp translate_register_label("yuaub"), do: gettext("Ua–Ub Angle")
  defp translate_register_label("yuauc"), do: gettext("Ua–Uc Angle")
  defp translate_register_label("yubuc"), do: gettext("Ub–Uc Angle")
  defp translate_register_label("epa"), do: gettext("Phase A Active")
  defp translate_register_label("epb"), do: gettext("Phase B Active")
  defp translate_register_label("epc"), do: gettext("Phase C Active")
  defp translate_register_label("eqa"), do: gettext("Phase A Reactive")
  defp translate_register_label("eqb"), do: gettext("Phase B Reactive")
  defp translate_register_label("eqc"), do: gettext("Phase C Reactive")
  defp translate_register_label("eqt"), do: gettext("Total Reactive")
  defp translate_register_label(other), do: other

  defp sample_payload(ref) do
    """
    {
      "id": "#{ref}",
      "pt": 1840.5,
      "uarms": 220.4,
      "pft": 0.96,
      "freq": 60.0
    }
    """
    |> String.trim()
  end

  defp phase_css_var(:a), do: "var(--tv-phase-a)"
  defp phase_css_var(:b), do: "var(--tv-phase-b)"
  defp phase_css_var(:c), do: "var(--tv-phase-c)"
end
