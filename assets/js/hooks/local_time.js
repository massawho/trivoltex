// Formats a Unix millisecond timestamp in the browser's local timezone.
// Keeps server-rendered UTC text as a graceful fallback before hydration.

export const LocalTime = {
  mounted() {
    this.format()
  },

  updated() {
    this.format()
  },

  format() {
    const raw = this.el.dataset.unixMs
    if (!raw) return
    const ms = Number(raw)
    if (!Number.isFinite(ms)) return

    const d = new Date(ms)
    const now = new Date()
    const sameDay =
      d.getFullYear() === now.getFullYear() &&
      d.getMonth() === now.getMonth() &&
      d.getDate() === now.getDate()

    const locale = document.documentElement.lang || undefined

    const timeStr = d.toLocaleTimeString(locale, {
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      hour12: false,
    })

    const tzParts = new Intl.DateTimeFormat(locale, { timeZoneName: "short" }).formatToParts(d)
    const tzName = tzParts.find((p) => p.type === "timeZoneName")?.value || ""

    if (sameDay) {
      this.el.textContent = tzName ? `${timeStr} ${tzName}` : timeStr
    } else {
      const dateStr = d.toLocaleDateString(locale, { month: "short", day: "2-digit" })
      this.el.textContent = tzName
        ? `${dateStr}, ${timeStr} ${tzName}`
        : `${dateStr}, ${timeStr}`
    }

    this.el.title = d.toLocaleString(locale)
  },
}
