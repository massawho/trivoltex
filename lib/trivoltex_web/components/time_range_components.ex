defmodule TrivoltexWeb.TimeRangeComponents do
  @moduledoc """
  Shared Datadog-style fixed-width time-range dropdown used across
  `DashboardLive` and `OverviewLive`.

  - Trigger has a fixed width so switching presets or custom windows never
    shifts surrounding toolbar controls.
  - Clicking the trigger opens a compact single-column presets dropdown
    (flat borderless pills, no nested boxes).
  - Hovering (or clicking on touch/keyboard) the `Custom` item reveals the
    attached calendar & `From`/`To` side panel protected by a geometric
    safe-triangle aim cone in `TimeRangePicker`.
  """

  use TrivoltexWeb, :html

  alias Trivoltex.Energy.TimeRange

  attr :id, :string, required: true
  attr :time_range, TimeRange, required: true
  attr :presets, :list, required: true
  attr :picker_open, :boolean, default: false
  attr :range_form, :any, required: true
  attr :range_error, :string, default: nil
  attr :align, :string, default: "left", values: ~w(left right)

  def time_range_bar(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="TimeRangePicker"
      data-timezone={@time_range.timezone}
      data-open={to_string(@picker_open)}
      data-align={@align}
      data-has-error={to_string(not is_nil(@range_error))}
      class="relative inline-flex flex-wrap items-center gap-1.5"
    >
      <%!-- Datadog-Style Fixed-Width Joined Period Stepper & Trigger --%>
      <div
        role="group"
        aria-label={gettext("Time range selector")}
        class={[
          "inline-flex items-stretch overflow-hidden rounded-md border transition-colors duration-150",
          cond do
            @picker_open ->
              "border-[var(--tv-accent)] bg-[var(--tv-surface)]"

            @time_range.pinned? ->
              "border-[var(--tv-warn-border)] bg-[var(--tv-warn-soft)]"

            true ->
              "border-[var(--tv-border)] bg-[var(--tv-surface)]"
          end
        ]}
      >
        <%!-- Step Backward (<) --%>
        <button
          type="button"
          id="time-range-step-prev"
          phx-click="shift_range"
          phx-value-dir="prev"
          title={gettext("Step backward one period")}
          aria-label={gettext("Step backward one period")}
          class="inline-flex cursor-pointer items-center justify-center border-r border-[var(--tv-border)] px-1.5 py-1.5 text-[var(--tv-ink-muted)] transition-colors duration-150 hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
        >
          <.icon name="hero-chevron-left-micro" class="size-3.5" />
        </button>

        <%!-- Fixed-Width Period Dropdown Trigger --%>
        <button
          type="button"
          id="time-range-custom-trigger"
          phx-click="toggle_range_picker"
          aria-haspopup="true"
          aria-expanded={to_string(@picker_open)}
          aria-controls="time-range-popover"
          title={gettext("Select time range preset or custom dates")}
          class={[
            "inline-flex w-[224px] sm:w-[248px] cursor-pointer items-center justify-between gap-2 whitespace-nowrap px-2 py-1.5 text-xs font-medium transition-colors duration-150",
            cond do
              @picker_open ->
                "bg-[var(--tv-accent-soft)]/60 text-[var(--tv-ink)]"

              @time_range.pinned? ->
                "text-[var(--tv-ink)] hover:brightness-95"

              true ->
                "text-[var(--tv-ink)] hover:bg-[var(--tv-surface-subtle)]/70"
            end
          ]}
        >
          <span class="flex min-w-0 items-center gap-2">
            <%= if @time_range.pinned? do %>
              <span
                id="time-range-pinned-badge"
                title={gettext("Pinned historical range")}
                class="inline-flex shrink-0 items-center gap-1 rounded-[4px] bg-[var(--tv-surface)]/85 px-1.5 py-0.5 text-[10px] font-semibold uppercase tracking-wide text-[var(--tv-warn)]"
              >
                <.icon name="hero-lock-closed-micro" class="size-2.5 shrink-0" />
                <span class="sr-only">{gettext("Pinned")}</span>
              </span>
              <span id="time-range-active-label" class="tv-mono truncate text-[11px] font-semibold">
                {@time_range.range_label}
              </span>
            <% else %>
              <span
                id="time-range-preset-pill"
                class="tv-mono inline-flex min-w-[36px] shrink-0 items-center justify-center rounded-[4px] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[11px] font-semibold text-[var(--tv-ink-secondary)]"
              >
                {translate_preset_label(@time_range.preset || "1h")}
              </span>
              <span
                id="time-range-active-label"
                class="truncate text-xs font-medium text-[var(--tv-ink)]"
              >
                {translate_preset_description(@time_range.preset || "1h")}
              </span>
            <% end %>
          </span>
          <.icon
            name="hero-chevron-down-micro"
            class={[
              "size-3.5 shrink-0 text-[var(--tv-ink-muted)] transition-transform duration-150",
              @picker_open && "rotate-180 text-[var(--tv-accent)]"
            ]}
          />
        </button>

        <%!-- Step Forward (>) --%>
        <button
          type="button"
          id="time-range-step-next"
          phx-click="shift_range"
          phx-value-dir="next"
          disabled={not @time_range.pinned?}
          title={gettext("Step forward one period")}
          aria-label={gettext("Step forward one period")}
          class={[
            "inline-flex items-center justify-center border-l border-[var(--tv-border)] px-1.5 py-1.5 transition-colors duration-150",
            if(@time_range.pinned?,
              do:
                "cursor-pointer text-[var(--tv-ink-muted)] hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]",
              else: "cursor-not-allowed text-[var(--tv-ink-muted)]/35"
            )
          ]}
        >
          <.icon name="hero-chevron-right-micro" class="size-3.5" />
        </button>
      </div>

      <%!-- Compact One-Click Back to Live Reset (shown only when pinned) --%>
      <button
        :if={@time_range.pinned?}
        type="button"
        id="time-range-reset-btn"
        phx-click="reset_range"
        title={gettext("Clear pinned range and resume live telemetry")}
        class="inline-flex cursor-pointer items-center gap-1 whitespace-nowrap rounded-md border border-[var(--tv-accent)] bg-[var(--tv-accent-soft)] px-2 py-1.5 text-xs font-semibold text-[var(--tv-accent-ink)] transition-colors duration-150 hover:brightness-95"
      >
        <.icon name="hero-arrow-uturn-left-micro" class="size-3.5 shrink-0" />
        <span>{gettext("Live")}</span>
      </button>

      <%!-- Anchored Datadog-Style Dropdown Menu + Hover-Revealed Custom Datepicker Flyout --%>
      <%= if @picker_open do %>
        <div
          id="time-range-popover"
          role="region"
          aria-label={gettext("Select time range")}
          phx-click-away="close_range_picker"
          phx-window-keydown="close_range_picker"
          phx-key="Escape"
          class={[
            "tv-dropdown-enter absolute top-full z-50 mt-1.5 w-[268px] sm:w-[292px] rounded-lg border border-[var(--tv-border-strong)] bg-[var(--tv-surface)] shadow-xl",
            if(@align == "right", do: "left-0 sm:right-0 sm:left-auto", else: "left-0")
          ]}
        >
          <%!-- Primary Single-Column Relative Presets List --%>
          <div
            id="time-range-presets"
            role="group"
            aria-label={gettext("Time range presets")}
            class="py-1.5"
          >
            <button
              :for={preset <- @presets}
              type="button"
              id={"range-preset-#{preset.key}"}
              phx-click="select_range_preset"
              phx-value-range={preset.key}
              aria-pressed={to_string(not @time_range.pinned? and @time_range.preset == preset.key)}
              class={[
                "flex w-full cursor-pointer items-center justify-between gap-2 px-2.5 py-1.5 text-left text-xs transition-colors duration-100",
                if(not @time_range.pinned? and @time_range.preset == preset.key,
                  do: "bg-[var(--tv-accent)] font-medium text-white",
                  else: "text-[var(--tv-ink)] hover:bg-[var(--tv-surface-subtle)]"
                )
              ]}
            >
              <span class="flex min-w-0 items-center gap-2.5">
                <span class={[
                  "tv-mono inline-flex min-w-[40px] items-center justify-center rounded-[4px] px-1.5 py-0.5 text-[11px] font-medium",
                  if(not @time_range.pinned? and @time_range.preset == preset.key,
                    do: "bg-white/20 text-white",
                    else: "bg-[var(--tv-surface-subtle)] text-[var(--tv-ink-secondary)]"
                  )
                ]}>
                  {translate_preset_label(preset.key)}
                </span>
                <span class="truncate">{translate_preset_description(preset.key)}</span>
              </span>
              <.icon
                :if={not @time_range.pinned? and @time_range.preset == preset.key}
                name="hero-check-micro"
                class="size-3.5 shrink-0 text-white"
              />
            </button>
          </div>

          <%!-- Custom Range Trigger Row (hover reveals side datepicker via safe-triangle) --%>
          <div class="border-t border-[var(--tv-border)] py-1.5">
            <button
              type="button"
              id="time-range-custom-item"
              aria-haspopup="true"
              aria-expanded={to_string(not is_nil(@range_error))}
              aria-controls="time-range-custom-flyout"
              class={[
                "group flex w-full cursor-pointer items-center justify-between gap-2 px-2.5 py-1.5 text-left text-xs font-medium transition-colors duration-100",
                if(@time_range.pinned? or not is_nil(@range_error),
                  do: "text-[var(--tv-ink)] hover:bg-[var(--tv-surface-subtle)]",
                  else: "text-[var(--tv-ink)] hover:bg-[var(--tv-surface-subtle)]"
                )
              ]}
            >
              <span class="flex min-w-0 items-center gap-2.5">
                <span class="inline-flex min-w-[40px] items-center justify-center rounded-[4px] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[var(--tv-ink-secondary)]">
                  <.icon name="hero-calendar-days-micro" class="size-3.5" />
                </span>
                <span class="truncate">{gettext("Custom")}</span>
              </span>
              <.icon
                name={
                  if(@align == "right",
                    do: "hero-chevron-left-micro",
                    else: "hero-chevron-right-micro"
                  )
                }
                class="size-3.5 shrink-0 text-[var(--tv-ink-muted)]"
              />
            </button>
          </div>

          <%!-- Footer Timezone Strip --%>
          <div class="flex items-center justify-between border-t border-[var(--tv-border)] bg-[var(--tv-canvas)]/50 px-3 py-1.5 text-[10px] text-[var(--tv-ink-muted)] rounded-b-lg">
            <span>{gettext("Timezone")}</span>
            <span class="tv-mono font-medium text-[var(--tv-ink-secondary)]">
              {@time_range.timezone}
            </span>
          </div>

          <%!-- Hover-Revealed Custom Datepicker Side Panel (flat, no nested calendar box) --%>
          <div
            id="time-range-custom-flyout"
            data-flyout-open={to_string(not is_nil(@range_error))}
            class={[
              "z-50 w-full sm:w-[324px] border-t sm:border border-[var(--tv-border-strong)] bg-[var(--tv-surface)] sm:rounded-lg sm:shadow-xl",
              "sm:absolute sm:top-0",
              if(@align == "right", do: "sm:right-full sm:mr-1", else: "sm:left-full sm:ml-1"),
              if(is_nil(@range_error), do: "hidden", else: "block")
            ]}
          >
            <.form
              for={@range_form}
              id="custom-range-form"
              phx-submit="apply_custom_range"
              class="divide-y divide-[var(--tv-border)]"
            >
              <%!-- Flat Interactive Calendar (no nested bordered wrapper) --%>
              <div
                id="time-range-calendar"
                phx-update="ignore"
                data-i18n={
                  Jason.encode!(%{
                    prevMonth: gettext("Previous month"),
                    nextMonth: gettext("Next month"),
                    yesterday: gettext("Yesterday"),
                    last7d: gettext("Last 7 days"),
                    thisMonth: gettext("This month"),
                    lastMonth: gettext("Last month"),
                    pickEndDate: gettext("Select end date"),
                    clickToSelectRange: gettext("Click start and end dates")
                  })
                }
                class="p-3.5"
              />

              <%!-- From / To Monospace Inputs + Apply --%>
              <div class="space-y-2.5 p-3.5">
                <div class="grid grid-cols-2 gap-2">
                  <div class="space-y-1">
                    <label
                      for="range-from-input"
                      class="block text-[11px] font-semibold text-[var(--tv-ink-secondary)]"
                    >
                      {gettext("From")}
                    </label>
                    <input
                      type="text"
                      id="range-from-input"
                      name={@range_form[:from].name}
                      value={@range_form[:from].value}
                      placeholder="YYYY-MM-DD HH:mm"
                      autocomplete="off"
                      spellcheck="false"
                      class="tv-mono w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-2 py-1.5 text-[11px] text-[var(--tv-ink)] placeholder:text-[var(--tv-ink-muted)] focus:border-[var(--tv-accent)] focus:outline-none"
                    />
                  </div>

                  <div class="space-y-1">
                    <label
                      for="range-to-input"
                      class="block text-[11px] font-semibold text-[var(--tv-ink-secondary)]"
                    >
                      {gettext("To")}
                    </label>
                    <input
                      type="text"
                      id="range-to-input"
                      name={@range_form[:to].name}
                      value={@range_form[:to].value}
                      placeholder="YYYY-MM-DD HH:mm"
                      autocomplete="off"
                      spellcheck="false"
                      class="tv-mono w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-2 py-1.5 text-[11px] text-[var(--tv-ink)] placeholder:text-[var(--tv-ink-muted)] focus:border-[var(--tv-accent)] focus:outline-none"
                    />
                  </div>
                </div>

                <div
                  :if={@range_error}
                  id="time-range-error"
                  role="alert"
                  class="flex items-start gap-2 rounded-md border border-[var(--tv-danger-border)] bg-[var(--tv-danger-soft)] px-2.5 py-1.5 text-xs font-medium text-[var(--tv-danger)]"
                >
                  <.icon name="hero-exclamation-circle-micro" class="mt-0.5 size-4 shrink-0" />
                  <span>{@range_error}</span>
                </div>

                <div class="flex items-center justify-end gap-2 pt-0.5">
                  <button
                    type="button"
                    id="time-range-cancel-btn"
                    phx-click="close_range_picker"
                    class="cursor-pointer rounded-md px-2.5 py-1 text-xs font-medium text-[var(--tv-ink-secondary)] transition-colors hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
                  >
                    {gettext("Cancel")}
                  </button>
                  <button
                    type="submit"
                    id="time-range-apply-btn"
                    class="cursor-pointer rounded-md bg-[var(--tv-accent)] px-3 py-1 text-xs font-semibold text-white transition-colors hover:bg-[var(--tv-accent-hover)]"
                  >
                    {gettext("Apply")}
                  </button>
                </div>
              </div>
            </.form>
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  def translate_preset_label("15m"), do: gettext("15m")
  def translate_preset_label("1h"), do: gettext("1h")
  def translate_preset_label("6h"), do: gettext("6h")
  def translate_preset_label("24h"), do: gettext("24h")
  def translate_preset_label("today"), do: gettext("Today")
  def translate_preset_label("7d"), do: gettext("7d")
  def translate_preset_label(other), do: other

  def translate_preset_description("15m"), do: gettext("Past 15 Minutes")
  def translate_preset_description("1h"), do: gettext("Past 1 Hour")
  def translate_preset_description("6h"), do: gettext("Past 6 Hours")
  def translate_preset_description("24h"), do: gettext("Past 24 Hours")
  def translate_preset_description("today"), do: gettext("Today")
  def translate_preset_description("7d"), do: gettext("Past 7 Days")
  def translate_preset_description(other), do: other

  def translate_range_error(:empty),
    do: gettext("Enter both From and To timestamps (YYYY-MM-DD HH:mm).")

  def translate_range_error(:invalid_from),
    do: gettext("Invalid From timestamp. Use YYYY-MM-DD HH:mm.")

  def translate_range_error(:invalid_to),
    do: gettext("Invalid To timestamp. Use YYYY-MM-DD HH:mm.")

  def translate_range_error(:invalid_order),
    do: gettext("From timestamp must be earlier than To timestamp.")

  def translate_range_error(_),
    do: gettext("Invalid time range. Use YYYY-MM-DD HH:mm with From earlier than To.")

  def translate_bucket_label("Raw"), do: gettext("Raw")
  def translate_bucket_label("1m avg"), do: gettext("1m avg")
  def translate_bucket_label("5m avg"), do: gettext("5m avg")
  def translate_bucket_label("30m avg"), do: gettext("30m avg")
  def translate_bucket_label("2h avg"), do: gettext("2h avg")
  def translate_bucket_label(other), do: other
end
