// Detects the browser's IANA timezone for the shared TimeRange bar
// and manages focus when the custom date/time range popover opens.

export const TimeRangePicker = {
  mounted() {
    this.wasOpen = this.el.dataset.open === "true"
    this.syncTimezone()
    if (this.wasOpen) {
      this.focusFromInput()
    }
  },

  updated() {
    const isOpen = this.el.dataset.open === "true"
    if (isOpen && !this.wasOpen) {
      this.focusFromInput()
    }
    this.wasOpen = isOpen
  },

  syncTimezone() {
    try {
      const resolved = Intl.DateTimeFormat().resolvedOptions().timeZone
      if (!resolved) return

      const serverTz = this.el.dataset.timezone
      if (resolved !== serverTz) {
        this.pushEvent("set_timezone", { tz: resolved })
      }
    } catch (_err) {
      // Keep server fallback when Intl API is unavailable
    }
  },

  focusFromInput() {
    requestAnimationFrame(() => {
      const input = this.el.querySelector("#range-from-input")
      if (input) {
        input.focus()
        input.select()
      }
    })
  },
}
