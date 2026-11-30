// Detects the browser's IANA timezone and notifies OverviewLive when it differs
// from the initial server fallback ("America/Sao_Paulo"), so day boundaries
// (00:00:00 – 23:59:59) align accurately with the operator's local clock.

export const OverviewTimezone = {
  mounted() {
    this.syncTimezone()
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
      // Keep server fallback ("America/Sao_Paulo") when Intl API is unavailable
    }
  },
}
