defmodule TrivoltexWeb.OverviewLive do
  use TrivoltexWeb, :live_view

  alias Trivoltex.Energy
  alias Trivoltex.Energy.DailyOverview
  alias Trivoltex.Energy.Reading
  alias Trivoltex.Energy.Telemetry

  @default_live_debounce_ms 1_500

  @impl true
  def mount(_params, _session, socket) do
    default_tz = DailyOverview.default_timezone()
    local_today = DailyOverview.local_today(default_tz)
    fleet_total_count = Energy.count_devices("")

    socket =
      socket
      |> assign(:page_title, gettext("Daily Overview"))
      |> assign(:timezone, default_tz)
      |> assign(:local_today, local_today)
      |> assign(:selected_date, local_today)
      |> assign(:explicit_date?, false)
      |> assign(:auto_synced_date?, false)
      |> assign(:viewing_today?, true)
      |> assign(:date_form, to_form(%{"date" => Date.to_iso8601(local_today)}, as: :day))
      |> assign(:fleet_total_count, fleet_total_count)
      |> assign(:devices, [])
      |> assign(:last_reading_at, nil)
      |> assign(:power_chart, empty_power_chart(local_today, default_tz))
      |> assign(:hourly_chart, empty_hourly_chart(local_today, default_tz))
      |> assign(:has_loaded?, false)
      |> assign(:subscribed?, false)
      |> assign(:refresh_timer_ref, nil)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tz = socket.assigns.timezone
    local_today = DailyOverview.local_today(tz)
    {selected_date, has_valid_param?} = DailyOverview.parse_date(params["date"], local_today)

    explicit_date? =
      if socket.assigns.auto_synced_date? do
        false
      else
        has_valid_param?
      end

    needs_url_sync? =
      connected?(socket) and
        (not has_valid_param? or params["date"] != Date.to_iso8601(selected_date))

    date_changed? = socket.assigns.selected_date != selected_date
    should_load? = not socket.assigns.has_loaded? or date_changed?

    socket =
      socket
      |> assign(:local_today, local_today)
      |> assign(:selected_date, selected_date)
      |> assign(:explicit_date?, explicit_date?)
      |> assign(:auto_synced_date?, needs_url_sync?)
      |> assign(:date_form, to_form(%{"date" => Date.to_iso8601(selected_date)}, as: :day))
      |> assign(:page_title, page_title_for(selected_date))
      |> maybe_load_overview(should_load?)
      |> sync_live_subscription()
      |> maybe_sync_url(selected_date, needs_url_sync?)

    {:noreply, socket}
  end

  @impl true
  def handle_event("set_timezone", %{"tz" => raw_tz}, socket) do
    next_tz = DailyOverview.normalize_timezone(raw_tz)
    next_local_today = DailyOverview.local_today(next_tz)

    tz_changed? = next_tz != socket.assigns.timezone
    today_changed? = next_local_today != socket.assigns.local_today

    if tz_changed? or today_changed? do
      socket =
        socket
        |> assign(:timezone, next_tz)
        |> assign(:local_today, next_local_today)

      # If user opened /overview without an explicit ?date=, snap to their true local today
      if not socket.assigns.explicit_date? and socket.assigns.selected_date != next_local_today do
        {:noreply,
         socket
         |> assign(:selected_date, next_local_today)
         |> assign(:date_form, to_form(%{"date" => Date.to_iso8601(next_local_today)}, as: :day))
         |> push_patch(to: overview_path(next_local_today), replace: true)}
      else
        {:noreply,
         socket
         |> load_overview()
         |> sync_live_subscription()}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("step_date", %{"delta" => raw_delta}, socket) do
    case Integer.parse(to_string(raw_delta)) do
      {delta, ""} when delta in [-1, 1] ->
        candidate = Date.add(socket.assigns.selected_date, delta)

        if delta > 0 and Date.compare(candidate, socket.assigns.local_today) == :gt do
          {:noreply, socket}
        else
          {:noreply, push_patch(socket, to: overview_path(candidate))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("go_today", _params, socket) do
    local_today = DailyOverview.local_today(socket.assigns.timezone)
    {:noreply, push_patch(socket, to: overview_path(local_today))}
  end

  def handle_event("pick_date", %{"day" => %{"date" => date_str}}, socket) do
    case Date.from_iso8601(String.trim(date_str)) do
      {:ok, date} ->
        clamped =
          if Date.compare(date, socket.assigns.local_today) == :gt do
            socket.assigns.local_today
          else
            date
          end

        {:noreply, push_patch(socket, to: overview_path(clamped))}

      _ ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:new_reading, %Reading{}}, socket) do
    if socket.assigns.viewing_today? do
      {:noreply, schedule_debounced_refresh(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:flush_live_refresh, socket) do
    socket = assign(socket, :refresh_timer_ref, nil)

    if socket.assigns.viewing_today? do
      {:noreply, load_overview(socket)}
    else
      {:noreply, socket}
    end
  end

  defp maybe_load_overview(socket, false), do: socket
  defp maybe_load_overview(socket, true), do: load_overview(socket)

  defp load_overview(socket) do
    overview =
      Energy.daily_overview(socket.assigns.selected_date, timezone: socket.assigns.timezone)

    fleet_total_count = Energy.count_devices("")

    socket =
      socket
      |> assign(:timezone, overview.timezone)
      |> assign(:local_today, overview.local_today)
      |> assign(:viewing_today?, overview.viewing_today?)
      |> assign(:fleet_total_count, fleet_total_count)
      |> assign(:devices, overview.devices)
      |> assign(:last_reading_at, overview.last_reading_at)
      |> assign(:power_chart, overview.power_chart)
      |> assign(:hourly_chart, overview.hourly_chart)
      |> assign(:has_loaded?, true)

    if connected?(socket) do
      push_event(socket, "overview:update", %{
        power_chart: overview.power_chart,
        hourly_chart: overview.hourly_chart
      })
    else
      socket
    end
  end

  defp sync_live_subscription(socket) do
    cond do
      not connected?(socket) ->
        socket

      socket.assigns.viewing_today? and not socket.assigns.subscribed? ->
        :ok = Energy.subscribe_readings()
        assign(socket, :subscribed?, true)

      not socket.assigns.viewing_today? and socket.assigns.subscribed? ->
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
    # Burst coalescing: a refresh is already pending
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

  defp maybe_sync_url(socket, date, true) do
    push_patch(socket, to: overview_path(date), replace: true)
  end

  defp maybe_sync_url(socket, _date, false), do: socket

  defp overview_path(%Date{} = date) do
    ~p"/?#{[date: Date.to_iso8601(date)]}"
  end

  defp page_title_for(%Date{} = date) do
    gettext("%{date} · Daily Overview", date: Date.to_iso8601(date))
  end

  defp empty_power_chart(date, timezone) do
    %{
      date: Date.to_iso8601(date),
      timezone: timezone,
      viewing_today: true,
      bucket_minutes: DailyOverview.bucket_minutes(),
      bucket_count: DailyOverview.buckets_per_day(),
      series: []
    }
  end

  defp empty_hourly_chart(date, timezone) do
    %{
      date: Date.to_iso8601(date),
      timezone: timezone,
      viewing_today: true,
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

  defp can_step_next?(selected_date, local_today) do
    Date.compare(selected_date, local_today) == :lt
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active_nav={:overview} wide={true}>
      <div class="space-y-5">
        <%!-- Compact Sticky Date & Live Control Bar --%>
        <section
          id="overview-control-bar"
          phx-hook="OverviewTimezone"
          data-timezone={@timezone}
          data-date={Date.to_iso8601(@selected_date)}
          data-explicit-date={to_string(@explicit_date?)}
          aria-label={gettext("Date navigation and overview status")}
          class="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] px-4 py-3 md:sticky md:top-16 md:z-30"
        >
          <div class="flex min-w-0 flex-wrap items-center gap-2.5 sm:gap-3">
            <%!-- Day Stepper + Native Date Picker --%>
            <div
              id="date-stepper"
              role="group"
              aria-label={gettext("Select day")}
              class="inline-flex items-center rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] p-0.5"
            >
              <button
                type="button"
                id="date-prev-btn"
                phx-click="step_date"
                phx-value-delta="-1"
                aria-label={gettext("Previous day")}
                title={gettext("Previous day")}
                class="inline-flex h-8 w-8 cursor-pointer items-center justify-center rounded-[4px] text-[var(--tv-ink-secondary)] transition-colors duration-150 hover:bg-[var(--tv-surface)] hover:text-[var(--tv-ink)]"
              >
                <.icon name="hero-chevron-left-micro" class="size-4" />
              </button>

              <.form
                for={@date_form}
                id="overview-date-form"
                phx-change="pick_date"
                onsubmit="return false"
                class="flex items-center"
              >
                <input
                  type="date"
                  id="overview-date-input"
                  name={@date_form[:date].name}
                  value={@date_form[:date].value}
                  max={Date.to_iso8601(@local_today)}
                  aria-label={gettext("Selected date")}
                  class="tv-mono h-8 cursor-pointer rounded-[4px] border-0 bg-[var(--tv-surface)] px-2.5 text-xs font-semibold text-[var(--tv-ink)] focus:outline-none sm:text-[13px]"
                />
              </.form>

              <% next_enabled? = can_step_next?(@selected_date, @local_today) %>
              <button
                type="button"
                id="date-next-btn"
                phx-click="step_date"
                phx-value-delta="1"
                disabled={not next_enabled?}
                aria-label={gettext("Next day")}
                title={
                  if(next_enabled?,
                    do: gettext("Next day"),
                    else: gettext("Already on today")
                  )
                }
                class={[
                  "inline-flex h-8 w-8 items-center justify-center rounded-[4px] transition-colors duration-150",
                  if(next_enabled?,
                    do:
                      "cursor-pointer text-[var(--tv-ink-secondary)] hover:bg-[var(--tv-surface)] hover:text-[var(--tv-ink)]",
                    else: "cursor-not-allowed text-[var(--tv-ink-muted)]/45"
                  )
                ]}
              >
                <.icon name="hero-chevron-right-micro" class="size-4" />
              </button>
            </div>

            <%!-- Quick Today Button --%>
            <button
              type="button"
              id="date-today-btn"
              phx-click="go_today"
              disabled={@viewing_today?}
              class={[
                "inline-flex h-9 items-center rounded-md border px-3 text-xs font-semibold transition-colors duration-150",
                if(@viewing_today?,
                  do:
                    "cursor-default border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] text-[var(--tv-ink-muted)]",
                  else:
                    "cursor-pointer border-[var(--tv-accent)] bg-[var(--tv-accent-soft)] text-[var(--tv-accent-ink)] hover:brightness-95"
                )
              ]}
            >
              {gettext("Today")}
            </button>

            <%!-- Active Meter Count & Timezone Context --%>
            <div class="hidden items-center gap-2 text-xs text-[var(--tv-ink-muted)] lg:flex">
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

          <%!-- Right Side: Live / Historical Status & Last Reading Timestamp --%>
          <div
            id="overview-live-status"
            class="flex flex-wrap items-center gap-2.5 text-xs sm:border-l sm:border-[var(--tv-border)] sm:pl-3"
          >
            <%= if @viewing_today? do %>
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
                  {gettext("Awaiting readings today")}
                </span>
              <% end %>
            <% else %>
              <span
                id="overview-historical-badge"
                class="inline-flex items-center gap-1.5 rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-2 py-1 text-[11px] font-semibold tracking-wide text-[var(--tv-ink-secondary)]"
              >
                <.icon name="hero-calendar-days-micro" class="size-3.5 text-[var(--tv-ink-muted)]" />
                <span>{gettext("HISTORICAL")}</span>
              </span>
              <span class="tv-mono text-[var(--tv-ink-muted)]">
                {gettext("Live updates paused")}
              </span>
            <% end %>
          </div>
        </section>

        <%= cond do %>
          <% @fleet_total_count == 0 -> %>
            <.empty_fleet_state />
          <% @devices == [] -> %>
            <.empty_day_state
              selected_date={@selected_date}
              viewing_today?={@viewing_today?}
              timezone={@timezone}
            />
          <% true -> %>
            <h1 class="sr-only">{gettext("Daily Overview")}</h1>
            <%!-- Daily Summary Strip (Per-Meter Wiring-Agnostic Cards) --%>
            <section
              id="daily-summary-strip"
              aria-label={gettext("Daily energy summary by meter")}
              class={summary_grid_classes(@devices)}
            >
              <%= for dev <- @devices do %>
                <%= if dev.mode == :bidirectional do %>
                  <%!-- 1. Grid Export (Δ ept_g) --%>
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

                    <div class="mt-3 flex items-center justify-between border-t border-[var(--tv-border)] pt-2.5 text-[11px] text-[var(--tv-ink-muted)]">
                      <span class="tv-mono">Δ ept_g − Δ ept_c</span>
                      <span class="tv-mono truncate">{dev.ref}</span>
                    </div>
                  </article>
                <% else %>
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
                          {gettext("Load meter · Consumed")}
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

                    <div class="mt-3 flex items-center justify-between border-t border-[var(--tv-border)] pt-2.5 text-[11px] text-[var(--tv-ink-muted)]">
                      <span class="tv-mono">Δ ept</span>
                      <span class="tv-mono truncate">{dev.ref}</span>
                    </div>
                  </article>
                <% end %>
              <% end %>
            </section>

            <%!-- Primary Chart: Daily Power Distribution Curve (00:00 – 23:59) --%>
            <section
              id="daily-power-panel"
              aria-label={gettext("Daily power distribution curve")}
              class="rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4 sm:p-5"
            >
              <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
                <div class="flex flex-wrap items-center gap-2">
                  <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                    {gettext("Daily Power Distribution")}
                  </h2>
                  <span class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-secondary)]">
                    {gettext("5-min avg")}
                  </span>
                </div>
                <div class="flex items-center gap-2 text-xs text-[var(--tv-ink-muted)]">
                  <span class="tv-mono">00:00 – 23:59</span>
                  <span aria-hidden="true">·</span>
                  <span class="tv-mono">W / kW</span>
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

            <%!-- Secondary Chart: Hourly Energy Distribution (kWh Grouped Bars) --%>
            <section
              id="hourly-energy-panel"
              aria-label={gettext("Hourly energy distribution")}
              class="rounded-lg border border-[var(--tv-border)] bg-[var(--tv-surface)] p-4 sm:p-5"
            >
              <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
                <div class="flex flex-wrap items-center gap-2">
                  <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                    {gettext("Hourly Energy Distribution")}
                  </h2>
                  <span class="tv-mono rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] text-[var(--tv-ink-secondary)]">
                    {gettext("Per-meter deltas")}
                  </span>
                </div>
                <div class="flex items-center gap-2 text-xs text-[var(--tv-ink-muted)]">
                  <span class="tv-mono">00 – 23</span>
                  <span aria-hidden="true">·</span>
                  <span class="tv-mono">kWh</span>
                </div>
              </div>

              <div
                id="hourly-energy-chart"
                phx-hook="HourlyEnergyChart"
                phx-update="ignore"
                data-initial-payload={Jason.encode!(@hourly_chart)}
                data-i18n={Jason.encode!(overview_chart_i18n())}
              />
            </section>
        <% end %>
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

  defp empty_day_state(assigns) do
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
          {gettext("No readings recorded for %{date}", date: Date.to_iso8601(@selected_date))}
        </h1>
        <p class="mt-1.5 text-sm text-[var(--tv-ink-secondary)]">
          <%= if @viewing_today? do %>
            {gettext(
              "Subscribed to live meter readings (%{tz}). Daily summary cards, power curves, and hourly energy bars will appear automatically as meters report.",
              tz: @timezone
            )}
          <% else %>
            {gettext(
              "No meters pushed telemetry during this local day (%{tz}). Step to another date or return to today.",
              tz: @timezone
            )}
          <% end %>
        </p>
        <div class="mt-5 flex flex-wrap items-center justify-center gap-2.5">
          <button
            :if={not @viewing_today?}
            type="button"
            id="empty-day-today-btn"
            phx-click="go_today"
            class="inline-flex cursor-pointer items-center gap-1.5 rounded-md bg-[var(--tv-accent)] px-3.5 py-2 text-xs font-semibold text-white transition-colors hover:bg-[var(--tv-accent-hover)]"
          >
            {gettext("Jump to Today")}
          </button>
          <button
            type="button"
            id="empty-day-prev-btn"
            phx-click="step_date"
            phx-value-delta="-1"
            class="inline-flex cursor-pointer items-center gap-1.5 rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-3.5 py-2 text-xs font-semibold text-[var(--tv-ink)] transition-colors hover:bg-[var(--tv-surface-hover)]"
          >
            <.icon name="hero-chevron-left-micro" class="size-3.5" />
            <span>{gettext("Previous day")}</span>
          </button>
        </div>
      </div>
    </section>
    """
  end

  defp overview_chart_i18n do
    %{
      ariaPower: gettext("Daily 24-hour active power distribution curve across all meters"),
      ariaHourly: gettext("Hourly energy distribution grouped bar chart in kilowatt-hours"),
      exported: gettext("Exported"),
      imported: gettext("Imported"),
      gridExport: gettext("Grid Export"),
      gridImport: gettext("Grid Import"),
      exportTag: gettext("Export"),
      importTag: gettext("Import"),
      bidirBadge: gettext("Grid"),
      nowLabel: gettext("NOW"),
      emptyNoPower: gettext("No active power samples recorded for this day"),
      emptyNoEnergy: gettext("No energy counter deltas recorded for this day"),
      allHidden: gettext("All series hidden — click a legend item to display"),
      activeBuckets: gettext("%{count} active 5m buckets", count: "__COUNT__")
    }
  end
end
