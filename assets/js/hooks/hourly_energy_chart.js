// HiDPI Canvas grouped bar chart for OverviewLive's Hourly Energy Distribution (00 – 23).
// Features:
// - Side-by-side grouped vertical bars per hour (NEVER stacked across meters or import/export)
// - Bidirectional meters: Exported (Δ ept_g, emerald) and Imported (Δ ept_c, amber)
// - Unidirectional meters: <device.name> (Δ ept) in matching accent color
// - Interactive legend pills with inline daily kWh totals to toggle individual series on/off
// - Exact kWh values per series on bar hover ("—" when no readings existed in that hour)
// - Cross-chart hour hover sync with DailyPowerChart
// - Instant light/dark theme redraw via MutationObserver

const OVERVIEW_HOVER_EVENT = "trivoltex:overview-hover"
const HOURS_PER_DAY = 24

function readCssVar(name, fallback) {
  const val = getComputedStyle(document.documentElement).getPropertyValue(name).trim()
  return val || fallback
}

function pad2(n) {
  return String(n).padStart(2, "0")
}

function formatKwh(val) {
  if (typeof val !== "number" || Number.isNaN(val)) return "—"
  return `${val.toFixed(2)} kWh`
}

function computeNiceEnergyTicks(maxVal) {
  const safeMax = maxVal > 0 ? maxVal * 1.1 : 1.0
  const roughStep = safeMax / 4
  const magnitude = Math.pow(10, Math.floor(Math.log10(roughStep)))
  const residual = roughStep / magnitude
  let niceUnit = 1
  if (residual <= 1) niceUnit = 1
  else if (residual <= 2) niceUnit = 2
  else if (residual <= 2.5) niceUnit = 2.5
  else if (residual <= 5) niceUnit = 5
  else niceUnit = 10

  const step = niceUnit * magnitude
  const domainMax = Math.ceil(safeMax / step) * step
  const ticks = []
  for (let v = 0; v <= domainMax + step * 0.001; v += step) {
    ticks.push(Math.abs(v) < 1e-6 ? 0 : v)
  }
  return { domainMax, ticks }
}

function formatAxisKwh(val) {
  if (Math.abs(val) < 1e-6) return "0"
  if (val >= 10) return `${val.toFixed(0)} kWh`
  if (Math.abs(val - Math.round(val)) < 1e-4) return `${val.toFixed(0)} kWh`
  if (val >= 0.5) return `${val.toFixed(1)} kWh`
  return `${val.toFixed(2)} kWh`
}

export const HourlyEnergyChart = {
  mounted() {
    this.hiddenSeries = new Set()
    this.hoverHour = null
    this.externalHoverHour = null
    this.payload = { date: null, timezone: null, viewing_today: false, series: [] }
    this.i18n = {}

    try {
      this.i18n = JSON.parse(this.el.dataset.i18n || "{}") || {}
    } catch (_err) {
      this.i18n = {}
    }

    try {
      const parsed = JSON.parse(this.el.dataset.initialPayload || "{}")
      if (parsed && typeof parsed === "object") {
        this.payload = parsed
      }
    } catch (_err) {
      // Keep default empty payload
    }

    this.buildDom()
    this.syncLegend()
    this.draw()

    this.handleEvent("overview:update", (data) => {
      if (!data || !data.hourly_chart) return
      const dateChanged = data.hourly_chart.date !== this.payload.date
      this.payload = data.hourly_chart
      if (dateChanged) {
        this.hoverHour = null
        this.externalHoverHour = null
      }
      this.syncLegend()
      this.draw()
    })

    this.onExternalHover = (e) => {
      const detail = e.detail
      if (!detail || detail.sourceId === this.el.id) return
      const nextHour = typeof detail.hour === "number" ? detail.hour : null
      if (this.externalHoverHour !== nextHour) {
        this.externalHoverHour = nextHour
        this.draw()
      }
    }
    window.addEventListener(OVERVIEW_HOVER_EVENT, this.onExternalHover)

    this.resizeObserver = new ResizeObserver(() => this.draw())
    this.resizeObserver.observe(this.canvasWrap)

    this.themeObserver = new MutationObserver(() => {
      this.syncLegend()
      this.draw()
    })
    this.themeObserver.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["data-theme"],
    })
  },

  destroyed() {
    if (this.onExternalHover) {
      window.removeEventListener(OVERVIEW_HOVER_EVENT, this.onExternalHover)
    }
    if (this.resizeObserver) this.resizeObserver.disconnect()
    if (this.themeObserver) this.themeObserver.disconnect()
  },

  buildDom() {
    this.el.innerHTML = ""

    this.legendEl = document.createElement("div")
    this.legendEl.className = "mb-3 flex flex-wrap items-center gap-1.5"

    this.canvasWrap = document.createElement("div")
    this.canvasWrap.className = "relative h-[264px] w-full select-none"

    this.canvas = document.createElement("canvas")
    this.canvas.className = "block h-full w-full cursor-crosshair"
    this.canvas.setAttribute("role", "img")
    this.canvas.setAttribute(
      "aria-label",
      this.i18n.ariaHourly || "Hourly energy distribution grouped bar chart in kilowatt-hours"
    )

    this.tooltipEl = document.createElement("div")
    this.tooltipEl.className =
      "pointer-events-none absolute top-2 z-10 hidden min-w-[204px] max-w-[300px] rounded-md border px-2.5 py-2 text-xs shadow-lg"
    this.tooltipEl.style.backgroundColor = "var(--tv-chart-tooltip-bg)"
    this.tooltipEl.style.color = "var(--tv-chart-tooltip-ink)"
    this.tooltipEl.style.borderColor = "var(--tv-chart-tooltip-border)"

    this.canvasWrap.appendChild(this.canvas)
    this.canvasWrap.appendChild(this.tooltipEl)

    this.el.appendChild(this.legendEl)
    this.el.appendChild(this.canvasWrap)

    this.canvas.addEventListener("mousemove", (e) => this.onPointerMove(e.clientX))
    this.canvas.addEventListener("mouseleave", () => this.clearHover(true))
    this.canvas.addEventListener(
      "touchmove",
      (e) => {
        if (e.touches && e.touches.length > 0) {
          this.onPointerMove(e.touches[0].clientX)
        }
      },
      { passive: true }
    )
    this.canvas.addEventListener("touchend", () => this.clearHover(true))
  },

  seriesLabel(s) {
    if (s.kind === "exported") {
      const base = this.i18n.exported || "Exported"
      return s.multi_bidir ? `${s.device_name} · ${base}` : base
    }
    if (s.kind === "imported") {
      const base = this.i18n.imported || "Imported"
      return s.multi_bidir ? `${s.device_name} · ${base}` : base
    }
    return s.device_name
  },

  seriesColor(s) {
    if (s.kind === "exported") return readCssVar("--tv-export", "#047857")
    if (s.kind === "imported") return readCssVar("--tv-warn", "#b45309")
    return readCssVar(s.css_var || "--tv-meter-0", "#0284c7")
  },

  syncLegend() {
    const series = this.payload.series || []
    this.legendEl.innerHTML = ""

    for (const s of series) {
      const hidden = this.hiddenSeries.has(s.id)
      const color = this.seriesColor(s)

      const btn = document.createElement("button")
      btn.type = "button"
      btn.dataset.seriesId = s.id
      btn.className =
        "inline-flex cursor-pointer items-center gap-1.5 rounded border px-2 py-1 text-[11px] font-medium transition-opacity duration-150"
      btn.style.borderColor = "var(--tv-border)"
      btn.style.backgroundColor = hidden ? "transparent" : "var(--tv-surface-subtle)"
      btn.style.color = hidden ? "var(--tv-ink-muted)" : "var(--tv-ink)"
      btn.style.opacity = hidden ? "0.52" : "1"
      btn.setAttribute("aria-pressed", String(!hidden))

      const swatch = document.createElement("span")
      swatch.className = "inline-block h-2.5 w-2.5 shrink-0 rounded-[2px]"
      swatch.style.backgroundColor = color

      const labelSpan = document.createElement("span")
      labelSpan.className = "max-w-[170px] truncate"
      labelSpan.textContent = this.seriesLabel(s)

      btn.appendChild(swatch)
      btn.appendChild(labelSpan)

      if (typeof s.total_kwh === "number") {
        const valSpan = document.createElement("span")
        valSpan.className = "tv-mono font-semibold"
        valSpan.style.color = hidden ? "var(--tv-ink-muted)" : "var(--tv-ink-secondary)"
        valSpan.textContent = formatKwh(s.total_kwh)
        btn.appendChild(valSpan)
      }

      btn.addEventListener("click", () => {
        if (this.hiddenSeries.has(s.id)) {
          this.hiddenSeries.delete(s.id)
        } else {
          this.hiddenSeries.add(s.id)
        }
        this.syncLegend()
        this.draw()
      })

      this.legendEl.appendChild(btn)
    }
  },

  broadcastHover(hour) {
    window.dispatchEvent(
      new CustomEvent(OVERVIEW_HOVER_EVENT, {
        detail: { sourceId: this.el.id, hour },
      })
    )
  },

  onPointerMove(clientX) {
    if (!this.plotGeom) return
    const rect = this.canvas.getBoundingClientRect()
    const x = clientX - rect.left
    const { padLeft, plotW } = this.plotGeom

    const clamped = Math.max(padLeft, Math.min(padLeft + plotW - 1, x))
    const hour = Math.max(
      0,
      Math.min(HOURS_PER_DAY - 1, Math.floor(((clamped - padLeft) / Math.max(plotW, 1)) * HOURS_PER_DAY))
    )

    if (this.hoverHour !== hour) {
      this.hoverHour = hour
      this.draw()
    }
    this.broadcastHover(hour)
  },

  clearHover(broadcast = false) {
    if (this.hoverHour !== null) {
      this.hoverHour = null
      this.tooltipEl.classList.add("hidden")
      this.draw()
    }
    if (broadcast) {
      this.broadcastHover(null)
    }
  },

  draw() {
    const rect = this.canvasWrap.getBoundingClientRect()
    const width = Math.max(Math.floor(rect.width), 260)
    const height = Math.max(Math.floor(rect.height), 210)
    const dpr = Math.min(window.devicePixelRatio || 1, 2)

    if (
      this.canvas.width !== Math.floor(width * dpr) ||
      this.canvas.height !== Math.floor(height * dpr)
    ) {
      this.canvas.width = Math.floor(width * dpr)
      this.canvas.height = Math.floor(height * dpr)
    }

    const ctx = this.canvas.getContext("2d")
    if (!ctx) return
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
    ctx.clearRect(0, 0, width, height)

    const gridColor = readCssVar("--tv-chart-grid", "rgba(15,23,34,0.08)")
    const axisColor = readCssVar("--tv-chart-axis", "#5c6d82")
    const hoverBand = readCssVar("--tv-overview-hour-hover", "rgba(15,23,34,0.045)")
    const monoFont = readCssVar("--tv-font-mono", "ui-monospace, monospace")
    const sansFont = readCssVar("--tv-font-sans", "sans-serif")

    const allSeries = this.payload.series || []
    const visible = allSeries.filter((s) => !this.hiddenSeries.has(s.id))

    if (allSeries.length === 0 || visible.length === 0) {
      ctx.fillStyle = axisColor
      ctx.font = `12px ${sansFont}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      const msg =
        allSeries.length === 0
          ? this.i18n.emptyNoEnergy || "No energy counter deltas recorded for this day"
          : this.i18n.allHidden || "All series hidden — click a legend item to display"
      ctx.fillText(msg, width / 2, height / 2)
      this.tooltipEl.classList.add("hidden")
      this.plotGeom = null
      return
    }

    // Domain: max single series bar height across all 24 hours (grouped, NEVER stacked)
    let maxVal = 0
    let hasNumeric = false
    for (const s of visible) {
      const vals = Array.isArray(s.values) ? s.values : []
      for (const v of vals) {
        if (typeof v === "number" && !Number.isNaN(v)) {
          hasNumeric = true
          if (v > maxVal) maxVal = v
        }
      }
    }

    if (!hasNumeric) {
      ctx.fillStyle = axisColor
      ctx.font = `12px ${sansFont}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      ctx.fillText(
        this.i18n.emptyNoEnergy || "No energy counter deltas recorded for this day",
        width / 2,
        height / 2
      )
      this.tooltipEl.classList.add("hidden")
      this.plotGeom = null
      return
    }

    const { domainMax, ticks: yTickValues } = computeNiceEnergyTicks(maxVal)

    const padLeft = 60
    const padRight = 14
    const padTop = 12
    const padBottom = 26
    const plotW = Math.max(width - padLeft - padRight, 40)
    const plotH = Math.max(height - padTop - padBottom, 40)
    const slotW = plotW / HOURS_PER_DAY

    const yOf = (v) => padTop + plotH - (v / Math.max(domainMax, 1e-6)) * plotH

    this.plotGeom = { padLeft, padRight, padTop, padBottom, plotW, plotH, slotW, yOf }

    // Highlight hovered hour slot (local hover or synchronized from DailyPowerChart)
    const activeHour = this.hoverHour !== null ? this.hoverHour : this.externalHoverHour
    if (activeHour !== null) {
      const sx = padLeft + activeHour * slotW
      ctx.fillStyle = hoverBand
      ctx.fillRect(sx, padTop, slotW, plotH)
    }

    // Horizontal gridlines & nice engineering Y ticks
    ctx.font = `11px ${monoFont}`
    ctx.textAlign = "right"
    ctx.textBaseline = "middle"

    for (const val of yTickValues) {
      const y = yOf(val)

      ctx.strokeStyle = gridColor
      ctx.lineWidth = 1
      ctx.beginPath()
      ctx.moveTo(padLeft, Math.round(y) + 0.5)
      ctx.lineTo(padLeft + plotW, Math.round(y) + 0.5)
      ctx.stroke()

      ctx.fillStyle = axisColor
      ctx.fillText(formatAxisKwh(val), padLeft - 8, y)
    }

    // X-axis hour labels (00 – 23)
    const labelStep = width < 480 ? 3 : width < 760 ? 2 : 1
    ctx.font = `11px ${monoFont}`
    ctx.fillStyle = axisColor
    ctx.textAlign = "center"
    ctx.textBaseline = "top"

    for (let h = 0; h < HOURS_PER_DAY; h++) {
      if (h % labelStep !== 0 && h !== HOURS_PER_DAY - 1) continue
      const cx = padLeft + (h + 0.5) * slotW
      ctx.fillText(pad2(h), cx, padTop + plotH + 8)
    }

    // Draw side-by-side grouped bars for each hour
    const seriesCount = visible.length
    const groupPad = Math.max(2, Math.min(6, slotW * 0.14))
    const innerW = Math.max(4, slotW - groupPad * 2)
    const barGap = seriesCount > 1 ? Math.min(2, innerW * 0.08) : 0
    const rawBarW = (innerW - barGap * (seriesCount - 1)) / seriesCount
    const barW = Math.max(2, Math.min(18, rawBarW))
    const actualGroupW = barW * seriesCount + barGap * (seriesCount - 1)
    const baseY = padTop + plotH

    for (let h = 0; h < HOURS_PER_DAY; h++) {
      const groupStartX = padLeft + h * slotW + (slotW - actualGroupW) / 2
      const dimmed = activeHour !== null && activeHour !== h

      for (let sIdx = 0; sIdx < seriesCount; sIdx++) {
        const s = visible[sIdx]
        const vals = Array.isArray(s.values) ? s.values : []
        const v = vals[h]
        if (typeof v !== "number" || Number.isNaN(v) || v <= 0) continue

        const bx = groupStartX + sIdx * (barW + barGap)
        const by = yOf(v)
        const bh = Math.max(1.5, baseY - by)
        const radius = Math.min(2.5, barW / 2, bh)

        ctx.save()
        ctx.fillStyle = this.seriesColor(s)
        ctx.globalAlpha = dimmed ? 0.55 : 0.92
        ctx.beginPath()
        ctx.moveTo(bx, baseY)
        ctx.lineTo(bx, by + radius)
        ctx.quadraticCurveTo(bx, by, bx + radius, by)
        ctx.lineTo(bx + barW - radius, by)
        ctx.quadraticCurveTo(bx + barW, by, bx + barW, by + radius)
        ctx.lineTo(bx + barW, baseY)
        ctx.closePath()
        ctx.fill()
        ctx.restore()
      }
    }

    // Hover tooltip (only when hovering directly on this chart)
    if (this.hoverHour !== null) {
      this.renderTooltip(visible, width)
    } else {
      this.tooltipEl.classList.add("hidden")
    }
  },

  renderTooltip(visible, width) {
    const h = this.hoverHour
    const { padLeft, slotW } = this.plotGeom
    const slotCenterX = padLeft + (h + 0.5) * slotW

    this.tooltipEl.innerHTML = ""

    const header = document.createElement("div")
    header.className = "tv-mono mb-1.5 border-b border-white/10 pb-1 text-[11px] font-medium text-slate-300"
    const nextH = h === 23 ? "23:59" : `${pad2(h + 1)}:00`
    header.textContent = `${pad2(h)}:00 – ${nextH}`
    this.tooltipEl.appendChild(header)

    for (const s of visible) {
      const vals = Array.isArray(s.values) ? s.values : []
      const v = vals[h]

      const line = document.createElement("div")
      line.className = "flex items-center justify-between gap-3 py-0.5 text-[11px]"

      const left = document.createElement("span")
      left.className = "flex min-w-0 items-center gap-1.5"

      const swatch = document.createElement("span")
      swatch.className = "inline-block h-2 w-2 shrink-0 rounded-[2px]"
      swatch.style.backgroundColor = this.seriesColor(s)

      const label = document.createElement("span")
      label.className = "truncate text-slate-200"
      label.textContent = this.seriesLabel(s)

      left.appendChild(swatch)
      left.appendChild(label)

      const right = document.createElement("span")
      if (typeof v === "number" && !Number.isNaN(v)) {
        right.className = "tv-mono shrink-0 font-semibold text-white"
        right.textContent = formatKwh(v)
      } else {
        right.className = "tv-mono shrink-0 text-slate-400"
        right.textContent = "—"
      }

      line.appendChild(left)
      line.appendChild(right)
      this.tooltipEl.appendChild(line)
    }

    this.tooltipEl.classList.remove("hidden")
    const tipWidth = this.tooltipEl.offsetWidth || 210
    const placeLeft = slotCenterX + 14 + tipWidth > width - 8
    const leftPos = placeLeft
      ? Math.max(8, slotCenterX - tipWidth - 14)
      : Math.min(width - tipWidth - 8, slotCenterX + 14)
    this.tooltipEl.style.left = `${Math.round(leftPos)}px`
  },
}
