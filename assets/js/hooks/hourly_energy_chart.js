// HiDPI Canvas grouped bar chart for OverviewLive's Energy Delta Distribution.
// Automatically adapts between:
// - Hourly grouped bars when active range <= 48 hours
// - Daily grouped bars when active range > 48 hours
// Features:
// - Side-by-side grouped vertical bars per slot (NEVER stacked across meters)
// - Datadog-style click-and-drag brush-to-zoom (`select_range`), Escape cancel, dblclick reset (`reset_range`)
// - Smart solo-first legend tag selection with `All` reset pill and responsive Y-axis auto-scaling
// - Cross-chart hover synchronization with DailyPowerChart
// - Instant light/dark theme redraw via MutationObserver

import {
  LegendSelection,
  createBrushController,
  readCssVar,
} from "./chart_interactions"

const OVERVIEW_HOVER_EVENT = "trivoltex:overview-hover"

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
    this.legendSelection = new LegendSelection()
    this.hoverSlotIdx = null
    this.externalHoverSlotIdx = null
    this.payload = {
      from_ms: 0,
      to_ms: 0,
      timezone: null,
      granularity: "hourly",
      slots: [],
      series: [],
    }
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
      const nextChart = data && (data.energy_chart || data.hourly_chart)
      if (!nextChart) return
      const rangeChanged =
        nextChart.from_ms !== this.payload.from_ms ||
        nextChart.to_ms !== this.payload.to_ms ||
        nextChart.granularity !== this.payload.granularity
      this.payload = nextChart
      if (rangeChanged) {
        this.hoverSlotIdx = null
        this.externalHoverSlotIdx = null
        if (this.brush) this.brush.cancel()
      }
      this.syncLegend()
      this.draw()
    })

    this.onExternalHover = (e) => {
      const detail = e.detail
      if (!detail || detail.sourceId === this.el.id) return
      if (this.brush && this.brush.isDragging()) return

      const slots = Array.isArray(this.payload.slots) ? this.payload.slots : []
      let nextIdx = null
      if (typeof detail.t === "number") {
        for (let i = 0; i < slots.length; i++) {
          if (detail.t >= slots[i].start_ms && detail.t < slots[i].end_ms) {
            nextIdx = i
            break
          }
        }
      }

      if (this.externalHoverSlotIdx !== nextIdx) {
        this.externalHoverSlotIdx = nextIdx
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
    if (this.brush) this.brush.destroy()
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
      this.i18n.ariaHourly || "Energy distribution grouped bar chart in kilowatt-hours"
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

    this.brush = createBrushController({
      canvas: this.canvas,
      getGeom: () => this.plotGeom,
      getTimezone: () => this.payload.timezone || undefined,
      onStateChange: () => {
        if (this.brush && this.brush.isDragging()) {
          this.hoverSlotIdx = null
          this.tooltipEl.classList.add("hidden")
          this.broadcastHover(null)
        }
        this.draw()
      },
      onZoom: ({ from, to }) => {
        this.pushEvent("select_range", { from, to })
      },
      onReset: () => {
        this.pushEvent("reset_range", {})
      },
    })

    this.canvas.addEventListener("mousemove", (e) => {
      if (this.brush && this.brush.isDragging()) return
      this.onPointerMove(e.clientX)
    })
    this.canvas.addEventListener("mouseleave", () => {
      if (this.brush && this.brush.isDragging()) return
      this.clearHover(true)
    })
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
    const allTags = series.map((s) => s.id)
    const tooltipHint = this.legendSelection.tooltipHint(allTags, this.i18n)

    this.legendEl.innerHTML = ""

    for (const s of series) {
      const selected = this.legendSelection.isSelected(s.id, allTags)
      const color = this.seriesColor(s)

      const btn = document.createElement("button")
      btn.type = "button"
      btn.dataset.seriesId = s.id
      btn.title = tooltipHint
      btn.className = selected
        ? "inline-flex cursor-pointer items-center gap-1.5 rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-2 py-1 text-[11px] font-medium text-[var(--tv-ink)] transition-all duration-150 hover:border-[var(--tv-border-strong)]"
        : "inline-flex cursor-pointer items-center gap-1.5 rounded border border-[var(--tv-border)] bg-transparent px-2 py-1 text-[11px] font-medium text-[var(--tv-ink-muted)] opacity-40 transition-all duration-150 hover:opacity-70"
      btn.setAttribute("aria-pressed", String(selected))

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
        valSpan.style.color = selected ? "var(--tv-ink-secondary)" : "var(--tv-ink-muted)"
        valSpan.textContent = formatKwh(s.total_kwh)
        btn.appendChild(valSpan)
      }

      btn.addEventListener("click", () => {
        this.legendSelection.clickTag(s.id, allTags)
        this.syncLegend()
        this.draw()
      })

      this.legendEl.appendChild(btn)
    }

    this.legendSelection.appendResetPillIfNeeded(this.legendEl, allTags, this.i18n, () => {
      this.syncLegend()
      this.draw()
    })
  },

  broadcastHover(slot) {
    window.dispatchEvent(
      new CustomEvent(OVERVIEW_HOVER_EVENT, {
        detail: slot
          ? { sourceId: this.el.id, startMs: slot.start_ms, endMs: slot.end_ms }
          : { sourceId: this.el.id, startMs: null, endMs: null },
      })
    )
  },

  onPointerMove(clientX) {
    if (!this.plotGeom) return
    const slots = Array.isArray(this.payload.slots) ? this.payload.slots : []
    if (slots.length === 0) return

    const rect = this.canvas.getBoundingClientRect()
    const x = clientX - rect.left
    const { padLeft, plotW } = this.plotGeom

    const clamped = Math.max(padLeft, Math.min(padLeft + plotW - 1, x))
    const idx = Math.max(
      0,
      Math.min(slots.length - 1, Math.floor(((clamped - padLeft) / Math.max(plotW, 1)) * slots.length))
    )

    if (this.hoverSlotIdx !== idx) {
      this.hoverSlotIdx = idx
      this.draw()
    }
    this.broadcastHover(slots[idx])
  },

  clearHover(broadcast = false) {
    if (this.hoverSlotIdx !== null) {
      this.hoverSlotIdx = null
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

    const slots = Array.isArray(this.payload.slots) ? this.payload.slots : []
    const allSeries = this.payload.series || []
    const allTags = allSeries.map((s) => s.id)
    const visible = allSeries.filter((s) => this.legendSelection.isSelected(s.id, allTags))

    if (allSeries.length === 0 || visible.length === 0 || slots.length === 0) {
      ctx.fillStyle = axisColor
      ctx.font = `12px ${sansFont}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      const msg =
        allSeries.length === 0 || slots.length === 0
          ? this.i18n.emptyNoEnergy || "No energy counter deltas recorded in this range"
          : this.i18n.allHidden || "All series hidden — click a legend item or All to display"
      ctx.fillText(msg, width / 2, height / 2)
      this.tooltipEl.classList.add("hidden")
      this.plotGeom = null
      return
    }

    // Domain: max single series bar height across visible series only (grouped, NEVER stacked)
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
        this.i18n.emptyNoEnergy || "No energy counter deltas recorded in this range",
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
    const slotCount = slots.length
    const slotW = plotW / slotCount

    const domainStartMs = slots[0].start_ms
    const domainEndMs = Math.max(slots[slotCount - 1].end_ms, domainStartMs + 1000)

    const yOf = (v) => padTop + plotH - (v / Math.max(domainMax, 1e-6)) * plotH

    this.plotGeom = {
      padLeft,
      padRight,
      padTop,
      padBottom,
      plotW,
      plotH,
      slotW,
      domainStartMs,
      domainEndMs,
      yOf,
    }

    const isBrushing = this.brush && this.brush.isDragging()
    const activeSlot = isBrushing
      ? null
      : this.hoverSlotIdx !== null
        ? this.hoverSlotIdx
        : this.externalHoverSlotIdx

    if (activeSlot !== null && activeSlot >= 0 && activeSlot < slotCount) {
      const sx = padLeft + activeSlot * slotW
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

    // X-axis slot labels (auto-thinned to avoid label overlap at any slot count)
    const minLabelPx = this.payload.granularity === "daily" ? 44 : 26
    const maxLabels = Math.max(2, Math.floor(plotW / minLabelPx))
    const labelStep = Math.max(1, Math.ceil(slotCount / maxLabels))

    ctx.font = `11px ${monoFont}`
    ctx.fillStyle = axisColor
    ctx.textAlign = "center"
    ctx.textBaseline = "top"

    for (let i = 0; i < slotCount; i++) {
      if (i % labelStep !== 0 && i !== slotCount - 1) continue
      if (
        labelStep > 1 &&
        i === slotCount - 1 &&
        slotCount > 2 &&
        (slotCount - 1) % labelStep < labelStep * 0.45
      ) {
        continue
      }
      const cx = padLeft + (i + 0.5) * slotW
      ctx.fillText(slots[i].short_label || String(i), cx, padTop + plotH + 8)
    }

    // Side-by-side grouped bars for each slot
    const seriesCount = visible.length
    const groupPad = Math.max(2, Math.min(8, slotW * 0.14))
    const innerW = Math.max(4, slotW - groupPad * 2)
    const barGap = seriesCount > 1 ? Math.min(2, innerW * 0.08) : 0
    const rawBarW = (innerW - barGap * (seriesCount - 1)) / seriesCount
    const barW = Math.max(2, Math.min(24, rawBarW))
    const actualGroupW = barW * seriesCount + barGap * (seriesCount - 1)
    const baseY = padTop + plotH

    for (let i = 0; i < slotCount; i++) {
      const groupStartX = padLeft + i * slotW + (slotW - actualGroupW) / 2
      const dimmed = activeSlot !== null && activeSlot !== i

      for (let sIdx = 0; sIdx < seriesCount; sIdx++) {
        const s = visible[sIdx]
        const vals = Array.isArray(s.values) ? s.values : []
        const v = vals[i]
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

    // Active brush selection band (suppresses hover tooltip while dragging)
    if (isBrushing) {
      this.brush.draw(ctx, this.plotGeom, width)
      this.tooltipEl.classList.add("hidden")
      return
    }

    if (this.hoverSlotIdx !== null && slots[this.hoverSlotIdx]) {
      this.renderTooltip(slots[this.hoverSlotIdx], this.hoverSlotIdx, visible, width)
    } else {
      this.tooltipEl.classList.add("hidden")
    }
  },

  renderTooltip(slot, idx, visible, width) {
    const { padLeft, slotW } = this.plotGeom
    const slotCenterX = padLeft + (idx + 0.5) * slotW

    this.tooltipEl.innerHTML = ""

    const header = document.createElement("div")
    header.className = "tv-mono mb-1.5 border-b border-white/10 pb-1 text-[11px] font-medium text-slate-300"
    header.textContent = slot.full_label || slot.short_label || ""
    this.tooltipEl.appendChild(header)

    for (const s of visible) {
      const vals = Array.isArray(s.values) ? s.values : []
      const v = vals[idx]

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
