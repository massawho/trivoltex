// Detects the browser's IANA timezone for the shared TimeRange bar
// and powers the interactive calendar date range picker inside the
// Custom Time Range popover, keeping it two-way synced with From/To inputs.

function pad2(n) {
  return String(n).padStart(2, "0")
}

function dateKey(year, month, day) {
  return `${year}-${pad2(month + 1)}-${pad2(day)}`
}

function parseDateFromInput(val) {
  if (!val || typeof val !== "string") return null
  const m = val.trim().match(/^(\d{4})-(\d{2})-(\d{2})/)
  if (!m) return null
  const year = Number(m[1])
  const month = Number(m[2]) - 1
  const day = Number(m[3])
  const d = new Date(year, month, day)
  if (d.getFullYear() !== year || d.getMonth() !== month || d.getDate() !== day) {
    return null
  }
  return { year, month, day, key: dateKey(year, month, day) }
}

function extractTimeFromInput(val, fallback) {
  if (!val || typeof val !== "string") return fallback
  const m = val.trim().match(/^\d{4}-\d{2}-\d{2}\s+(\d{2}:\d{2})/)
  return m ? m[1] : fallback
}

function todayInTimezone(tz) {
  try {
    const parts = new Intl.DateTimeFormat("en-CA", {
      timeZone: tz || undefined,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
    }).formatToParts(new Date())
    const get = (t) => Number(parts.find((p) => p.type === t)?.value)
    const year = get("year")
    const month = get("month") - 1
    const day = get("day")
    if (!Number.isNaN(year) && !Number.isNaN(month) && !Number.isNaN(day)) {
      return { year, month, day, key: dateKey(year, month, day) }
    }
  } catch (_err) {
    // Fallback to browser local date
  }
  const now = new Date()
  return {
    year: now.getFullYear(),
    month: now.getMonth(),
    day: now.getDate(),
    key: dateKey(now.getFullYear(), now.getMonth(), now.getDate()),
  }
}

function shiftDate(base, deltaDays) {
  const d = new Date(base.year, base.month, base.day + deltaDays)
  return {
    year: d.getFullYear(),
    month: d.getMonth(),
    day: d.getDate(),
    key: dateKey(d.getFullYear(), d.getMonth(), d.getDate()),
  }
}

function formatMonthLabel(year, month, locale) {
  const d = new Date(year, month, 1)
  try {
    const str = new Intl.DateTimeFormat(locale || undefined, {
      month: "long",
      year: "numeric",
    }).format(d)
    return str.charAt(0).toUpperCase() + str.slice(1)
  } catch (_err) {
    return `${year}-${pad2(month + 1)}`
  }
}

function weekdayHeaders(locale) {
  // 2026-11-29 is a Sunday
  const labels = []
  for (let i = 0; i < 7; i++) {
    const d = new Date(2026, 10, 29 + i)
    try {
      const s = new Intl.DateTimeFormat(locale || undefined, { weekday: "short" }).format(d)
      labels.push(s.replace(/\.$/, "").slice(0, 3))
    } catch (_err) {
      labels.push(["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][i])
    }
  }
  return labels
}

export const TimeRangePicker = {
  mounted() {
    this.wasOpen = this.el.dataset.open === "true"
    this.syncTimezone()
    if (this.wasOpen) {
      this.initCalendar()
    }
  },

  updated() {
    const isOpen = this.el.dataset.open === "true"
    if (isOpen && !this.wasOpen) {
      this.initCalendar()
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

  initCalendar() {
    const calEl = this.el.querySelector("#time-range-calendar")
    const fromInput = this.el.querySelector("#range-from-input")
    const toInput = this.el.querySelector("#range-to-input")
    if (!calEl || !fromInput || !toInput) return

    this.calEl = calEl
    this.fromInput = fromInput
    this.toInput = toInput

    try {
      this.i18n = JSON.parse(calEl.dataset.i18n || "{}")
    } catch (_err) {
      this.i18n = {}
    }

    const tz = this.el.dataset.timezone
    this.today = todayInTimezone(tz)

    const parsedFrom = parseDateFromInput(fromInput.value)
    const parsedTo = parseDateFromInput(toInput.value)

    this.startKey = parsedFrom ? parsedFrom.key : null
    this.endKey = parsedTo ? parsedTo.key : null
    this.pickingEnd = false
    this.hoverKey = null

    const anchor = parsedTo || parsedFrom || this.today
    this.viewYear = anchor.year
    this.viewMonth = anchor.month

    if (!fromInput.dataset.calBound) {
      fromInput.dataset.calBound = "true"
      fromInput.addEventListener("input", () => this.syncFromInputs())
    }
    if (!toInput.dataset.calBound) {
      toInput.dataset.calBound = "true"
      toInput.addEventListener("input", () => this.syncFromInputs())
    }

    this.renderCalendar()
  },

  syncFromInputs() {
    const parsedFrom = parseDateFromInput(this.fromInput.value)
    const parsedTo = parseDateFromInput(this.toInput.value)
    this.startKey = parsedFrom ? parsedFrom.key : null
    this.endKey = parsedTo ? parsedTo.key : null
    this.pickingEnd = false
    this.hoverKey = null
    if (parsedFrom) {
      this.viewYear = parsedFrom.year
      this.viewMonth = parsedFrom.month
    }
    this.renderCalendar()
  },

  applyRangeKeys(startKey, endKey, fromTime = "00:00", toTime = "23:59") {
    const [a, b] = startKey <= endKey ? [startKey, endKey] : [endKey, startKey]
    this.startKey = a
    this.endKey = b
    this.pickingEnd = false
    this.hoverKey = null
    this.fromInput.value = `${a} ${fromTime}`
    this.toInput.value = `${b} ${toTime}`
    const parsedEnd = parseDateFromInput(b)
    if (parsedEnd) {
      this.viewYear = parsedEnd.year
      this.viewMonth = parsedEnd.month
    }
    this.renderCalendar()
  },

  handleDayClick(key) {
    if (!this.pickingEnd) {
      this.startKey = key
      this.endKey = key
      this.pickingEnd = true
      this.hoverKey = null
      const fromTime = extractTimeFromInput(this.fromInput.value, "00:00")
      this.fromInput.value = `${key} ${fromTime}`
      this.toInput.value = `${key} 23:59`
      this.renderCalendar()
    } else {
      const [a, b] = this.startKey <= key ? [this.startKey, key] : [key, this.startKey]
      this.applyRangeKeys(a, b, "00:00", "23:59")
    }
  },

  renderCalendar() {
    if (!this.calEl) return
    const locale = document.documentElement.lang || undefined
    const year = this.viewYear
    const month = this.viewMonth

    const firstOfMonth = new Date(year, month, 1)
    const startWeekday = firstOfMonth.getDay()
    const daysInMonth = new Date(year, month + 1, 0).getDate()

    let effStart = this.startKey
    let effEnd = this.pickingEnd && this.hoverKey ? this.hoverKey : this.endKey
    if (effStart && effEnd && effStart > effEnd) {
      ;[effStart, effEnd] = [effEnd, effStart]
    }

    const shortcuts = [
      {
        id: "cal-shortcut-yesterday",
        label: this.i18n.yesterday || "Yesterday",
        run: () => {
          const y = shiftDate(this.today, -1)
          this.applyRangeKeys(y.key, y.key)
        },
      },
      {
        id: "cal-shortcut-7d",
        label: this.i18n.last7d || "Last 7 days",
        run: () => {
          const s = shiftDate(this.today, -6)
          this.applyRangeKeys(s.key, this.today.key)
        },
      },
      {
        id: "cal-shortcut-this-month",
        label: this.i18n.thisMonth || "This month",
        run: () => {
          const first = dateKey(this.today.year, this.today.month, 1)
          this.applyRangeKeys(first, this.today.key)
        },
      },
      {
        id: "cal-shortcut-last-month",
        label: this.i18n.lastMonth || "Last month",
        run: () => {
          const prevMonthEnd = new Date(this.today.year, this.today.month, 0)
          const first = dateKey(prevMonthEnd.getFullYear(), prevMonthEnd.getMonth(), 1)
          const last = dateKey(
            prevMonthEnd.getFullYear(),
            prevMonthEnd.getMonth(),
            prevMonthEnd.getDate()
          )
          this.applyRangeKeys(first, last)
        },
      },
    ]

    this.calEl.innerHTML = ""

    // Quick range shortcuts row
    const shortcutRow = document.createElement("div")
    shortcutRow.className = "mb-2.5 flex flex-wrap items-center gap-1.5"
    for (const sc of shortcuts) {
      const btn = document.createElement("button")
      btn.type = "button"
      btn.id = sc.id
      btn.textContent = sc.label
      btn.className =
        "cursor-pointer rounded border border-[var(--tv-border)] bg-[var(--tv-surface)] px-2 py-0.5 text-[11px] font-medium text-[var(--tv-ink-secondary)] transition-colors hover:border-[var(--tv-border-strong)] hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
      btn.addEventListener("click", sc.run)
      shortcutRow.appendChild(btn)
    }
    this.calEl.appendChild(shortcutRow)

    // Month header with prev / next navigation
    const header = document.createElement("div")
    header.className = "mb-2 flex items-center justify-between gap-2"

    const prevBtn = document.createElement("button")
    prevBtn.type = "button"
    prevBtn.id = "cal-prev-month"
    prevBtn.setAttribute("aria-label", this.i18n.prevMonth || "Previous month")
    prevBtn.className =
      "inline-flex size-7 cursor-pointer items-center justify-center rounded border border-[var(--tv-border)] bg-[var(--tv-surface)] text-[var(--tv-ink-secondary)] transition-colors hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
    prevBtn.innerHTML = `<svg viewBox="0 0 16 16" fill="currentColor" class="size-3.5" aria-hidden="true"><path fill-rule="evenodd" d="M9.78 4.22a.75.75 0 0 1 0 1.06L7.06 8l2.72 2.72a.75.75 0 1 1-1.06 1.06L5.47 8.53a.75.75 0 0 1 0-1.06l3.25-3.25a.75.75 0 0 1 1.06 0Z" clip-rule="evenodd"/></svg>`
    prevBtn.addEventListener("click", () => {
      const d = new Date(this.viewYear, this.viewMonth - 1, 1)
      this.viewYear = d.getFullYear()
      this.viewMonth = d.getMonth()
      this.renderCalendar()
    })

    const monthTitle = document.createElement("div")
    monthTitle.id = "cal-month-label"
    monthTitle.className = "text-xs font-semibold text-[var(--tv-ink)]"
    monthTitle.textContent = formatMonthLabel(year, month, locale)

    const nextBtn = document.createElement("button")
    nextBtn.type = "button"
    nextBtn.id = "cal-next-month"
    nextBtn.setAttribute("aria-label", this.i18n.nextMonth || "Next month")
    nextBtn.className =
      "inline-flex size-7 cursor-pointer items-center justify-center rounded border border-[var(--tv-border)] bg-[var(--tv-surface)] text-[var(--tv-ink-secondary)] transition-colors hover:bg-[var(--tv-surface-subtle)] hover:text-[var(--tv-ink)]"
    nextBtn.innerHTML = `<svg viewBox="0 0 16 16" fill="currentColor" class="size-3.5" aria-hidden="true"><path fill-rule="evenodd" d="M6.22 4.22a.75.75 0 0 1 1.06 0l3.25 3.25a.75.75 0 0 1 0 1.06l-3.25 3.25a.75.75 0 0 1-1.06-1.06L8.94 8 6.22 5.28a.75.75 0 0 1 0-1.06Z" clip-rule="evenodd"/></svg>`
    nextBtn.addEventListener("click", () => {
      const d = new Date(this.viewYear, this.viewMonth + 1, 1)
      this.viewYear = d.getFullYear()
      this.viewMonth = d.getMonth()
      this.renderCalendar()
    })

    header.appendChild(prevBtn)
    header.appendChild(monthTitle)
    header.appendChild(nextBtn)
    this.calEl.appendChild(header)

    // Weekday row
    const weekRow = document.createElement("div")
    weekRow.className = "mb-1 grid grid-cols-7 text-center"
    for (const wd of weekdayHeaders(locale)) {
      const cell = document.createElement("span")
      cell.className = "py-1 text-[10px] font-semibold uppercase tracking-wide text-[var(--tv-ink-muted)]"
      cell.textContent = wd
      weekRow.appendChild(cell)
    }
    this.calEl.appendChild(weekRow)

    // Day grid
    const grid = document.createElement("div")
    grid.className = "grid grid-cols-7 gap-y-0.5"
    grid.addEventListener("mouseleave", () => {
      if (this.pickingEnd && this.hoverKey) {
        this.hoverKey = null
        this.renderCalendar()
      }
    })

    for (let i = 0; i < startWeekday; i++) {
      const spacer = document.createElement("span")
      grid.appendChild(spacer)
    }

    for (let day = 1; day <= daysInMonth; day++) {
      const key = dateKey(year, month, day)
      const isStart = effStart && key === effStart
      const isEnd = effEnd && key === effEnd
      const isBetween = effStart && effEnd && key > effStart && key < effEnd
      const isToday = key === this.today.key

      const btn = document.createElement("button")
      btn.type = "button"
      btn.dataset.date = key
      btn.textContent = String(day)

      let classes =
        "tv-mono relative flex h-7 w-full cursor-pointer items-center justify-center text-xs transition-colors duration-100 "

      if (isStart && isEnd) {
        classes += "rounded-md bg-[var(--tv-accent)] font-semibold text-white"
      } else if (isStart) {
        classes += "rounded-l-md bg-[var(--tv-accent)] font-semibold text-white"
      } else if (isEnd) {
        classes += "rounded-r-md bg-[var(--tv-accent)] font-semibold text-white"
      } else if (isBetween) {
        classes += "bg-[var(--tv-accent-soft)] font-medium text-[var(--tv-accent-ink)]"
      } else {
        classes +=
          "rounded-md text-[var(--tv-ink)] hover:bg-[var(--tv-surface-hover)]"
      }

      if (isToday && !isStart && !isEnd) {
        classes += " ring-1 ring-inset ring-[var(--tv-accent)]/60 font-semibold"
      }

      btn.className = classes
      btn.addEventListener("click", () => this.handleDayClick(key))
      btn.addEventListener("mouseenter", () => {
        if (this.pickingEnd && this.hoverKey !== key) {
          this.hoverKey = key
          this.renderCalendar()
        }
      })

      grid.appendChild(btn)
    }
    this.calEl.appendChild(grid)

    // Subtle footer hint
    const hint = document.createElement("div")
    hint.className = "mt-2 text-center text-[10px] text-[var(--tv-ink-muted)]"
    hint.textContent = this.pickingEnd
      ? this.i18n.pickEndDate || "Select end date"
      : this.i18n.clickToSelectRange || "Click start and end dates"
    this.calEl.appendChild(hint)
  },
}
