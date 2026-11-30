defmodule TrivoltexWeb.TimeRangeComponents do
  @moduledoc """
  Shared Datadog-style unified time-range bar component used across
  `DashboardLive` and `OverviewLive`.
  """

  use TrivoltexWeb, :html

  alias Trivoltex.Energy.TimeRange

  attr :id, :string, required: true
  attr :time_range, TimeRange, required: true
  attr :presets, :list, required: true
  attr :picker_open, :boolean, default: false
  attr :range_form, :any, required: true
  attr :range_error, :string, default: nil

  def time_range_bar(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="TimeRangePicker"
      data-timezone={@time_range.timezone}
      data-open={to_string(@picker_open)}
      class="flex flex-wrap items-center gap-2"
    >
      <%!-- Quick Relative Presets Segmented Strip --%>
      <div
        id="time-range-presets"
        role="group"
        aria-label={gettext("Time range presets")}
        class="inline-flex flex-wrap items-center rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] p-0.5"
      >
        <button
          :for={preset <- @presets}
          type="button"
          id={"range-preset-#{preset.key}"}
          phx-click="select_range_preset"
          phx-value-range={preset.key}
          aria-pressed={to_string(not @time_range.pinned? and @time_range.preset == preset.key)}
          class={[
            "tv-mono cursor-pointer rounded-[4px] px-2 py-1 text-xs font-medium transition-colors duration-150 sm:px-2.5",
            if(not @time_range.pinned? and @time_range.preset == preset.key,
              do: "bg-[var(--tv-surface)] text-[var(--tv-ink)] shadow-xs",
              else: "text-[var(--tv-ink-muted)] hover:text-[var(--tv-ink)]"
            )
          ]}
        >
          {translate_preset_label(preset.key)}
        </button>
      </div>

      <%!-- Manual Range Picker Trigger (displays exact local range label when pinned) --%>
      <button
        type="button"
        id="time-range-custom-trigger"
        phx-click="toggle_range_picker"
        aria-haspopup="dialog"
        aria-expanded={to_string(@picker_open)}
        title={gettext("Select custom date and time range")}
        class={[
          "inline-flex cursor-pointer items-center gap-1.5 rounded-md border px-2.5 py-1.5 text-xs font-medium transition-colors duration-150",
          cond do
            @picker_open ->
              "border-[var(--tv-accent)] bg-[var(--tv-accent-soft)] text-[var(--tv-accent-ink)]"

            @time_range.pinned? ->
              "border-[var(--tv-warn-border)] bg-[var(--tv-warn-soft)] text-[var(--tv-ink)] hover:brightness-95"

            true ->
              "border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] text-[var(--tv-ink-secondary)] hover:border-[var(--tv-border-strong)] hover:bg-[var(--tv-surface-hover)] hover:text-[var(--tv-ink)]"
          end
        ]}
      >
        <.icon
          name="hero-calendar-days-micro"
          class={[
            "size-3.5 shrink-0",
            if(@time_range.pinned?, do: "text-[var(--tv-warn)]", else: "text-[var(--tv-ink-muted)]")
          ]}
        />
        <%= if @time_range.pinned? do %>
          <span id="time-range-active-label" class="tv-mono text-[11px] font-semibold">
            {@time_range.range_label}
          </span>
        <% else %>
          <span>{gettext("Custom")}</span>
        <% end %>
        <.icon
          name="hero-chevron-down-micro"
          class="size-3.5 shrink-0 text-[var(--tv-ink-muted)]"
        />
      </button>

      <%!-- Pinned Badge & One-Click Back to Live Reset --%>
      <%= if @time_range.pinned? do %>
        <span
          id="time-range-pinned-badge"
          class="inline-flex items-center gap-1 rounded border border-[var(--tv-warn-border)] bg-[var(--tv-warn-soft)] px-2 py-1 text-[11px] font-semibold tracking-wide text-[var(--tv-warn)]"
        >
          <.icon name="hero-lock-closed-micro" class="size-3 shrink-0" />
          <span>{gettext("Pinned")}</span>
        </span>

        <button
          type="button"
          id="time-range-reset-btn"
          phx-click="reset_range"
          title={gettext("Clear pinned range and resume live telemetry")}
          class="inline-flex cursor-pointer items-center gap-1.5 rounded-md border border-[var(--tv-accent)] bg-[var(--tv-accent-soft)] px-2.5 py-1.5 text-xs font-semibold text-[var(--tv-accent-ink)] transition-colors duration-150 hover:brightness-95"
        >
          <.icon name="hero-arrow-uturn-left-micro" class="size-3.5 shrink-0" />
          <span>{gettext("Back to Live")}</span>
        </button>
      <% end %>

      <%!-- Floating Manual Date/Time Range Popover --%>
      <%= if @picker_open do %>
        <div
          id="time-range-backdrop"
          phx-click="close_range_picker"
          class="fixed inset-0 z-50 bg-black/30 backdrop-blur-[1px]"
        />
        <div
          id="time-range-popover"
          role="dialog"
          aria-modal="true"
          aria-label={gettext("Custom time range")}
          phx-window-keydown="close_range_picker"
          phx-key="Escape"
          class="fixed top-16 left-1/2 z-50 w-[min(94vw,460px)] -translate-x-1/2 overflow-hidden rounded-lg border border-[var(--tv-border-strong)] bg-[var(--tv-surface)] shadow-2xl"
        >
          <div class="flex items-center justify-between gap-2 border-b border-[var(--tv-border)] px-4 py-3">
            <div class="flex min-w-0 items-center gap-2">
              <h2 class="text-sm font-semibold text-[var(--tv-ink)]">
                {gettext("Custom Time Range")}
              </h2>
              <span class="tv-mono truncate rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-1.5 py-0.5 text-[10px] font-medium text-[var(--tv-ink-secondary)]">
                {@time_range.timezone}
              </span>
            </div>
            <button
              type="button"
              id="time-range-close-btn"
              phx-click="close_range_picker"
              aria-label={gettext("Close custom range picker")}
              class="cursor-pointer rounded p-1 text-[var(--tv-ink-muted)] transition-colors hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
            >
              <.icon name="hero-x-mark-micro" class="size-4" />
            </button>
          </div>

          <.form
            for={@range_form}
            id="custom-range-form"
            phx-submit="apply_custom_range"
            class="space-y-3.5 p-4"
          >
            <%!-- Interactive Calendar Date Range Picker (synced with From/To inputs) --%>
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
              class="rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)]/60 p-3"
            />

            <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <div class="space-y-1">
                <label
                  for="range-from-input"
                  class="block text-xs font-semibold text-[var(--tv-ink-secondary)]"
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
                  class="tv-mono w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-2.5 py-1.5 text-xs text-[var(--tv-ink)] placeholder:text-[var(--tv-ink-muted)] focus:border-[var(--tv-accent)] focus:outline-none"
                />
              </div>

              <div class="space-y-1">
                <label
                  for="range-to-input"
                  class="block text-xs font-semibold text-[var(--tv-ink-secondary)]"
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
                  class="tv-mono w-full rounded-md border border-[var(--tv-border)] bg-[var(--tv-canvas)] px-2.5 py-1.5 text-xs text-[var(--tv-ink)] placeholder:text-[var(--tv-ink-muted)] focus:border-[var(--tv-accent)] focus:outline-none"
                />
              </div>
            </div>

            <div
              :if={@range_error}
              id="time-range-error"
              role="alert"
              class="flex items-start gap-2 rounded-md border border-[var(--tv-danger-border)] bg-[var(--tv-danger-soft)] px-3 py-2 text-xs font-medium text-[var(--tv-danger)]"
            >
              <.icon name="hero-exclamation-circle-micro" class="mt-0.5 size-4 shrink-0" />
              <span>{@range_error}</span>
            </div>

            <div class="flex items-center justify-end gap-2 border-t border-[var(--tv-border)] pt-3">
              <button
                type="button"
                id="time-range-cancel-btn"
                phx-click="close_range_picker"
                class="cursor-pointer rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface)] px-3 py-1.5 text-xs font-medium text-[var(--tv-ink-secondary)] transition-colors hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
              >
                {gettext("Cancel")}
              </button>
              <button
                type="submit"
                id="time-range-apply-btn"
                class="cursor-pointer rounded-md bg-[var(--tv-accent)] px-3.5 py-1.5 text-xs font-semibold text-white transition-colors hover:bg-[var(--tv-accent-hover)]"
              >
                {gettext("Apply")}
              </button>
            </div>
          </.form>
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
