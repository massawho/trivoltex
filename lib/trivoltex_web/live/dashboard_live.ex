defmodule TrivoltexWeb.DashboardLive do
  use TrivoltexWeb, :live_view

  import TrivoltexWeb.ChartInspectorComponents
  import TrivoltexWeb.EnergyChartComponents
  import TrivoltexWeb.TimeRangeComponents

  alias Trivoltex.Energy
  alias Trivoltex.Energy.AnalyticsCharts
  alias Trivoltex.Energy.CsvExport
  alias Trivoltex.Energy.Device
  alias Trivoltex.Energy.PeriodRollups
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Energy.Settings
  alias Trivoltex.Energy.Telemetry
  alias Trivoltex.Energy.TimeRange

  @switcher_page_size 50
  @default_preset "1h"
  @default_live_debounce_ms 3_000
  @secondary_metrics ~w(voltage current pf)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Energy.subscribe_readings()
      Energy.subscribe_settings()
      Energy.subscribe_devices()
    end

    devices = Energy.search_devices("", limit: @switcher_page_size)
    total_devices = Energy.count_devices("")
    default_tz = TimeRange.default_timezone()
    initial_range = TimeRange.build_preset(@default_preset, default_tz, DateTime.utc_now(), false)
    settings = Energy.get_settings()

    socket =
      socket
      |> assign(:page_title, gettext("Telemetry"))
      |> assign(:settings, settings)
      |> assign(:period_rollups, PeriodRollups.empty())
      |> assign(:secondary_chart_metric, "voltage")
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
      |> assign(:resolved_role, :consumption)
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
      |> assign(:show_energy_chart?, false)
      |> assign(:show_generation_power?, false)
      |> assign(:live_refresh_timer_ref, nil)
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
      |> assign(:inspected_chart, nil)
      |> assign(:inspector_tab, "variables")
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
      |> maybe_load_device_telemetry(
        selected_device,
        time_range,
        reloading_series?,
        device_changed?
      )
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
        |> assign(:inspected_chart, nil)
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
        |> cancel_live_refresh_timer()
        |> assign(:timezone, next_tz)
        |> assign(:time_range, next_range)
        |> assign(:range_form, range_form_for(next_range))
        |> maybe_load_device_telemetry(socket.assigns.selected_device, next_range, true, false)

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

  def handle_event("shift_range", %{"dir" => dir}, socket) when dir in ["prev", "next"] do
    direction = if dir == "prev", do: :prev, else: :next
    next_range = TimeRange.shift(socket.assigns.time_range, direction, today_full_day?: false)

    case socket.assigns.selected_device do
      nil ->
        {:noreply,
         socket
         |> assign(:time_range, next_range)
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

  def handle_event("toggle_range_picker", _params, socket) do
    next_open = not socket.assigns.range_picker_open

    socket =
      if next_open do
        socket
        |> assign(:device_switcher_open, false)
        |> assign(:diagnostics_open, false)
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
      |> assign(:inspected_chart, if(next_open, do: nil, else: socket.assigns.inspected_chart))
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

  def handle_event("open_chart_inspector", %{"chart" => chart_id}, socket) do
    if socket.assigns.inspected_chart == chart_id do
      {:noreply, assign(socket, :inspected_chart, nil)}
    else
      {:noreply,
       socket
       |> assign(:diagnostics_open, false)
       |> assign(:device_switcher_open, false)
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
          |> cancel_live_refresh_timer()
          |> assign(:stream_paused?, false)
          |> assign(:buffered_readings_count, 0)
          |> assign(:time_range, fresh_range)
          |> maybe_load_device_telemetry(socket.assigns.selected_device, fresh_range, true, false)
          |> maybe_close_empty_diagnostics()

        {:noreply, socket}
      else
        {:noreply,
         socket
         |> cancel_live_refresh_timer()
         |> assign(:stream_paused?, true)
         |> assign(:buffered_readings_count, 0)}
      end
    end
  end

  def handle_event("toggle_inactive_phases", _params, socket) do
    {:noreply, assign(socket, :show_inactive_phases, not socket.assigns.show_inactive_phases)}
  end

  def handle_event("select_secondary_metric", %{"metric" => metric}, socket)
      when metric in @secondary_metrics do
    socket =
      socket
      |> assign(:secondary_chart_metric, metric)
      |> push_event("telemetry:metric", %{
        target_id: "voltage-trend-chart",
        metric: metric
      })

    {:noreply, socket}
  end

  def handle_event("select_secondary_metric", _params, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_info({:settings_updated, %Settings{} = updated}, socket) do
    rollups =
      case socket.assigns.selected_device do
        %{id: device_id} ->
          Energy.device_period_rollups(device_id,
            timezone: socket.assigns.timezone,
            billing_cycle_day: updated.billing_cycle_day
          )

        _ ->
          PeriodRollups.empty()
      end

    socket =
      socket
      |> assign(:settings, updated)
      |> assign(:period_rollups, rollups)
      |> assign_telemetry_projections(socket.assigns.latest_reading)
      |> push_event("telemetry:settings", Settings.to_chart_payload(updated))

    {:noreply, socket}
  end

  def handle_info({:device_updated, %Device{id: id} = updated}, socket) do
    case socket.assigns.selected_device do
      %{id: ^id} ->
        fresh_device = Energy.get_device(id) || updated

        socket =
          socket
          |> assign(:selected_device, fresh_device)
          |> assign(:page_title, page_title_for(fresh_device))
          |> maybe_load_device_telemetry(fresh_device, socket.assigns.time_range, true, false)

        {:noreply, socket}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_info(:flush_live_refresh, socket) do
    socket = assign(socket, :live_refresh_timer_ref, nil)
    device = socket.assigns.selected_device

    cond do
      is_nil(device) or socket.assigns.time_range.pinned? or socket.assigns.stream_paused? ->
        {:noreply, socket}

      true ->
        fresh_range = refresh_live_range(socket.assigns.time_range)
        fresh_spec = TimeRange.bucket_spec(fresh_range)

        if fresh_spec.mode == :raw and socket.assigns.bucket_spec.mode == :raw do
          socket =
            if socket.assigns.show_energy_chart? do
              gen_vs_con_chart =
                Energy.generation_vs_consumption(fresh_range, device_id: device.id)

              socket
              |> assign(:time_range, fresh_range)
              |> assign(:gen_vs_con_chart, gen_vs_con_chart)
              |> push_event("gen_vs_con:update", %{
                target_id: "device-gen-vs-con-chart",
                payload: gen_vs_con_chart,
                reset_legend: false,
                live_refresh: true
              })
            else
              socket
            end

          {:noreply, socket}
        else
          {:noreply, refresh_bucketed_live_telemetry(socket, device, fresh_range)}
        end
    end
  end

  def handle_info({:new_reading, %Reading{} = reading}, socket) do
    case socket.assigns.selected_device do
      %{id: device_id} = device when device_id == reading.device_id ->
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

            rollups =
              Energy.device_period_rollups(device_id,
                timezone: socket.assigns.timezone,
                billing_cycle_day: socket.assigns.settings.billing_cycle_day
              )

            reading_caps = reading_capabilities(reading)
            resolved_role = Device.resolve_role(device, reading_caps)

            next_show_gen_power? =
              socket.assigns.show_generation_power? or
                resolved_role in [:bidirectional, :generation]

            next_show_energy? =
              socket.assigns.show_energy_chart? or
                resolved_role in [:bidirectional, :generation] or
                reading_caps.has_phase_con?

            newly_mounted? =
              (next_show_energy? and not socket.assigns.show_energy_chart?) or
                (next_show_gen_power? and not socket.assigns.show_generation_power?)

            socket =
              socket
              |> assign(:latest_reading, reading)
              |> assign(:device_has_any_readings?, true)
              |> assign(:period_rollups, rollups)
              |> assign(:resolved_role, resolved_role)
              |> assign(:show_energy_chart?, next_show_energy?)
              |> assign(:show_generation_power?, next_show_gen_power?)
              |> assign_telemetry_projections(reading)
              |> maybe_close_empty_diagnostics()

            socket =
              if socket.assigns.bucket_spec.mode == :raw do
                window_seconds = TimeRange.span_seconds(socket.assigns.time_range)

                socket =
                  push_event(socket, "telemetry:append", %{device_id: device_id, point: point})

                socket =
                  if next_show_gen_power? do
                    {active_w, reactive_var} = live_generation_sample(resolved_role, reading)

                    push_event(socket, "generation_power:append", %{
                      target_id: "device-generation-power-chart",
                      point: [point.t, active_w, reactive_var],
                      window_seconds: window_seconds
                    })
                  else
                    socket
                  end

                if next_show_energy? or newly_mounted? do
                  schedule_debounced_refresh(socket)
                else
                  socket
                end
              else
                schedule_debounced_refresh(socket)
              end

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
      |> cancel_live_refresh_timer()
      |> assign(:stream_paused?, false)
      |> assign(:buffered_readings_count, 0)

    if device_changed? do
      socket
      |> assign(:diagnostics_open, false)
      |> assign(:inspected_chart, nil)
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

  defp maybe_load_device_telemetry(socket, nil, time_range, _reloading?, _device_changed?) do
    bucket_spec = TimeRange.bucket_spec(time_range)

    socket
    |> assign(:latest_reading, nil)
    |> assign(:device_has_any_readings?, false)
    |> assign(:period_rollups, PeriodRollups.empty())
    |> assign(:bucket_spec, bucket_spec)
    |> assign(:chart_points, [])
    |> assign(:resolved_role, :consumption)
    |> assign(
      :gen_vs_con_chart,
      AnalyticsCharts.empty_generation_vs_consumption_payload(time_range)
    )
    |> assign(
      :generation_power_chart,
      AnalyticsCharts.empty_generation_power_payload(time_range, bucket_spec)
    )
    |> assign(:show_energy_chart?, false)
    |> assign(:show_generation_power?, false)
    |> assign(:has_series_loaded?, true)
    |> assign_telemetry_projections(nil)
  end

  defp maybe_load_device_telemetry(socket, _device, _time_range, false, _device_changed?),
    do: socket

  defp maybe_load_device_telemetry(
         socket,
         device,
         %TimeRange{} = time_range,
         true,
         device_changed?
       ) do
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

    %{
      bucket_spec: bucket_spec,
      points: points,
      generation_points: generation_points,
      capabilities: range_caps
    } =
      Energy.list_telemetry_series(device.id, time_range.from_utc, time_range.to_utc,
        end_exclusive?: time_range.end_exclusive?
      )

    rollups =
      Energy.device_period_rollups(device.id,
        timezone: time_range.timezone,
        billing_cycle_day: socket.assigns.settings.billing_cycle_day
      )

    merged_caps = merge_capabilities(range_caps, reading_capabilities(latest))
    resolved_role = Device.resolve_role(device, merged_caps)
    show_generation_power? = resolved_role in [:bidirectional, :generation]
    show_energy_chart? = show_generation_power? or merged_caps.has_phase_con?

    gen_vs_con_chart =
      if show_energy_chart? do
        Energy.generation_vs_consumption(time_range, device_id: device.id)
      else
        AnalyticsCharts.empty_generation_vs_consumption_payload(time_range)
      end

    generation_power_chart =
      if show_generation_power? do
        AnalyticsCharts.build_generation_power_from_points(
          generation_points,
          time_range,
          bucket_spec,
          device_count: 1,
          role: resolved_role
        )
      else
        AnalyticsCharts.empty_generation_power_payload(time_range, bucket_spec, device_count: 0)
      end

    socket =
      socket
      |> assign(:latest_reading, latest)
      |> assign(:device_has_any_readings?, has_any?)
      |> assign(:period_rollups, rollups)
      |> assign(:bucket_spec, bucket_spec)
      |> assign(:chart_points, points)
      |> assign(:resolved_role, resolved_role)
      |> assign(:gen_vs_con_chart, gen_vs_con_chart)
      |> assign(:generation_power_chart, generation_power_chart)
      |> assign(:show_energy_chart?, show_energy_chart?)
      |> assign(:show_generation_power?, show_generation_power?)
      |> assign(:has_series_loaded?, true)
      |> assign_telemetry_projections(latest)

    if connected?(socket) do
      socket =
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
          reset_legend: device_changed?,
          points: points
        })

      socket =
        if show_energy_chart? do
          push_event(socket, "gen_vs_con:update", %{
            target_id: "device-gen-vs-con-chart",
            payload: gen_vs_con_chart,
            reset_legend: device_changed?
          })
        else
          socket
        end

      if show_generation_power? do
        push_event(socket, "generation_power:update", %{
          target_id: "device-generation-power-chart",
          payload: generation_power_chart,
          reset_legend: device_changed?
        })
      else
        socket
      end
    else
      socket
    end
  end

  defp refresh_bucketed_live_telemetry(socket, device, %TimeRange{} = fresh_range) do
    %{
      bucket_spec: bucket_spec,
      points: points,
      generation_points: generation_points,
      capabilities: range_caps
    } =
      Energy.list_telemetry_series(device.id, fresh_range.from_utc, fresh_range.to_utc,
        end_exclusive?: fresh_range.end_exclusive?
      )

    merged_caps =
      merge_capabilities(range_caps, reading_capabilities(socket.assigns.latest_reading))

    resolved_role = Device.resolve_role(device, merged_caps)

    show_generation_power? =
      socket.assigns.show_generation_power? or resolved_role in [:bidirectional, :generation]

    show_energy_chart? =
      socket.assigns.show_energy_chart? or show_generation_power? or merged_caps.has_phase_con?

    gen_vs_con_chart =
      if show_energy_chart? do
        Energy.generation_vs_consumption(fresh_range, device_id: device.id)
      else
        socket.assigns.gen_vs_con_chart
      end

    generation_power_chart =
      if show_generation_power? do
        AnalyticsCharts.build_generation_power_from_points(
          generation_points,
          fresh_range,
          bucket_spec,
          device_count: 1,
          role: resolved_role
        )
      else
        socket.assigns.generation_power_chart
      end

    socket =
      socket
      |> assign(:time_range, fresh_range)
      |> assign(:bucket_spec, bucket_spec)
      |> assign(:chart_points, points)
      |> assign(:resolved_role, resolved_role)
      |> assign(:gen_vs_con_chart, gen_vs_con_chart)
      |> assign(:generation_power_chart, generation_power_chart)
      |> assign(:show_energy_chart?, show_energy_chart?)
      |> assign(:show_generation_power?, show_generation_power?)

    if connected?(socket) do
      socket =
        push_event(socket, "telemetry:series", %{
          device_id: device.id,
          from_ms: DateTime.to_unix(fresh_range.from_utc, :millisecond),
          to_ms: DateTime.to_unix(fresh_range.to_utc, :millisecond),
          window_seconds: TimeRange.span_seconds(fresh_range),
          pinned: fresh_range.pinned?,
          preset: fresh_range.preset,
          bucket_seconds: bucket_spec.bucket_seconds,
          bucket_label: bucket_spec.label,
          timezone: fresh_range.timezone,
          reset_legend: false,
          live_refresh: true,
          points: points
        })

      socket =
        if show_energy_chart? do
          push_event(socket, "gen_vs_con:update", %{
            target_id: "device-gen-vs-con-chart",
            payload: gen_vs_con_chart,
            reset_legend: false,
            live_refresh: true
          })
        else
          socket
        end

      if show_generation_power? do
        push_event(socket, "generation_power:update", %{
          target_id: "device-generation-power-chart",
          payload: generation_power_chart,
          reset_legend: false,
          live_refresh: true
        })
      else
        socket
      end
    else
      socket
    end
  end

  defp schedule_debounced_refresh(%{assigns: %{live_refresh_timer_ref: ref}} = socket)
       when is_reference(ref),
       do: socket

  defp schedule_debounced_refresh(socket) do
    delay =
      Application.get_env(:trivoltex, :dashboard_live_debounce_ms, @default_live_debounce_ms)

    ref = Process.send_after(self(), :flush_live_refresh, delay)
    assign(socket, :live_refresh_timer_ref, ref)
  end

  defp cancel_live_refresh_timer(%{assigns: %{live_refresh_timer_ref: ref}} = socket)
       when is_reference(ref) do
    Process.cancel_timer(ref)
    assign(socket, :live_refresh_timer_ref, nil)
  end

  defp cancel_live_refresh_timer(socket), do: socket

  defp refresh_live_range(%TimeRange{mode: :preset, preset: preset, timezone: tz}) do
    TimeRange.build_preset(preset, tz, DateTime.utc_now(), false)
  end

  defp refresh_live_range(%TimeRange{mode: :date, date: date, timezone: tz}) do
    TimeRange.build_date(date, tz, DateTime.utc_now(), false)
  end

  defp refresh_live_range(%TimeRange{} = range), do: range

  defp reading_capabilities(nil) do
    %{
      has_ept_g?: false,
      has_ept_c?: false,
      has_ept?: false,
      has_phase_gen?: false,
      has_phase_con?: false
    }
  end

  defp reading_capabilities(%Reading{} = r) do
    %{
      has_ept_g?: not is_nil(r.ept_g),
      has_ept_c?: not is_nil(r.ept_c),
      has_ept?: not is_nil(r.ept),
      has_phase_gen?: not is_nil(r.epa_g) or not is_nil(r.epb_g) or not is_nil(r.epc_g),
      has_phase_con?:
        not is_nil(r.epa_c) or not is_nil(r.epb_c) or not is_nil(r.epc_c) or
          not is_nil(r.epa) or not is_nil(r.epb) or not is_nil(r.epc)
    }
  end

  defp merge_capabilities(a, b) do
    %{
      has_ept_g?: a.has_ept_g? or b.has_ept_g?,
      has_ept_c?: a.has_ept_c? or b.has_ept_c?,
      has_ept?: a.has_ept? or b.has_ept?,
      has_phase_gen?: a.has_phase_gen? or b.has_phase_gen?,
      has_phase_con?: a.has_phase_con? or b.has_phase_con?
    }
  end

  defp live_generation_sample(:generation, %Reading{pt: pt, qt: qt}) do
    active_w = if is_number(pt), do: Float.round(abs(pt * 1.0), 2), else: nil
    reactive_var = if is_number(qt), do: Float.round(qt * 1.0, 2), else: nil
    {active_w, reactive_var}
  end

  defp live_generation_sample(_, %Reading{pt: pt, qt: qt}) do
    active_w = if is_number(pt), do: Float.round(max(-pt * 1.0, 0.0), 2), else: nil

    reactive_var =
      if is_number(pt) and pt < 0 and is_number(qt), do: Float.round(qt * 1.0, 2), else: nil

    {active_w, reactive_var}
  end

  defp maybe_sync_url(socket, nil, _time_range, _needs_sync?), do: socket

  defp maybe_sync_url(socket, device, time_range, needs_sync?) do
    if connected?(socket) and needs_sync? do
      push_patch(socket, to: dashboard_path(device.id, time_range), replace: true)
    else
      socket
    end
  end

  defp dashboard_export_path(%Device{id: device_id}, %TimeRange{} = time_range) do
    ~p"/exports/readings.csv?#{CsvExport.query_params(time_range, device_id: device_id)}"
  end

  defp dashboard_inspected_spec(%{inspected_chart: nil}), do: nil
  defp dashboard_inspected_spec(%{selected_device: nil}), do: nil

  defp dashboard_inspected_spec(assigns) do
    device = assigns.selected_device
    meters = [%{name: device.name, ref: device.ref}]
    bucket_label = translate_bucket_label(assigns.bucket_spec.label)
    range_label = assigns.time_range.range_label
    inactive_v = assigns.settings.inactive_phase_voltage_v

    effective_points =
      append_latest_raw_point(
        assigns.chart_points,
        assigns.latest_reading,
        assigns.bucket_spec.mode,
        assigns.time_range.pinned?
      )

    case assigns.inspected_chart do
      "power-trend-chart" ->
        build_telemetry_power_spec(
          "power-trend-chart",
          effective_points,
          bucket_label: bucket_label,
          range_label: range_label,
          meters: meters,
          inactive_voltage_v: inactive_v
        )

      "voltage-trend-chart" ->
        build_telemetry_secondary_spec(
          "voltage-trend-chart",
          assigns.secondary_chart_metric,
          effective_points,
          bucket_label: bucket_label,
          range_label: range_label,
          meters: meters,
          inactive_voltage_v: inactive_v
        )

      "device-gen-vs-con-chart" ->
        build_gen_vs_con_spec(
          "device-gen-vs-con-chart",
          assigns.gen_vs_con_chart,
          range_label: range_label,
          meters: meters
        )

      "device-generation-power-chart" ->
        build_generation_power_spec(
          "device-generation-power-chart",
          assigns.generation_power_chart,
          bucket_label: bucket_label,
          range_label: range_label,
          meters: meters
        )

      _ ->
        nil
    end
  end

  defp append_latest_raw_point(points, %Reading{} = reading, :raw, false) do
    latest_pt = Telemetry.reading_to_point(reading)

    case List.last(points) do
      %{t: last_t} when is_integer(last_t) and latest_pt.t <= last_t -> points
      _ -> points ++ [latest_pt]
    end
  end

  defp append_latest_raw_point(points, _reading, _mode, _pinned?), do: points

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
    settings = socket.assigns.settings

    socket
    |> assign(:power_direction, Telemetry.power_direction(reading))
    |> assign(:energy_summary, Telemetry.energy_summary(reading))
    |> assign(
      :phase_matrix,
      Telemetry.phase_matrix(reading,
        pf_threshold: settings.pf_threshold,
        inactive_voltage_v: settings.inactive_phase_voltage_v
      )
    )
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

  defp active_power_panel_title(:bidirectional), do: gettext("Net Active Power")
  defp active_power_panel_title(:generation), do: gettext("Active Generation Power")
  defp active_power_panel_title(_), do: gettext("Consumed Active Power")

  defp energy_totals_panel_title(:bidirectional), do: gettext("Energy Totals")
  defp energy_totals_panel_title(:generation), do: gettext("Total Generated Energy")
  defp energy_totals_panel_title(_), do: gettext("Total Consumed Energy")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_nav={:dashboard} wide={true}>
      <div class="space-y-5">
        <%!-- Sticky Telemetry Control Bar --%>
        <div class="md:sticky md:top-14 md:z-30 -mx-2 bg-[var(--tv-canvas)] px-2 md:-mt-2.5 md:pt-2.5 pb-1">
          <section
            id="telemetry-control-bar"
            aria-label={gettext("Meter selection and time range")}
            class="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] px-4 py-3"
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
                            <span
                              :if={device.description && device.description != ""}
                              class="truncate"
                            >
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
                <div class="hidden items-center gap-2 text-xs text-[var(--tv-ink-muted)] 2xl:flex">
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
              <%!-- Unified Datadog-Style Time Range Dropdown --%>
              <.time_range_bar
                id="dashboard-time-range"
                time_range={@time_range}
                presets={@presets}
                picker_open={@range_picker_open}
                range_form={@range_form}
                range_error={@range_error}
                align="right"
              />

              <%!-- Export Raw Period Data to CSV --%>
              <a
                :if={@selected_device}
                id="dashboard-export-csv-btn"
                href={dashboard_export_path(@selected_device, @time_range)}
                download
                title={gettext("Download raw readings for this period as CSV")}
                class="inline-flex cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-2.5 py-1.5 text-xs font-medium text-[var(--tv-ink-secondary)] transition-colors duration-150 hover:border-[var(--tv-border-strong)] hover:bg-[var(--tv-surface-hover)] hover:text-[var(--tv-ink)]"
              >
                <.icon name="hero-arrow-down-tray-micro" class="size-3.5 shrink-0" />
                <span>{gettext("Export CSV")}</span>
              </a>

              <%!-- Diagnostics Slide-Over Drawer Trigger (auto-hidden when all diagnostic registers are nil) --%>
              <button
                :if={@secondary_groups != []}
                type="button"
                id="diagnostics-drawer-trigger"
                phx-click="toggle_diagnostics"
                aria-haspopup="dialog"
                aria-expanded={to_string(@diagnostics_open)}
                class={[
                  "inline-flex cursor-pointer items-center gap-1.5 whitespace-nowrap rounded-md border px-2.5 py-1.5 text-xs font-medium transition-colors duration-150",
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
        </div>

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
              <%!-- Active Power (pt) --%>
              <div id="net-power-panel" class="flex flex-col justify-between p-5 lg:col-span-5">
                <div class="flex items-center justify-between gap-3">
                  <h1 class="flex items-baseline gap-1.5 text-sm font-semibold text-[var(--tv-ink)]">
                    <span>{active_power_panel_title(@resolved_role)}</span>
                    <span class="tv-mono text-[10px] font-normal text-[var(--tv-ink-muted)]">pt</span>
                  </h1>
                  <.power_direction_badge direction={@power_direction} />
                </div>

                <% {pt_val, pt_unit} = Telemetry.format_power(@latest_reading.pt) %>
                <% phase_powers = phase_active_powers(@phase_matrix, @latest_reading) %>
                <div class="mt-4 flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between sm:gap-5">
                  <div class="flex shrink-0 items-baseline gap-2">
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

                  <dl
                    :if={phase_powers != []}
                    id="metric-phase-powers"
                    aria-label={gettext("Per-phase active power")}
                    class="divide-y divide-[var(--tv-border)]/70 border-t border-[var(--tv-border)] pt-3 text-xs sm:min-w-[192px] sm:border-t-0 sm:border-l sm:pt-0 sm:pl-5"
                  >
                    <div
                      :for={phase <- phase_powers}
                      id={"metric-#{phase.code}"}
                      class={[
                        "flex items-center justify-between gap-4 py-1.5 first:pt-0 last:pb-0",
                        not phase.active? && "opacity-50"
                      ]}
                    >
                      <dt class="flex items-center gap-2">
                        <span
                          class="size-1.5 shrink-0 rounded-full"
                          style={"background-color: #{if(phase.active?, do: phase_css_var(phase.key), else: "var(--tv-ink-muted)")}"}
                        />
                        <span class="tv-mono text-[11px] font-semibold text-[var(--tv-ink-secondary)]">
                          {phase.code}
                        </span>
                        <span class="tv-mono text-[10px] text-[var(--tv-ink-muted)]">
                          {phase.short}
                        </span>
                      </dt>
                      <% {p_val, p_unit} = Telemetry.format_power(phase.value) %>
                      <dd class={[
                        "tv-mono whitespace-nowrap text-xs font-semibold",
                        cond do
                          not phase.active? -> "text-[var(--tv-ink-muted)]"
                          phase.value < 0 -> "text-[var(--tv-export)]"
                          true -> "text-[var(--tv-ink)]"
                        end
                      ]}>
                        <span>{p_val}</span>
                        <span class="ml-0.5 text-[11px] font-normal text-[var(--tv-ink-muted)]">
                          {p_unit}
                        </span>
                      </dd>
                    </div>
                  </dl>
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

              <%!-- Energy Totals (Period Rollups: Today, This Month/Cycle, Last Month/Cycle + Odometer) --%>
              <div id="energy-totals-panel" class="flex flex-col justify-between p-5 lg:col-span-4">
                <div class="flex items-center justify-between gap-2">
                  <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                    {energy_totals_panel_title(@resolved_role)}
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

                <% export_rate = Settings.effective_export_rate(@settings) %>
                <% import_rate = @settings.import_rate %>
                <% this_cycle_label =
                  if(@settings.billing_cycle_day == 1,
                    do: gettext("This Month"),
                    else: gettext("This Cycle")
                  ) %>
                <% last_cycle_label =
                  if(@settings.billing_cycle_day == 1,
                    do: gettext("Last Month"),
                    else: gettext("Last Cycle")
                  ) %>

                <%= case @energy_summary do %>
                  <% %{
                    mode: :bidirectional,
                    consumed: consumed,
                    generated: generated,
                    net_direction: net_direction,
                    net_magnitude: net_magnitude,
                    net_basis: net_basis
                  } -> %>
                    <%!-- Primary: Today & This Month / Cycle --%>
                    <div class="mt-3.5 grid grid-cols-2 gap-3.5">
                      <div id="energy-rollup-today" class="space-y-2">
                        <div class="text-[11px] font-semibold uppercase tracking-wider text-[var(--tv-ink-muted)]">
                          {gettext("Today")}
                        </div>
                        <div class="space-y-1.5">
                          <div>
                            <div class="flex items-baseline gap-1">
                              <.icon
                                name="hero-arrow-up-right-micro"
                                class="size-3 shrink-0 self-center text-[var(--tv-export)]"
                              />
                              <span class="tv-mono text-lg font-semibold tracking-[-0.02em] text-[var(--tv-export)] leading-none">
                                {Telemetry.format_number(@period_rollups.today.exported_kwh, 2)}
                              </span>
                              <span class="tv-mono text-[11px] text-[var(--tv-ink-secondary)]">
                                kWh
                              </span>
                            </div>
                            <div
                              :if={is_number(@period_rollups.today.exported_kwh)}
                              class="tv-mono pl-4 text-[11px] text-[var(--tv-ink-muted)]"
                            >
                              {gettext("Est. %{amount}",
                                amount:
                                  Settings.format_currency(
                                    Settings.estimate_cost(
                                      @period_rollups.today.exported_kwh,
                                      export_rate
                                    ),
                                    @settings
                                  )
                              )}
                            </div>
                          </div>
                          <div>
                            <div class="flex items-baseline gap-1">
                              <.icon
                                name="hero-arrow-down-left-micro"
                                class="size-3 shrink-0 self-center text-[var(--tv-warn)]"
                              />
                              <span class="tv-mono text-lg font-semibold tracking-[-0.02em] text-[var(--tv-ink)] leading-none">
                                {Telemetry.format_number(@period_rollups.today.imported_kwh, 2)}
                              </span>
                              <span class="tv-mono text-[11px] text-[var(--tv-ink-secondary)]">
                                kWh
                              </span>
                            </div>
                            <div
                              :if={is_number(@period_rollups.today.imported_kwh)}
                              class="tv-mono pl-4 text-[11px] text-[var(--tv-ink-muted)]"
                            >
                              {gettext("Est. %{amount}",
                                amount:
                                  Settings.format_currency(
                                    Settings.estimate_cost(
                                      @period_rollups.today.imported_kwh,
                                      import_rate
                                    ),
                                    @settings
                                  )
                              )}
                            </div>
                          </div>
                        </div>
                      </div>

                      <div id="energy-rollup-this-cycle" class="space-y-2">
                        <div class="text-[11px] font-semibold uppercase tracking-wider text-[var(--tv-ink-muted)]">
                          {this_cycle_label}
                        </div>
                        <div class="space-y-1.5">
                          <div>
                            <div class="flex items-baseline gap-1">
                              <.icon
                                name="hero-arrow-up-right-micro"
                                class="size-3 shrink-0 self-center text-[var(--tv-export)]"
                              />
                              <span class="tv-mono text-lg font-semibold tracking-[-0.02em] text-[var(--tv-export)] leading-none">
                                {Telemetry.format_number(@period_rollups.this_cycle.exported_kwh, 2)}
                              </span>
                              <span class="tv-mono text-[11px] text-[var(--tv-ink-secondary)]">
                                kWh
                              </span>
                            </div>
                            <div
                              :if={is_number(@period_rollups.this_cycle.exported_kwh)}
                              class="tv-mono pl-4 text-[11px] text-[var(--tv-ink-muted)]"
                            >
                              {gettext("Est. %{amount}",
                                amount:
                                  Settings.format_currency(
                                    Settings.estimate_cost(
                                      @period_rollups.this_cycle.exported_kwh,
                                      export_rate
                                    ),
                                    @settings
                                  )
                              )}
                            </div>
                          </div>
                          <div>
                            <div class="flex items-baseline gap-1">
                              <.icon
                                name="hero-arrow-down-left-micro"
                                class="size-3 shrink-0 self-center text-[var(--tv-warn)]"
                              />
                              <span class="tv-mono text-lg font-semibold tracking-[-0.02em] text-[var(--tv-ink)] leading-none">
                                {Telemetry.format_number(@period_rollups.this_cycle.imported_kwh, 2)}
                              </span>
                              <span class="tv-mono text-[11px] text-[var(--tv-ink-secondary)]">
                                kWh
                              </span>
                            </div>
                            <div
                              :if={is_number(@period_rollups.this_cycle.imported_kwh)}
                              class="tv-mono pl-4 text-[11px] text-[var(--tv-ink-muted)]"
                            >
                              {gettext("Est. %{amount}",
                                amount:
                                  Settings.format_currency(
                                    Settings.estimate_cost(
                                      @period_rollups.this_cycle.imported_kwh,
                                      import_rate
                                    ),
                                    @settings
                                  )
                              )}
                            </div>
                          </div>
                        </div>
                      </div>
                    </div>

                    <%!-- Secondary: Last Month / Cycle & Lifetime Odometer --%>
                    <div class="mt-4 space-y-1.5 border-t border-[var(--tv-border)] pt-2.5 text-[11px]">
                      <div
                        id="energy-rollup-last-cycle"
                        class="flex items-center justify-between gap-2 text-[var(--tv-ink-secondary)]"
                      >
                        <span class="text-[var(--tv-ink-muted)]">{last_cycle_label}</span>
                        <%= if @period_rollups.last_cycle.has_readings? and
                              (is_number(@period_rollups.last_cycle.exported_kwh) or
                                 is_number(@period_rollups.last_cycle.imported_kwh)) do %>
                          <span class="tv-mono flex items-center gap-2 font-medium">
                            <span class="text-[var(--tv-export)]">
                              ↑ {Telemetry.format_number(
                                @period_rollups.last_cycle.exported_kwh,
                                1
                              )}
                            </span>
                            <span class="text-[var(--tv-ink)]">
                              ↓ {Telemetry.format_number(
                                @period_rollups.last_cycle.imported_kwh,
                                1
                              )} kWh
                            </span>
                          </span>
                        <% else %>
                          <span class="tv-mono text-[var(--tv-ink-muted)]">—</span>
                        <% end %>
                      </div>

                      <div class="flex items-center justify-between gap-2 text-[var(--tv-ink-muted)]">
                        <span>{gettext("Odometer")}</span>
                        <span class="tv-mono flex items-center gap-2">
                          <span id="metric-ept-g" class="text-[var(--tv-export)]">
                            ↑ {Telemetry.format_number(generated, 1)}
                          </span>
                          <span id="metric-ept-c" class="text-[var(--tv-ink-secondary)]">
                            ↓ {Telemetry.format_number(consumed, 1)} kWh
                          </span>
                        </span>
                      </div>

                      <div
                        id="metric-energy-net"
                        class="flex items-center justify-between gap-2"
                      >
                        <div class="flex items-baseline gap-1">
                          <%= case net_direction do %>
                            <% :export -> %>
                              <span class="font-medium text-[var(--tv-export)]">
                                {gettext("Net Export")}
                              </span>
                            <% :import -> %>
                              <span class="font-medium text-[var(--tv-import)]">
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
                          <span
                            :if={net_basis}
                            class="tv-mono text-[10px] text-[var(--tv-ink-muted)]"
                          >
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
                    </div>
                  <% %{mode: :total, total: total} -> %>
                    <%!-- Primary: Today & This Month / Cycle Consumed --%>
                    <div class="mt-3.5 grid grid-cols-2 gap-3.5">
                      <div id="energy-rollup-today">
                        <div class="text-[11px] font-semibold uppercase tracking-wider text-[var(--tv-ink-muted)]">
                          {gettext("Today")}
                        </div>
                        <div class="mt-1.5 flex items-baseline gap-1">
                          <span class="tv-mono text-2xl font-semibold tracking-[-0.02em] text-[var(--tv-ink)] leading-none">
                            {Telemetry.format_number(@period_rollups.today.consumed_kwh, 2)}
                          </span>
                          <span class="tv-mono text-xs text-[var(--tv-ink-secondary)]">kWh</span>
                        </div>
                        <div
                          :if={is_number(@period_rollups.today.consumed_kwh)}
                          class="tv-mono mt-1 text-xs text-[var(--tv-ink-muted)]"
                        >
                          {gettext("Est. %{amount}",
                            amount:
                              Settings.format_currency(
                                Settings.estimate_cost(
                                  @period_rollups.today.consumed_kwh,
                                  import_rate
                                ),
                                @settings
                              )
                          )}
                        </div>
                      </div>

                      <div id="energy-rollup-this-cycle">
                        <div class="text-[11px] font-semibold uppercase tracking-wider text-[var(--tv-ink-muted)]">
                          {this_cycle_label}
                        </div>
                        <div class="mt-1.5 flex items-baseline gap-1">
                          <span class="tv-mono text-2xl font-semibold tracking-[-0.02em] text-[var(--tv-ink)] leading-none">
                            {Telemetry.format_number(@period_rollups.this_cycle.consumed_kwh, 2)}
                          </span>
                          <span class="tv-mono text-xs text-[var(--tv-ink-secondary)]">kWh</span>
                        </div>
                        <div
                          :if={is_number(@period_rollups.this_cycle.consumed_kwh)}
                          class="tv-mono mt-1 text-xs text-[var(--tv-ink-muted)]"
                        >
                          {gettext("Est. %{amount}",
                            amount:
                              Settings.format_currency(
                                Settings.estimate_cost(
                                  @period_rollups.this_cycle.consumed_kwh,
                                  import_rate
                                ),
                                @settings
                              )
                          )}
                        </div>
                      </div>
                    </div>

                    <%!-- Secondary: Last Month / Cycle & Lifetime Odometer --%>
                    <div class="mt-4 space-y-1.5 border-t border-[var(--tv-border)] pt-2.5 text-[11px]">
                      <div
                        id="energy-rollup-last-cycle"
                        class="flex items-center justify-between gap-2 text-[var(--tv-ink-secondary)]"
                      >
                        <span class="text-[var(--tv-ink-muted)]">{last_cycle_label}</span>
                        <%= if @period_rollups.last_cycle.has_readings? and
                              is_number(@period_rollups.last_cycle.consumed_kwh) do %>
                          <span class="tv-mono font-medium text-[var(--tv-ink)]">
                            {Telemetry.format_number(@period_rollups.last_cycle.consumed_kwh, 2)} kWh
                            <span class="text-[var(--tv-ink-muted)]">
                              · {Settings.format_currency(
                                Settings.estimate_cost(
                                  @period_rollups.last_cycle.consumed_kwh,
                                  import_rate
                                ),
                                @settings
                              )}
                            </span>
                          </span>
                        <% else %>
                          <span class="tv-mono text-[var(--tv-ink-muted)]">—</span>
                        <% end %>
                      </div>

                      <div
                        id="metric-ept-total"
                        class="flex items-center justify-between gap-2 text-[var(--tv-ink-muted)]"
                      >
                        <span>{gettext("Odometer")}</span>
                        <span class="tv-mono font-medium text-[var(--tv-ink-secondary)]">
                          {Telemetry.format_number(total, 2)} kWh
                        </span>
                      </div>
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
                  <%!-- System Power Factor (pft, evaluated by magnitude |pft| < settings.pf_threshold) --%>
                  <% low_pft? =
                    Telemetry.low_power_factor?(@latest_reading.pft, @settings.pf_threshold) %>
                  <% exporting_pft? = Telemetry.exporting_power_factor?(@latest_reading.pft) %>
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
                    <dd class="flex items-center gap-1.5">
                      <span
                        :if={exporting_pft?}
                        id="pft-export-badge"
                        class="inline-flex items-center rounded border border-[var(--tv-export-border)] bg-[var(--tv-export-soft)] px-1.5 py-0.5 text-[10px] font-semibold text-[var(--tv-export)]"
                      >
                        {gettext("Export")}
                      </span>
                      <span
                        :if={low_pft?}
                        id="pft-warning-badge"
                        class="inline-flex items-center gap-1 rounded border border-[var(--tv-warn-border)] bg-[var(--tv-surface)] px-1.5 py-0.5 text-[11px] font-semibold text-[var(--tv-warn)]"
                      >
                        <.icon name="hero-exclamation-triangle-micro" class="size-3.5" />
                        <span>&lt; {Telemetry.format_number(@settings.pf_threshold, 2)}</span>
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
                  <div class="flex items-center gap-2 text-xs text-[var(--tv-ink-muted)]">
                    <span class="tv-mono">W / kW</span>
                    <.chart_inspect_button
                      chart_id="power-trend-chart"
                      active={@inspected_chart == "power-trend-chart"}
                    />
                  </div>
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
                  data-settings={Jason.encode!(Settings.to_chart_payload(@settings))}
                  data-initial-points={Jason.encode!(@chart_points)}
                  data-i18n={Jason.encode!(chart_i18n())}
                />
              </div>

              <div class="rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4 sm:p-5">
                <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
                  <div class="flex items-center gap-2">
                    <h2 id="secondary-chart-title" class="text-sm font-semibold text-[var(--tv-ink)]">
                      {secondary_chart_title(@secondary_chart_metric)}
                    </h2>
                    <span
                      id="voltage-bucket-badge"
                      class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-secondary)]"
                    >
                      {translate_bucket_label(@bucket_spec.label)}
                    </span>
                  </div>
                  <div class="flex items-center gap-2.5">
                    <div
                      id="chart-metric-switcher"
                      role="group"
                      aria-label={gettext("Chart metric")}
                      class="inline-flex items-center rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] p-0.5 text-[11px] font-medium"
                    >
                      <button
                        type="button"
                        id="chart-metric-voltage"
                        phx-click="select_secondary_metric"
                        phx-value-metric="voltage"
                        aria-pressed={to_string(@secondary_chart_metric == "voltage")}
                        class={[
                          "cursor-pointer rounded-[4px] px-2 py-0.5 transition-colors duration-150",
                          if(@secondary_chart_metric == "voltage",
                            do: "bg-[var(--tv-surface)] text-[var(--tv-ink)] shadow-xs",
                            else: "text-[var(--tv-ink-muted)] hover:text-[var(--tv-ink)]"
                          )
                        ]}
                      >
                        {gettext("Voltage")}
                      </button>
                      <button
                        type="button"
                        id="chart-metric-current"
                        phx-click="select_secondary_metric"
                        phx-value-metric="current"
                        aria-pressed={to_string(@secondary_chart_metric == "current")}
                        class={[
                          "cursor-pointer rounded-[4px] px-2 py-0.5 transition-colors duration-150",
                          if(@secondary_chart_metric == "current",
                            do: "bg-[var(--tv-surface)] text-[var(--tv-ink)] shadow-xs",
                            else: "text-[var(--tv-ink-muted)] hover:text-[var(--tv-ink)]"
                          )
                        ]}
                      >
                        {gettext("Current")}
                      </button>
                      <button
                        type="button"
                        id="chart-metric-pf"
                        phx-click="select_secondary_metric"
                        phx-value-metric="pf"
                        aria-pressed={to_string(@secondary_chart_metric == "pf")}
                        class={[
                          "cursor-pointer rounded-[4px] px-2 py-0.5 transition-colors duration-150",
                          if(@secondary_chart_metric == "pf",
                            do: "bg-[var(--tv-surface)] text-[var(--tv-ink)] shadow-xs",
                            else: "text-[var(--tv-ink-muted)] hover:text-[var(--tv-ink)]"
                          )
                        ]}
                      >
                        {gettext("PF")}
                      </button>
                    </div>
                    <span id="secondary-chart-unit" class="tv-mono text-xs text-[var(--tv-ink-muted)]">
                      {secondary_chart_unit(@secondary_chart_metric)}
                    </span>
                    <.chart_inspect_button
                      chart_id="voltage-trend-chart"
                      active={@inspected_chart == "voltage-trend-chart"}
                    />
                  </div>
                </div>
                <div
                  id="voltage-trend-chart"
                  phx-hook="TelemetryChart"
                  phx-update="ignore"
                  data-chart-kind={@secondary_chart_metric}
                  data-device-id={@selected_device.id}
                  data-from-ms={DateTime.to_unix(@time_range.from_utc, :millisecond)}
                  data-to-ms={DateTime.to_unix(@time_range.to_utc, :millisecond)}
                  data-pinned={to_string(@time_range.pinned?)}
                  data-preset={@time_range.preset || ""}
                  data-bucket-seconds={@bucket_spec.bucket_seconds}
                  data-timezone={@time_range.timezone}
                  data-window-seconds={TimeRange.span_seconds(@time_range)}
                  data-settings={Jason.encode!(Settings.to_chart_payload(@settings))}
                  data-initial-points={Jason.encode!(@chart_points)}
                  data-i18n={Jason.encode!(chart_i18n())}
                />
              </div>
            </section>

            <%!-- Row 2: Energy (kWh — Comparison & Per-Phase) & Generation Active/Reactive Power --%>
            <div
              :if={@show_energy_chart? or @show_generation_power?}
              class={[
                "grid grid-cols-1 gap-5",
                (@show_energy_chart? and @show_generation_power?) && "lg:grid-cols-2"
              ]}
            >
              <.generation_vs_consumption_chart
                :if={@show_energy_chart?}
                id="device-gen-vs-con-chart"
                payload={@gen_vs_con_chart}
                range_label={@time_range.range_label}
                sync_group="dashboard"
                inspected_chart={@inspected_chart}
              />

              <.generation_power_chart
                :if={@show_generation_power?}
                id="device-generation-power-chart"
                payload={@generation_power_chart}
                bucket_label={translate_bucket_label(@bucket_spec.label)}
                range_label={@time_range.range_label}
                device_count={1}
                sync_group="dashboard"
                inspected_chart={@inspected_chart}
              />
            </div>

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

              <% show_phase_today? = has_phase_energy?(@latest_reading, @period_rollups) %>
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
                        <th
                          :if={show_phase_today?}
                          id="phase-col-today"
                          class="px-3 py-2.5 text-right sm:px-5"
                        >
                          {gettext("Today")}
                        </th>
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
                          <span class="inline-flex items-center justify-end gap-1.5">
                            <span
                              :if={phase.exporting_pf?}
                              class="rounded border border-[var(--tv-export-border)] bg-[var(--tv-export-soft)] px-1 py-px text-[10px] font-semibold text-[var(--tv-export)]"
                            >
                              {gettext("Exp")}
                            </span>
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
                          </span>
                        </td>

                        <td class="tv-mono whitespace-nowrap px-3 py-2.5 text-right text-xs text-[var(--tv-ink-secondary)] sm:px-5 sm:py-3">
                          {if(is_number(phase.load_share_pct),
                            do: "#{Telemetry.format_number(phase.load_share_pct, 1)}%",
                            else: "—"
                          )}
                        </td>

                        <td
                          :if={show_phase_today?}
                          id={"phase-today-#{phase.key}"}
                          class="tv-mono whitespace-nowrap px-3 py-2.5 text-right sm:px-5 sm:py-3"
                        >
                          <% phase_kwh = Map.get(@period_rollups.today.phases, phase.key) %>
                          <%= if is_number(phase_kwh) do %>
                            <div class="font-medium text-[var(--tv-ink)]">
                              {Telemetry.format_number(phase_kwh, 2)} kWh
                            </div>
                            <div class="text-[10px] text-[var(--tv-ink-muted)]">
                              {Settings.format_currency(
                                Settings.estimate_cost(phase_kwh, @settings.import_rate),
                                @settings
                              )}
                            </div>
                          <% else %>
                            <span class="text-[var(--tv-ink-muted)]">—</span>
                          <% end %>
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
                          <% total_low_pf? =
                            Telemetry.low_power_factor?(@latest_reading.pft, @settings.pf_threshold) %>
                          <% total_exporting_pf? =
                            Telemetry.exporting_power_factor?(@latest_reading.pft) %>
                          <span class="inline-flex items-center justify-end gap-1.5">
                            <span
                              :if={total_exporting_pf?}
                              class="rounded border border-[var(--tv-export-border)] bg-[var(--tv-export-soft)] px-1 py-px text-[10px] font-semibold text-[var(--tv-export)]"
                            >
                              {gettext("Exp")}
                            </span>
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
                          </span>
                        </td>

                        <td class="tv-mono whitespace-nowrap px-3 py-2.5 text-right text-xs font-semibold text-[var(--tv-ink-secondary)] sm:px-5 sm:py-3">
                          {if(Enum.any?(@phase_matrix.active_phases, &is_number(&1.load_share_pct)),
                            do: "100%",
                            else: "—"
                          )}
                        </td>

                        <td
                          :if={show_phase_today?}
                          id="phase-today-total"
                          class="tv-mono whitespace-nowrap px-3 py-2.5 text-right sm:px-5 sm:py-3"
                        >
                          <% total_today_kwh = total_phase_today_kwh(@period_rollups) %>
                          <%= if is_number(total_today_kwh) do %>
                            <div class="font-semibold text-[var(--tv-ink)]">
                              {Telemetry.format_number(total_today_kwh, 2)} kWh
                            </div>
                            <div class="text-[10px] text-[var(--tv-ink-muted)]">
                              {Settings.format_currency(
                                Settings.estimate_cost(
                                  total_today_kwh,
                                  @settings.import_rate
                                ),
                                @settings
                              )}
                            </div>
                          <% else %>
                            <span class="text-[var(--tv-ink-muted)]">—</span>
                          <% end %>
                        </td>
                      </tr>
                    </tfoot>
                  </table>
                </div>
              <% else %>
                <div class="px-5 py-6 text-sm text-[var(--tv-ink-muted)]">
                  {gettext(
                    "No energized phase channels detected (all phase RMS voltages are below %{cutoff} V or unreported).",
                    cutoff: Telemetry.format_number(@settings.inactive_phase_voltage_v, 1)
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
                        {gettext("Inactive channels (< %{cutoff} V):",
                          cutoff: Telemetry.format_number(@settings.inactive_phase_voltage_v, 1)
                        )}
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

        <.chart_inspector_drawer
          spec={dashboard_inspected_spec(assigns)}
          tab={@inspector_tab}
          timezone={@timezone}
          export_csv_path={@selected_device && dashboard_export_path(@selected_device, @time_range)}
        />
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

  defp secondary_chart_title("current"), do: gettext("RMS Current Trend")
  defp secondary_chart_title("pf"), do: gettext("Power Factor Trend")
  defp secondary_chart_title(_), do: gettext("RMS Voltage Trend")

  defp secondary_chart_unit("current"), do: "A RMS"
  defp secondary_chart_unit("pf"), do: "|PF|"
  defp secondary_chart_unit(_), do: "V RMS"

  defp has_phase_energy?(%Reading{epa: epa, epb: epb, epc: epc}, period_rollups) do
    period_rollups.today.has_phase_energy? or
      not is_nil(epa) or not is_nil(epb) or not is_nil(epc)
  end

  defp has_phase_energy?(_, period_rollups), do: period_rollups.today.has_phase_energy?

  defp total_phase_today_kwh(period_rollups) do
    cond do
      is_number(period_rollups.today.consumed_kwh) ->
        period_rollups.today.consumed_kwh

      period_rollups.today.has_phase_energy? ->
        period_rollups.today.phases
        |> Map.values()
        |> Enum.filter(&is_number/1)
        |> Enum.sum()
        |> Float.round(4)

      true ->
        nil
    end
  end

  defp phase_active_powers(phase_matrix, %Reading{} = reading) do
    active_lookup =
      phase_matrix.phases
      |> Map.new(fn p -> {p.key, p.active?} end)

    [
      %{
        key: :a,
        code: "pa",
        short: "L1",
        value: reading.pa,
        active?: Map.get(active_lookup, :a, true)
      },
      %{
        key: :b,
        code: "pb",
        short: "L2",
        value: reading.pb,
        active?: Map.get(active_lookup, :b, true)
      },
      %{
        key: :c,
        code: "pc",
        short: "L3",
        value: reading.pc,
        active?: Map.get(active_lookup, :c, true)
      }
    ]
    |> Enum.filter(&is_number(&1.value))
  end

  defp phase_active_powers(_phase_matrix, _reading), do: []

  defp chart_i18n do
    %{
      ariaPower: gettext("Active power time series chart"),
      ariaVoltage: gettext("RMS voltage time series chart"),
      ariaCurrent: gettext("RMS current time series chart"),
      ariaPf: gettext("Power factor time series chart"),
      exportTag: gettext("Export"),
      importTag: gettext("Import"),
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
        ucrms: gettext("Uc (L3)"),
        itrms: gettext("Total It"),
        iarms: gettext("Ia (L1)"),
        ibrms: gettext("Ib (L2)"),
        icrms: gettext("Ic (L3)"),
        pft: gettext("System PF"),
        pfa: gettext("PFa (L1)"),
        pfb: gettext("PFb (L2)"),
        pfc: gettext("PFc (L3)")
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
