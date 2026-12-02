// Formats a Unix millisecond timestamp in the browser's local timezone
// (or an explicit `data-timezone` IANA zone when provided).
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
    const locale = document.documentElement.lang || undefined
    const timezone = this.el.dataset.timezone || undefined
    const compact = this.el.dataset.compact === "true"

    if (compact) {
      const opts = {
        day: "2-digit",
        month: "2-digit",
        hour: "2-digit",
        minute: "2-digit",
        second: "2-digit",
        hourCycle: "h23",
      }
      if (timezone) opts.timeZone = timezone

      try {
        const parts = new Intl.DateTimeFormat("en-GB", opts).formatToParts(d)
        const get = (t) => parts.find((p) => p.type === t)?.value || "00"
        const hh = get("hour") === "24" ? "00" : get("hour")
        this.el.textContent = `${get("day")}/${get("month")} ${hh}:${get("minute")}:${get("second")}`
        this.el.title = d.toLocaleString(locale, timezone ? { timeZone: timezone } : undefined)
      } catch (_err) {
        this.el.textContent = d.toLocaleTimeString(locale, { hour12: false })
      }
      return
    }

    const now = new Date()
    const sameDay =
      d.getFullYear() === now.getFullYear() &&
      d.getMonth() === now.getMonth() &&
      d.getDate() === now.getDate()

    const timeOpts = {
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      hour12: false,
    }
    if (timezone) timeOpts.timeZone = timezone

    const timeStr = d.toLocaleTimeString(locale, timeOpts)

    const tzOpts = { timeZoneName: "short" }
    if (timezone) tzOpts.timeZone = timezone
    const tzParts = new Intl.DateTimeFormat(locale, tzOpts).formatToParts(d)
    const tzName = tzParts.find((p) => p.type === "timeZoneName")?.value || ""

    if (sameDay) {
      this.el.textContent = tzName ? `${timeStr} ${tzName}` : timeStr
    } else {
      const dateOpts = { month: "short", day: "2-digit" }
      if (timezone) dateOpts.timeZone = timezone
      const dateStr = d.toLocaleDateString(locale, dateOpts)
      this.el.textContent = tzName
        ? `${dateStr}, ${timeStr} ${tzName}`
        : `${dateStr}, ${timeStr}`
    }

    this.el.title = d.toLocaleString(locale, timezone ? { timeZone: timezone } : undefined)
  },
}
