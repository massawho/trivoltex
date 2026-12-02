// Reusable HiDPI Canvas multi-series line chart for Total & Per-Phase Consumption / Grid Import (W / kW).
// Strictly a line chart (no bars): thicker solid Total + thinner active Phase A/B/C lines.

import {
  LegendSelection,
  createBrushController,
  pad2,
  readCssVar,
} from "./chart_interactions"

function formatPower(val) {
  if (val === null || val === undefined || Number.isNaN(val)) return "—"
  const abs = Math.abs(val)
  if (abs >= 1000) return `${(val / 1000).toFixed(2)} kW`
  return `${val.toFixed(1)} W`
}

function formatAxisPower(val, compact = false) {
  const abs = Math.abs(val)
  if (abs === 0) return compact ? "0" : "0 W"
  if (abs >= 1000) {
    const kw = val / 1000
    const txt = Math.abs(kw % 1) < 1e-6 ? kw.toFixed(0) : kw.toFixed(1)
    return compact ? `${txt}k` : `${txt} kW`
  }
  return compact ? `${Math.round(val)}` : `${Math.round(val)} W`
}

function computeNiceMaxTicks(maxVal, targetCount = 4) {
  const safeMax = Math.max(maxVal, 10)
  const rawStep = safeMax / targetCount
  const mag = Math.pow(10, Math.floor(Math.log10(rawStep)))
  const norm = rawStep / mag
  let niceNorm = 1
  if (norm <= 1) niceNorm = 1
  else if (norm <= 2) niceNorm = 2
  else if (norm <= 2.5) niceNorm = 2.5
  else if (norm <= 5) niceNorm = 5
  else niceNorm = 10

  const step = niceNorm * mag
  const top = Math.max(step, Math.ceil((safeMax * 1.08) / step) * step)
  const ticks = []
  for (let v = 0; v <= top + step * 0.001; v += step) {
    ticks.push(Math.round(v * 1000) / 1000)
  }
  return { min: 0, max: top, ticks }
}

function formatLocalAxisTick(ms, spanMs, timezone) {
  const d = new Date(ms)
  const showDate = spanMs >= 18 * 3600 * 1000
  const showSec = spanMs <= 20 * 60 * 1000
  const opts = { hour: "2-digit", minute: "2-digit", hourCycle: "h23" }
  if (timezone) opts.timeZone = timezone
  if (showSec) opts.second = "2-digit"
  if (showDate) {
    opts.day = "2-digit"
    opts.month = "2-digit"
  }

  try {
    const parts = new Intl.DateTimeFormat("en-GB", opts).formatToParts(d)
    const get = (t) => parts.find((p) => p.type === t)?.value || "00"
    const hh = get("hour") === "24" ? "00" : get("hour")
    const mm = get("minute")
    const ss = showSec ? `:${get("second")}` : ""
    if (showDate) return `${get("day")}/${get("month")} ${hh}:${mm}`
    return `${hh}:${mm}${ss}`
  } catch (_err) {
    const hh = pad2(d.getHours())
    const mm = pad2(d.getMinutes())
    const ss = showSec ? `:${pad2(d.getSeconds())}` : ""
    if (showDate) return `${pad2(d.getDate())}/${pad2(d.getMonth() + 1)} ${hh}:${mm}`
    return `${hh}:${mm}${ss}`
  }
}

function formatTooltipTime(ms, bucketMode, bucketSeconds, timezone) {
  const fmt = (ts, withSec) => {
    const d = new Date(ts)
    const opts = {
      day: "2-digit",
      month: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      hourCycle: "h23",
    }
    if (timezone) opts.timeZone = timezone
    if (withSec) opts.second = "2-digit"
    try {
      const parts = new Intl.DateTimeFormat("en-GB", opts).formatToParts(d)
      const get = (t) => parts.find((p) => p.type === t)?.value || "00"
      const hh = get("hour") === "24" ? "00" : get("hour")
      const mm = get("minute")
      const ss = withSec ? `:${get("second")}` : ""
      return `${get("day")}/${get("month")} ${hh}:${mm}${ss}`
    } catch (_err) {
      const hh = pad2(d.getHours())
      const mm = pad2(d.getMinutes())
      const ss = withSec ? `:${pad2(d.getSeconds())}` : ""
      return `${pad2(d.getDate())}/${pad2(d.getMonth() + 1)} ${hh}:${mm}${ss}`
    }
  }

  if (bucketMode === "avg" && bucketSeconds > 0) {
    const start = fmt(ms, false)
    const end = formatLocalAxisTick(ms + bucketSeconds * 1000, 3600 * 1000, timezone)
    return `${start} – ${end}`
  }
  return fmt(ms, true)
}

function computeGapThreshold(seriesList, spanMs, bucketSeconds) {
  if (bucketSeconds > 0) {
    return Math.max(bucketSeconds * 2.5 * 1000, 90_000)
  }
  const diffs = []
  for (const s of seriesList) {
    const pts = s.points || []
    for (let i = 1; i < pts.length && diffs.length < 200; i++) {
      const dt = pts[i][0] - pts[i - 1][0]
      if (dt > 0) diffs.push(dt)
    }
  }
  if (diffs.length === 0) return Math.max(spanMs * 0.15, 60_000)
  diffs.sort((a, b) => a - b)
  const median = diffs[Math.floor(diffs.length / 2)]
  return Math.max(median * 6, 45_000)
}

function findNearestPoint(points, targetMs, maxDistMs) {
  if (!points || points.length === 0) return null
  let lo = 0
  let hi = points.length - 1
  while (lo < hi) {
    const mid = (lo + hi) >> 1
    if (points[mid][0] < targetMs) lo = mid + 1
    else hi = mid
  }
  let best = points[lo]
  let bestDist = Math.abs(best[0] - targetMs)
  if (lo > 0) {
    const prev = points[lo - 1]
    const prevDist = Math.abs(prev[0] - targetMs)
    if (prevDist < bestDist) {
      best = prev
      bestDist = prevDist
    }
  }
  return bestDist <= maxDistMs ? best : null
}

export const ConsumptionLineChart = {
  mounted() {
    this.syncGroup = this.el.dataset.syncGroup || "consumption"
    this.heightClass = this.el.dataset.heightClass || "h-[248px]"
    this.hoverEventName =
      this.syncGroup === "overview" ? "trivoltex:overview-hover" : "trivoltex:chart-hover"

    try {
      this.i18n = JSON.parse(this.el.dataset.i18n || "{}")
    } catch (_e) {
      this.i18n = {}
    }

    try {
      this.payload = JSON.parse(this.el.dataset.initialPayload || "{}")
    } catch (_e) {
      this.payload = { series: [] }
    }

    this.legendSelection = new LegendSelection()
    this.hoverMs = null
    this.isPointerLocal = false
    this.lastGeom = null

    this.buildDom()
    this.bindEvents()
    this.renderLegend()
    this.draw()
  },

  destroyed() {
    if (this.brush) this.brush.destroy()
    if (this.resizeObserver) this.resizeObserver.disconnect()
    if (this.themeObserver) this.themeObserver.disconnect()
    if (this.handleSyncHover) {
      window.removeEventListener(this.hoverEventName, this.handleSyncHover)
    }
  },

  seriesLabel(key) {
    if (key === "total") {
      return this.payload?.source_mode === "grid_import"
        ? this.i18n.gridImportTotal || this.i18n.totalConsumption || "Grid Import"
        : this.i18n.totalConsumption || "Total Consumption"
    }
    const map = {
      phase_a: this.i18n.phaseA || "Phase A",
      phase_b: this.i18n.phaseB || "Phase B",
      phase_c: this.i18n.phaseC || "Phase C",
    }
    return map[key] || key
  },

  buildDom() {
    this.el.innerHTML = ""
    this.el.className = "relative select-none"

    this.headerRow = document.createElement("div")
    this.headerRow.className = "mb-2.5 flex flex-wrap items-center justify-between gap-2"

    this.legendContainer = document.createElement("div")
    this.legendContainer.className = "flex flex-wrap items-center gap-1.5"

    this.metaEl = document.createElement("span")
    this.metaEl.className = "tv-mono text-[11px] text-[var(--tv-ink-muted)]"

    this.headerRow.appendChild(this.legendContainer)
    this.headerRow.appendChild(this.metaEl)

    this.canvasWrap = document.createElement("div")
    this.canvasWrap.className = `relative w-full ${this.heightClass}`

    this.canvas = document.createElement("canvas")
    this.canvas.className = "block h-full w-full cursor-crosshair"
    this.canvas.setAttribute("role", "img")
    this.canvas.setAttribute(
      "aria-label",
      this.i18n.ariaLabel || "Total consumption and per-phase active power line chart"
    )

    this.tooltip = document.createElement("div")
    this.tooltip.className =
      "pointer-events-none absolute top-2 z-20 hidden max-w-[calc(100%-16px)] min-w-[180px] rounded-md border px-2.5 py-2 text-xs shadow-lg"
    this.tooltip.style.backgroundColor = "var(--tv-chart-tooltip-bg)"
    this.tooltip.style.color = "var(--tv-chart-tooltip-ink)"
    this.tooltip.style.borderColor = "var(--tv-chart-tooltip-border)"

    this.canvasWrap.appendChild(this.canvas)
    this.canvasWrap.appendChild(this.tooltip)
    this.el.appendChild(this.headerRow)
    this.el.appendChild(this.canvasWrap)
  },

  handlePointerAt(clientX) {
    if (this.brush?.isDragging() || !this.lastGeom) return
    const rect = this.canvas.getBoundingClientRect()
    const x = clientX - rect.left
    const { padLeft, plotW, domainStartMs, domainEndMs } = this.lastGeom
    if (x < padLeft || x > padLeft + plotW) {
      this.clearHover(true)
      return
    }
    const frac = (x - padLeft) / Math.max(plotW, 1)
    const ms = domainStartMs + frac * (domainEndMs - domainStartMs)
    this.hoverMs = ms
    this.isPointerLocal = true
    this.draw()
    window.dispatchEvent(
      new CustomEvent(this.hoverEventName, {
        detail: { sourceId: this.el.id, t: ms, ms },
      })
    )
  },

  bindEvents() {
    this.brush = createBrushController({
      canvas: this.canvas,
      getGeom: () => this.lastGeom,
      getTimezone: () => this.payload?.timezone,
      onStateChange: () => {
        if (this.brush.isDragging()) {
          this.hoverMs = null
          this.tooltip.classList.add("hidden")
        }
        this.draw()
      },
      onZoom: (range) => this.pushEvent("select_range", range),
      onReset: () => this.pushEvent("reset_range", {}),
    })

    this.canvas.addEventListener("mousemove", (e) => this.handlePointerAt(e.clientX))
    this.canvas.addEventListener("mouseleave", () => this.clearHover(true))

    this.canvas.addEventListener(
      "touchmove",
      (e) => {
        if (e.touches && e.touches.length === 1) {
          this.handlePointerAt(e.touches[0].clientX)
        }
      },
      { passive: true }
    )
    this.canvas.addEventListener("touchend", () => this.clearHover(true), { passive: true })

    this.handleSyncHover = (e) => {
      if (!e.detail || e.detail.sourceId === this.el.id) return
      const synced = e.detail.t ?? e.detail.ms
      this.hoverMs = typeof synced === "number" ? synced : null
      this.isPointerLocal = false
      this.draw()
    }
    window.addEventListener(this.hoverEventName, this.handleSyncHover)

    this.resizeObserver = new ResizeObserver(() => this.draw())
    this.resizeObserver.observe(this.canvasWrap)

    this.themeObserver = new MutationObserver(() => {
      this.renderLegend()
      this.draw()
    })
    this.themeObserver.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["data-theme"],
    })

    this.handleEvent("consumption_chart:update", (data) => {
      if (!data) return
      if (data.target_id && data.target_id !== this.el.id) return
      if (data.reset_legend) this.legendSelection.reset()
      this.payload = data.payload || data
      if (!data.live_refresh) {
        this.hoverMs = null
        this.tooltip.classList.add("hidden")
      }
      this.renderLegend()
      this.draw()
    })

    this.handleEvent("overview:update", (data) => {
      if (this.syncGroup !== "overview" || !data || !data.consumption_chart) return
      this.payload = data.consumption_chart
      this.renderLegend()
      this.draw()
    })

    this.handleEvent("consumption_chart:append", (data) => {
      if (!data || !this.payload || this.payload.pinned) return
      if (this.payload.bucket_mode !== "raw") return
      if (data.target_id && data.target_id !== this.el.id) return
      this.appendLivePoint(data)
    })
  },

  clearHover(broadcast) {
    if (this.hoverMs === null) return
    this.hoverMs = null
    this.isPointerLocal = false
    this.tooltip.classList.add("hidden")
    this.draw()
    if (broadcast) {
      window.dispatchEvent(
        new CustomEvent(this.hoverEventName, {
          detail: { sourceId: this.el.id, t: null, ms: null },
        })
      )
    }
  },

  appendLivePoint(data) {
    const t = data.t
    if (typeof t !== "number") return
    const windowMs = (data.window_seconds || this.payload.window_seconds || 3600) * 1000
    const inactiveV = this.payload.inactive_phase_voltage_v ?? 5.0
    this.payload.to_ms = Math.max(this.payload.to_ms || t, t)
    if (this.payload.preset !== "today") {
      this.payload.from_ms = this.payload.to_ms - windowMs
    }
    const cutoff = this.payload.from_ms

    const ensureSeries = (key, cssVar, lineWidth, primary) => {
      if (!Array.isArray(this.payload.series)) this.payload.series = []
      let s = this.payload.series.find((item) => item.key === key)
      if (!s) {
        s = { key, css_var: cssVar, line_width: lineWidth, primary, points: [] }
        this.payload.series.push(s)
      }
      return s
    }

    const pushVal = (s, val) => {
      if (typeof val !== "number") return
      s.points.push([t, Math.max(0, Math.round(val * 100) / 100)])
      while (s.points.length > 0 && s.points[0][0] < cutoff) {
        s.points.shift()
      }
    }

    if (typeof data.pt === "number") {
      pushVal(ensureSeries("total", "--tv-chart-total", 2.4, true), data.pt)
    }

    if (this.payload.show_phases !== false) {
      const phases = [
        ["phase_a", data.pa, data.uarms, "--tv-phase-a"],
        ["phase_b", data.pb, data.ubrms, "--tv-phase-b"],
        ["phase_c", data.pc, data.ucrms, "--tv-phase-c"],
      ]
      for (const [key, pVal, uVal, cssVar] of phases) {
        if (typeof pVal === "number" && (uVal === null || uVal === undefined || uVal >= inactiveV)) {
          pushVal(ensureSeries(key, cssVar, 1.45, false), pVal)
        }
      }
    }

    this.renderLegend()
    this.draw()
  },

  renderLegend() {
    const series = this.payload?.series || []
    const allTags = series.map((s) => s.key)
    this.legendContainer.innerHTML = ""

    const totalSamples = series.reduce((max, s) => Math.max(max, (s.points || []).length), 0)
    if (totalSamples === 1) {
      this.metaEl.textContent = this.i18n.sampleOne || "1 sample"
    } else if (totalSamples > 1) {
      this.metaEl.textContent = (this.i18n.samplesMany || "%{count} samples").replace(
        "%{count}",
        String(totalSamples)
      )
    } else {
      this.metaEl.textContent = ""
    }

    const hint = this.legendSelection.tooltipHint(allTags, this.i18n)

    for (const s of series) {
      const selected = this.legendSelection.isSelected(s.key, allTags)
      const color = readCssVar(s.css_var, "#1d4ed8")
      const lastPt = s.points && s.points.length > 0 ? s.points[s.points.length - 1] : null

      const btn = document.createElement("button")
      btn.type = "button"
      btn.title = hint
      btn.setAttribute("aria-pressed", String(selected))
      btn.className = [
        "inline-flex cursor-pointer items-center gap-1.5 rounded border px-1.5 py-0.5 text-[11px] font-medium transition-opacity duration-150 sm:px-2",
        selected
          ? "border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] text-[var(--tv-ink)]"
          : "border-transparent bg-transparent text-[var(--tv-ink-muted)] opacity-45 hover:opacity-75",
      ].join(" ")

      const swatch = document.createElement("span")
      swatch.className = "inline-block shrink-0 rounded-full"
      swatch.style.width = s.primary ? "12px" : "8px"
      swatch.style.height = s.primary ? "3px" : "2px"
      swatch.style.backgroundColor = color

      const name = document.createElement("span")
      name.textContent = this.seriesLabel(s.key)

      btn.appendChild(swatch)
      btn.appendChild(name)

      if (lastPt) {
        const val = document.createElement("span")
        val.className = "tv-mono text-[10px] text-[var(--tv-ink-secondary)]"
        val.textContent = formatPower(lastPt[1])
        btn.appendChild(val)
      }

      btn.addEventListener("click", () => {
        this.legendSelection.clickTag(s.key, allTags)
        this.renderLegend()
        this.draw()
      })

      this.legendContainer.appendChild(btn)
    }

    this.legendSelection.appendResetPillIfNeeded(this.legendContainer, allTags, this.i18n, () => {
      this.renderLegend()
      this.draw()
    })
  },

  draw() {
    const rect = this.canvasWrap.getBoundingClientRect()
    const width = Math.max(Math.floor(rect.width), 200)
    const height = Math.max(Math.floor(rect.height), 140)
    const dpr = Math.min(window.devicePixelRatio || 1, 2)

    this.canvas.width = Math.round(width * dpr)
    this.canvas.height = Math.round(height * dpr)
    this.canvas.style.width = `${width}px`
    this.canvas.style.height = `${height}px`

    const ctx = this.canvas.getContext("2d")
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
    ctx.clearRect(0, 0, width, height)

    const gridColor = readCssVar("--tv-chart-grid", "rgba(15,23,34,0.08)")
    const zeroColor = readCssVar("--tv-chart-zero", "rgba(15,23,34,0.28)")
    const axisColor = readCssVar("--tv-chart-axis", "#5c6d82")
    const monoFont = readCssVar("--tv-font-mono", "ui-monospace, monospace")
    const sansFont = readCssVar("--tv-font-sans", "ui-sans-serif, sans-serif")

    const allSeries = this.payload?.series || []
    const allTags = allSeries.map((s) => s.key)
    const visibleSeries = allSeries.filter(
      (s) => this.legendSelection.isSelected(s.key, allTags) && (s.points || []).length > 0
    )

    if (allSeries.length === 0 || allSeries.every((s) => (s.points || []).length === 0)) {
      this.lastGeom = null
      this.tooltip.classList.add("hidden")
      ctx.fillStyle = axisColor
      ctx.font = `500 12px ${sansFont}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      ctx.fillText(
        this.i18n.emptyState || "No consumption samples recorded in this range",
        width / 2,
        height / 2
      )
      return
    }

    if (visibleSeries.length === 0) {
      this.lastGeom = null
      this.tooltip.classList.add("hidden")
      ctx.fillStyle = axisColor
      ctx.font = `500 12px ${sansFont}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      ctx.fillText(
        this.i18n.allHidden || "All series hidden — click a legend item or All to display",
        width / 2,
        height / 2
      )
      return
    }

    let maxVal = 0
    for (const s of visibleSeries) {
      for (const [, v] of s.points) {
        if (typeof v === "number" && v > maxVal) maxVal = v
      }
    }

    const { max: yMax, ticks: yTicks } = computeNiceMaxTicks(maxVal, 4)

    const narrow = width < 460
    const padLeft = narrow ? 44 : 58
    const padRight = narrow ? 10 : 14
    const padTop = 10
    const padBottom = 26
    const plotW = Math.max(width - padLeft - padRight, 40)
    const plotH = Math.max(height - padTop - padBottom, 40)

    const domainStartMs = this.payload.from_ms || visibleSeries[0].points[0][0]
    const domainEndMs = Math.max(
      this.payload.to_ms || visibleSeries[0].points[visibleSeries[0].points.length - 1][0],
      domainStartMs + 1000
    )
    const spanMs = domainEndMs - domainStartMs

    this.lastGeom = { padLeft, padTop, plotW, plotH, domainStartMs, domainEndMs }

    const xOf = (t) => padLeft + ((t - domainStartMs) / spanMs) * plotW
    const yOf = (v) => padTop + plotH - (Math.max(0, v) / yMax) * plotH

    // Horizontal gridlines & Y-axis labels
    ctx.font = `500 ${narrow ? 9 : 10}px ${monoFont}`
    ctx.textAlign = "right"
    ctx.textBaseline = "middle"
    for (const tick of yTicks) {
      const y = Math.round(yOf(tick)) + 0.5
      ctx.strokeStyle = tick === 0 ? zeroColor : gridColor
      ctx.lineWidth = tick === 0 ? 1.15 : 1
      ctx.beginPath()
      ctx.moveTo(padLeft, y)
      ctx.lineTo(padLeft + plotW, y)
      ctx.stroke()

      ctx.fillStyle = axisColor
      ctx.fillText(formatAxisPower(tick, narrow), padLeft - 6, y)
    }

    // X-axis ticks
    const minTicks = plotW < 260 ? 2 : 3
    const tickCount = Math.max(minTicks, Math.min(7, Math.floor(plotW / 100)))
    ctx.textAlign = "center"
    ctx.textBaseline = "top"
    ctx.fillStyle = axisColor
    for (let i = 0; i <= tickCount; i++) {
      const t = domainStartMs + (spanMs * i) / tickCount
      const x = xOf(t)
      ctx.beginPath()
      ctx.strokeStyle = gridColor
      ctx.lineWidth = 1
      ctx.moveTo(Math.round(x) + 0.5, padTop)
      ctx.lineTo(Math.round(x) + 0.5, padTop + plotH)
      ctx.stroke()

      const label =
        i === tickCount && this.payload.is_live
          ? this.i18n.now || "NOW"
          : formatLocalAxisTick(t, spanMs, this.payload.timezone)
      const halfW = ctx.measureText(label).width / 2 + 4
      const clampedX = Math.max(padLeft + halfW, Math.min(width - halfW, x))
      ctx.fillText(label, clampedX, padTop + plotH + 7)
    }

    const gapThreshold = computeGapThreshold(visibleSeries, spanMs, this.payload.bucket_seconds || 0)
    const drawOrder = [
      ...visibleSeries.filter((s) => !s.primary),
      ...visibleSeries.filter((s) => s.primary),
    ]

    ctx.save()
    ctx.beginPath()
    ctx.rect(padLeft, padTop, plotW, plotH)
    ctx.clip()

    for (const s of drawOrder) {
      const color = readCssVar(s.css_var, "#1d4ed8")
      const pts = s.points
      ctx.strokeStyle = color
      ctx.lineWidth = s.line_width || (s.primary ? 2.4 : 1.45)
      ctx.lineJoin = "round"
      ctx.lineCap = "round"
      ctx.beginPath()

      let prevT = null
      let drawing = false
      for (const [t, v] of pts) {
        if (typeof v !== "number") {
          drawing = false
          prevT = null
          continue
        }
        const x = xOf(t)
        const y = yOf(v)
        if (!drawing || (prevT !== null && t - prevT > gapThreshold)) {
          ctx.moveTo(x, y)
          drawing = true
        } else {
          ctx.lineTo(x, y)
        }
        prevT = t
      }
      ctx.stroke()
    }

    ctx.restore()

    if (this.brush) {
      this.brush.draw(ctx, this.lastGeom, width)
    }

    if (this.hoverMs !== null && !this.brush?.isDragging()) {
      const maxDist = Math.max(gapThreshold, spanMs * 0.04)
      const matched = []
      let snapT = null

      for (const s of visibleSeries) {
        const pt = findNearestPoint(s.points, this.hoverMs, maxDist)
        if (pt) {
          matched.push({ series: s, pt })
          if (snapT === null || s.primary) snapT = pt[0]
        }
      }

      if (matched.length > 0 && snapT !== null) {
        const cx = xOf(snapT)
        if (cx >= padLeft && cx <= padLeft + plotW) {
          ctx.save()
          ctx.strokeStyle = axisColor
          ctx.lineWidth = 1
          ctx.setLineDash([3, 3])
          ctx.beginPath()
          ctx.moveTo(Math.round(cx) + 0.5, padTop)
          ctx.lineTo(Math.round(cx) + 0.5, padTop + plotH)
          ctx.stroke()
          ctx.setLineDash([])

          for (const { series, pt } of matched) {
            const color = readCssVar(series.css_var, "#1d4ed8")
            ctx.fillStyle = color
            ctx.beginPath()
            ctx.arc(xOf(pt[0]), yOf(pt[1]), series.primary ? 4 : 3, 0, Math.PI * 2)
            ctx.fill()
            ctx.strokeStyle = readCssVar("--tv-surface", "#ffffff")
            ctx.lineWidth = 1.5
            ctx.stroke()
          }
          ctx.restore()

          if (this.isPointerLocal) {
            this.renderTooltip(matched, snapT, cx, width)
          } else {
            this.tooltip.classList.add("hidden")
          }
          return
        }
      }
    }

    this.tooltip.classList.add("hidden")
  },

  renderTooltip(matched, snapT, cx, canvasWidth) {
    const totalMatch = matched.find((m) => m.series.key === "total")
    const totalVal = totalMatch ? totalMatch.pt[1] : null

    const header = formatTooltipTime(
      snapT,
      this.payload.bucket_mode,
      this.payload.bucket_seconds || 0,
      this.payload.timezone
    )

    const rowsHtml = matched
      .map(({ series, pt }) => {
        const color = readCssVar(series.css_var, "#1d4ed8")
        const share =
          !series.primary && totalVal && totalVal > 0
            ? `<span class="ml-1.5 text-[10px] opacity-65">(${Math.round((pt[1] / totalVal) * 100)}%)</span>`
            : ""
        return `
          <div class="flex items-center justify-between gap-4 py-0.5">
            <span class="flex items-center gap-1.5 truncate">
              <span class="inline-block h-2 w-2 shrink-0 rounded-full" style="background:${color}"></span>
              <span class="${series.primary ? "font-semibold" : "opacity-90"}">${this.seriesLabel(series.key)}</span>
            </span>
            <span class="tv-mono shrink-0 ${series.primary ? "font-semibold" : ""}">${formatPower(pt[1])}${share}</span>
          </div>
        `
      })
      .join("")

    this.tooltip.innerHTML = `
      <div class="tv-mono mb-1 border-b border-white/10 pb-1 text-[10px] opacity-75">${header}</div>
      ${rowsHtml}
    `
    this.tooltip.classList.remove("hidden")

    const tipW = this.tooltip.offsetWidth || 190
    const rawLeft = cx + 14 + tipW > canvasWidth ? cx - tipW - 14 : cx + 14
    const left = Math.max(8, Math.min(Math.max(8, canvasWidth - tipW - 8), rawLeft))
    this.tooltip.style.left = `${left}px`
  },
}
