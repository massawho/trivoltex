// HiDPI Canvas chart for OverviewLive's Power Distribution Curve across any time range.
// Features:
// - Proportional time X-axis ([from_ms, to_ms]) with adaptive SQL bucketing (Raw / 1m / 5m / 30m / 2h)
// - Bidirectional meters: 0 W reference line + exact zero-crossing split area fills
//   (emerald for pt < 0 exporting surplus; amber for pt >= 0 importing from grid)
// - Unidirectional / load meters: crisp overlaid lines in distinct high-contrast accents
// - Datadog-style click-and-drag brush-to-zoom (`select_range`), Escape cancel, dblclick reset (`reset_range`)
// - Smart solo-first legend tag selection with `All` reset pill and responsive Y-axis auto-scaling
// - Cross-chart time hover synchronization with HourlyEnergyChart
// - Instant light/dark theme redraw via MutationObserver

import {
  LegendSelection,
  createBrushController,
  pad2,
  readCssVar,
} from "./chart_interactions"

const OVERVIEW_HOVER_EVENT = "trivoltex:overview-hover"

function computeNicePowerTicks(minVal, maxVal) {
  const rawSpan = Math.max(maxVal - minVal, 100)
  const roughStep = rawSpan / 4
  const magnitude = Math.pow(10, Math.floor(Math.log10(roughStep)))
  const residual = roughStep / magnitude
  let niceUnit = 1
  if (residual <= 1) niceUnit = 1
  else if (residual <= 2) niceUnit = 2
  else if (residual <= 2.5) niceUnit = 2.5
  else if (residual <= 5) niceUnit = 5
  else niceUnit = 10

  const step = niceUnit * magnitude
  const niceMin = Math.floor(minVal / step) * step
  const niceMax = Math.ceil(maxVal / step) * step
  const ticks = []
  for (let v = niceMin; v <= niceMax + step * 0.001; v += step) {
    ticks.push(Math.abs(v) < 1e-6 ? 0 : v)
  }
  return { domainMin: niceMin, domainMax: niceMax, ticks }
}

function formatAxisPower(val, useKw) {
  if (Math.abs(val) < 1e-6) return "0 W"
  if (useKw) {
    const kw = val / 1000
    return Number.isInteger(kw) ? `${kw.toFixed(0)} kW` : `${kw.toFixed(1)} kW`
  }
  return `${Math.round(val)} W`
}

function formatPowerReading(val) {
  if (typeof val !== "number" || Number.isNaN(val)) return "—"
  if (Math.abs(val) >= 1000) {
    return `${(val / 1000).toFixed(2)} kW`
  }
  return `${val.toFixed(1)} W`
}

function formatAxisTimestamp(ms, spanMs, timezone) {
  const d = new Date(ms)
  const opts = { hourCycle: "h23" }
  if (timezone) opts.timeZone = timezone

  if (spanMs > 72 * 3600 * 1000) {
    opts.month = "2-digit"
    opts.day = "2-digit"
  } else if (spanMs > 25 * 3600 * 1000) {
    opts.month = "2-digit"
    opts.day = "2-digit"
    opts.hour = "2-digit"
    opts.minute = "2-digit"
  } else if (spanMs > 2 * 3600 * 1000) {
    opts.hour = "2-digit"
    opts.minute = "2-digit"
  } else {
    opts.hour = "2-digit"
    opts.minute = "2-digit"
    opts.second = "2-digit"
  }

  try {
    const parts = new Intl.DateTimeFormat("en-GB", opts).formatToParts(d)
    const get = (t) => parts.find((p) => p.type === t)?.value || "00"
    const hh = get("hour") === "24" ? "00" : get("hour")
    if (spanMs > 72 * 3600 * 1000) return `${get("day")}/${get("month")}`
    if (spanMs > 25 * 3600 * 1000) return `${get("day")}/${get("month")} ${hh}:${get("minute")}`
    if (spanMs > 2 * 3600 * 1000) return `${hh}:${get("minute")}`
    return `${hh}:${get("minute")}:${get("second")}`
  } catch (_err) {
    return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`
  }
}

function formatTooltipTimestamp(ms, bucketSeconds, timezone) {
  const d = new Date(ms)
  const locale = document.documentElement.lang || undefined
  const opts = {
    month: "short",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  }
  if (bucketSeconds === 0) opts.second = "2-digit"
  if (timezone) opts.timeZone = timezone

  try {
    const startStr = new Intl.DateTimeFormat(locale, opts).format(d)
    if (bucketSeconds > 0) {
      const endOpts = { hour: "2-digit", minute: "2-digit", hour12: false }
      if (timezone) endOpts.timeZone = timezone
      const endStr = new Intl.DateTimeFormat(locale, endOpts).format(
        new Date(ms + bucketSeconds * 1000)
      )
      return `${startStr} – ${endStr}`
    }
    return startStr
  } catch (_err) {
    return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`
  }
}

function computeGapThreshold(points, bucketSeconds, spanMs) {
  if (bucketSeconds > 0) {
    return Math.max(bucketSeconds * 1000 * 1.6, 60_000)
  }
  const deltas = []
  for (let i = 1; i < points.length; i++) {
    const dt = points[i][0] - points[i - 1][0]
    if (dt > 0) deltas.push(dt)
  }
  if (deltas.length >= 2) {
    deltas.sort((a, b) => a - b)
    const median = deltas[Math.floor(deltas.length / 2)]
    return Math.max(median * 4, 30_000)
  }
  return Math.max(spanMs * 0.15, 30_000)
}

function findNearestPoint(points, targetT, toleranceMs) {
  if (!points || points.length === 0) return null
  let lo = 0
  let hi = points.length - 1
  while (lo < hi) {
    const mid = (lo + hi) >> 1
    if (points[mid][0] < targetT) lo = mid + 1
    else hi = mid
  }

  let best = points[lo]
  let bestDist = Math.abs(best[0] - targetT)
  if (lo > 0) {
    const prev = points[lo - 1]
    const prevDist = Math.abs(prev[0] - targetT)
    if (prevDist < bestDist) {
      best = prev
      bestDist = prevDist
    }
  }
  return bestDist <= toleranceMs ? best : null
}

export const DailyPowerChart = {
  mounted() {
    this.legendSelection = new LegendSelection()
    this.hoverT = null
    this.externalHoverBand = null
    this.payload = {
      from_ms: 0,
      to_ms: 0,
      timezone: null,
      is_live: false,
      viewing_today: false,
      bucket_seconds: 300,
      bucket_label: "5m avg",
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
        this.applyPayload(parsed)
      }
    } catch (_err) {
      // Keep default empty payload
    }

    this.buildDom()
    this.syncLegend()
    this.draw()

    this.handleEvent("overview:update", (data) => {
      if (!data || !data.power_chart) return
      const rangeChanged =
        data.power_chart.from_ms !== this.payload.from_ms ||
        data.power_chart.to_ms !== this.payload.to_ms
      this.applyPayload(data.power_chart)
      if (rangeChanged) {
        this.hoverT = null
        this.externalHoverBand = null
        if (this.brush) this.brush.cancel()
      }
      this.syncLegend()
      this.draw()
    })

    this.onExternalHover = (e) => {
      const detail = e.detail
      if (!detail || detail.sourceId === this.el.id) return
      if (this.brush && this.brush.isDragging()) return

      const nextBand =
        typeof detail.startMs === "number" && typeof detail.endMs === "number"
          ? { startMs: detail.startMs, endMs: detail.endMs }
          : null

      const syncedT = detail.t ?? detail.ms
      const nextExtT =
        nextBand === null && typeof syncedT === "number" ? syncedT : null

      const prevBand = this.externalHoverBand
      const bandChanged =
        (prevBand === null) !== (nextBand === null) ||
        (prevBand &&
          nextBand &&
          (prevBand.startMs !== nextBand.startMs || prevBand.endMs !== nextBand.endMs))

      const tChanged = this.externalHoverT !== nextExtT

      if (bandChanged || tChanged) {
        this.externalHoverBand = nextBand
        this.externalHoverT = nextExtT
        if (nextExtT !== null) {
          this.hoverT = nextExtT
        } else if (nextBand === null && syncedT === null) {
          this.hoverT = null
        }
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

  applyPayload(raw) {
    const rawSeries = Array.isArray(raw.series) ? raw.series : []
    const normalizedSeries = rawSeries.map((s) => {
      const points = Array.isArray(s.points)
        ? s.points.filter((pair) => Array.isArray(pair) && pair.length >= 2 && typeof pair[1] === "number")
        : []
      const latestVal = points.length > 0 ? points[points.length - 1][1] : null
      return { ...s, points, latestVal }
    })

    this.payload = {
      from_ms: Number(raw.from_ms || 0),
      to_ms: Number(raw.to_ms || 0),
      timezone: raw.timezone || null,
      is_live: Boolean(raw.is_live),
      viewing_today: Boolean(raw.viewing_today),
      bucket_mode: raw.bucket_mode || "avg",
      bucket_seconds: Number(raw.bucket_seconds || 0),
      bucket_label: raw.bucket_label || "5m avg",
      series: normalizedSeries,
    }
  },

  buildDom() {
    this.el.innerHTML = ""

    this.legendEl = document.createElement("div")
    this.legendEl.className = "mb-3 flex flex-wrap items-center justify-between gap-2"
    this.legendLeft = document.createElement("div")
    this.legendLeft.className = "flex flex-wrap items-center gap-1.5"
    this.legendRight = document.createElement("div")
    this.legendRight.className = "tv-mono text-[11px] text-[var(--tv-ink-muted)]"
    this.legendEl.appendChild(this.legendLeft)
    this.legendEl.appendChild(this.legendRight)

    this.canvasWrap = document.createElement("div")
    this.canvasWrap.className = "relative h-[286px] w-full select-none"

    this.canvas = document.createElement("canvas")
    this.canvas.className = "block h-full w-full cursor-crosshair"
    this.canvas.setAttribute("role", "img")
    this.canvas.setAttribute(
      "aria-label",
      this.i18n.ariaPower || "Active power distribution curve across all meters"
    )

    this.tooltipEl = document.createElement("div")
    this.tooltipEl.className =
      "pointer-events-none absolute top-2 z-10 hidden min-w-[210px] max-w-[300px] rounded-md border px-2.5 py-2 text-xs shadow-lg"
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
          this.hoverT = null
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

  seriesColor(s) {
    if (s.mode === "bidirectional") {
      return typeof s.latestVal === "number" && s.latestVal < 0
        ? readCssVar("--tv-export", "#047857")
        : readCssVar("--tv-warn", "#b45309")
    }
    return readCssVar(s.css_var || "--tv-meter-0", "#0284c7")
  },

  syncLegend() {
    const series = this.payload.series || []
    const allTags = series.map((s) => s.id)
    const tooltipHint = this.legendSelection.tooltipHint(allTags, this.i18n)

    this.legendLeft.innerHTML = ""

    const exportColor = readCssVar("--tv-export", "#047857")
    const importColor = readCssVar("--tv-warn", "#b45309")

    for (const s of series) {
      const selected = this.legendSelection.isSelected(s.id, allTags)

      const btn = document.createElement("button")
      btn.type = "button"
      btn.dataset.seriesId = s.id
      btn.title = tooltipHint
      btn.className = selected
        ? "inline-flex cursor-pointer items-center gap-1.5 rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-2 py-1 text-[11px] font-medium text-[var(--tv-ink)] transition-all duration-150 hover:border-[var(--tv-border-strong)]"
        : "inline-flex cursor-pointer items-center gap-1.5 rounded border border-[var(--tv-border)] bg-transparent px-2 py-1 text-[11px] font-medium text-[var(--tv-ink-muted)] opacity-40 transition-all duration-150 hover:opacity-70"
      btn.setAttribute("aria-pressed", String(selected))

      const swatch = document.createElement("span")
      swatch.className = "inline-block h-2.5 w-2.5 shrink-0 rounded-full"
      if (s.mode === "bidirectional") {
        swatch.style.background = `linear-gradient(135deg, ${exportColor} 50%, ${importColor} 50%)`
      } else {
        swatch.style.backgroundColor = this.seriesColor(s)
      }

      const nameSpan = document.createElement("span")
      nameSpan.className = "max-w-[160px] truncate font-medium"
      nameSpan.textContent = s.name

      btn.appendChild(swatch)
      btn.appendChild(nameSpan)

      if (s.mode === "bidirectional") {
        const tag = document.createElement("span")
        tag.className = "tv-mono text-[10px] text-[var(--tv-ink-muted)]"
        tag.textContent = this.i18n.bidirBadge || "Grid"
        btn.appendChild(tag)
      }

      if (typeof s.latestVal === "number") {
        const valSpan = document.createElement("span")
        valSpan.className = "tv-mono font-semibold"
        valSpan.style.color = !selected
          ? "var(--tv-ink-muted)"
          : s.mode === "bidirectional"
            ? s.latestVal < 0
              ? exportColor
              : importColor
            : "var(--tv-ink-secondary)"
        valSpan.textContent = formatPowerReading(s.latestVal)
        btn.appendChild(valSpan)
      }

      btn.addEventListener("click", () => {
        this.legendSelection.clickTag(s.id, allTags)
        this.syncLegend()
        this.draw()
      })

      this.legendLeft.appendChild(btn)
    }

    this.legendSelection.appendResetPillIfNeeded(this.legendLeft, allTags, this.i18n, () => {
      this.syncLegend()
      this.draw()
    })

    const populatedTimestamps = new Set()
    for (const s of series) {
      if (!this.legendSelection.isSelected(s.id, allTags)) continue
      for (const [t] of s.points) populatedTimestamps.add(t)
    }

    const template = this.i18n.activeSamples || "__COUNT__ samples"
    this.legendRight.textContent = template.replace("__COUNT__", String(populatedTimestamps.size))
  },

  broadcastHover(t) {
    window.dispatchEvent(
      new CustomEvent(OVERVIEW_HOVER_EVENT, {
        detail: { sourceId: this.el.id, t },
      })
    )
  },

  onPointerMove(clientX) {
    if (!this.plotGeom) return
    const rect = this.canvas.getBoundingClientRect()
    const x = clientX - rect.left
    const { padLeft, plotW, domainStartMs, spanT } = this.plotGeom

    const clamped = Math.max(padLeft, Math.min(padLeft + plotW, x))
    const frac = (clamped - padLeft) / Math.max(plotW, 1)
    const rawT = domainStartMs + frac * spanT

    const bucketMs = this.payload.bucket_seconds > 0 ? this.payload.bucket_seconds * 1000 : 0
    const snappedT = bucketMs > 0 ? Math.floor(rawT / bucketMs) * bucketMs : Math.round(rawT)

    if (this.hoverT !== snappedT) {
      this.hoverT = snappedT
      this.draw()
    }
    this.broadcastHover(snappedT)
  },

  clearHover(broadcast = false) {
    if (this.hoverT !== null) {
      this.hoverT = null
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
    const height = Math.max(Math.floor(rect.height), 220)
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
    const zeroColor = readCssVar("--tv-chart-zero", "rgba(15,23,34,0.32)")
    const axisColor = readCssVar("--tv-chart-axis", "#5c6d82")
    const exportColor = readCssVar("--tv-export", "#047857")
    const importColor = readCssVar("--tv-warn", "#b45309")
    const exportFill = readCssVar("--tv-overview-export-fill", "rgba(4,120,87,0.14)")
    const importFill = readCssVar("--tv-overview-import-fill", "rgba(180,83,9,0.13)")
    const hourHoverFill = readCssVar("--tv-overview-hour-hover", "rgba(15,23,34,0.045)")
    const monoFont = readCssVar("--tv-font-mono", "ui-monospace, monospace")
    const sansFont = readCssVar("--tv-font-sans", "sans-serif")

    const allSeries = this.payload.series || []
    const allTags = allSeries.map((s) => s.id)
    const visible = allSeries.filter((s) => this.legendSelection.isSelected(s.id, allTags))

    if (allSeries.length === 0 || visible.length === 0) {
      ctx.fillStyle = axisColor
      ctx.font = `12px ${sansFont}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      const msg =
        allSeries.length === 0
          ? this.i18n.emptyNoPower || "No active power samples recorded in this range"
          : this.i18n.allHidden || "All series hidden — click a legend item or All to display"
      ctx.fillText(msg, width / 2, height / 2)
      this.tooltipEl.classList.add("hidden")
      this.plotGeom = null
      return
    }

    // Y-axis domain computed strictly from currently visible series
    const hasBidir = visible.some((s) => s.mode === "bidirectional")
    let minVal = hasBidir ? 0 : Infinity
    let maxVal = hasBidir ? 0 : -Infinity
    let hasAnyPoint = false

    for (const s of visible) {
      for (const [, v] of s.points) {
        if (typeof v !== "number" || Number.isNaN(v)) continue
        hasAnyPoint = true
        if (v < minVal) minVal = v
        if (v > maxVal) maxVal = v
      }
    }

    if (!hasAnyPoint || !Number.isFinite(minVal) || !Number.isFinite(maxVal)) {
      ctx.fillStyle = axisColor
      ctx.font = `12px ${sansFont}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      ctx.fillText(
        this.i18n.emptyNoPower || "No active power samples recorded in this range",
        width / 2,
        height / 2
      )
      this.tooltipEl.classList.add("hidden")
      this.plotGeom = null
      return
    }

    if (!hasBidir && minVal > 0) {
      minVal = 0
    }
    const rawRange = maxVal - minVal
    const pad = rawRange === 0 ? Math.max(Math.abs(maxVal) * 0.2, 100) : rawRange * 0.08
    const paddedMin = minVal < 0 ? minVal - pad : 0
    const paddedMax = maxVal > 0 ? maxVal + pad : hasBidir ? pad * 0.4 : 0
    const { domainMin, domainMax, ticks: yTickValues } = computeNicePowerTicks(paddedMin, paddedMax)

    const useKw = Math.max(Math.abs(domainMin), Math.abs(domainMax)) >= 1000

    const padLeft = 60
    const padRight = 16
    const padTop = 16
    const padBottom = 26
    const plotW = Math.max(width - padLeft - padRight, 40)
    const plotH = Math.max(height - padTop - padBottom, 40)

    const domainStartMs = this.payload.from_ms
    const domainEndMs = Math.max(this.payload.to_ms, domainStartMs + 1000)
    const spanT = Math.max(domainEndMs - domainStartMs, 1000)

    const xOfT = (t) => padLeft + ((t - domainStartMs) / spanT) * plotW
    const yOf = (v) =>
      padTop + plotH - ((v - domainMin) / Math.max(domainMax - domainMin, 1e-6)) * plotH

    this.plotGeom = {
      padLeft,
      padRight,
      padTop,
      padBottom,
      plotW,
      plotH,
      domainStartMs,
      domainEndMs,
      spanT,
      xOfT,
      yOf,
    }

    // Highlight external hovered time slot band (when hovering a bar in HourlyEnergyChart)
    if (this.externalHoverBand && this.hoverT === null && !(this.brush && this.brush.isDragging())) {
      const x1 = Math.max(padLeft, xOfT(this.externalHoverBand.startMs))
      const x2 = Math.min(padLeft + plotW, xOfT(this.externalHoverBand.endMs))
      if (x2 > x1) {
        ctx.fillStyle = hourHoverFill
        ctx.fillRect(x1, padTop, Math.max(2, x2 - x1), plotH)
      }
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
      ctx.fillText(formatAxisPower(val, useKw), padLeft - 8, y)
    }

    // Vertical guide hairlines & adaptive X-axis local clock ticks
    const tickCount = width < 520 ? 4 : 6
    ctx.font = `11px ${monoFont}`
    ctx.textBaseline = "top"

    for (let i = 0; i <= tickCount; i++) {
      const frac = i / tickCount
      const t = domainStartMs + frac * spanT
      const x = padLeft + frac * plotW

      if (i > 0 && i < tickCount) {
        ctx.strokeStyle = gridColor
        ctx.lineWidth = 1
        ctx.beginPath()
        ctx.moveTo(Math.round(x) + 0.5, padTop)
        ctx.lineTo(Math.round(x) + 0.5, padTop + plotH)
        ctx.stroke()
      }

      ctx.fillStyle = axisColor
      if (i === 0) ctx.textAlign = "left"
      else if (i === tickCount) ctx.textAlign = "right"
      else ctx.textAlign = "center"
      ctx.fillText(formatAxisTimestamp(t, spanT, this.payload.timezone), x, padTop + plotH + 8)
    }

    // Current-time marker when viewing live Today (or when NOW falls strictly inside range)
    const nowMs = Date.now()
    if (this.payload.is_live && nowMs > domainStartMs && nowMs < domainEndMs) {
      const nowX = Math.round(xOfT(nowMs)) + 0.5
      ctx.save()
      ctx.strokeStyle = readCssVar("--tv-border-strong", "#94a3b8")
      ctx.lineWidth = 1
      ctx.setLineDash([2, 3])
      ctx.beginPath()
      ctx.moveTo(nowX, padTop)
      ctx.lineTo(nowX, padTop + plotH)
      ctx.stroke()

      ctx.font = `600 9px ${monoFont}`
      ctx.fillStyle = axisColor
      ctx.textAlign = nowX > padLeft + plotW - 36 ? "right" : "left"
      ctx.textBaseline = "bottom"
      ctx.fillText(
        this.i18n.nowLabel || "NOW",
        nowX > padLeft + plotW - 36 ? nowX - 4 : nowX + 4,
        padTop - 2
      )
      ctx.restore()
    }

    // Explicit 0 W horizontal reference line
    if (domainMin <= 0 && domainMax >= 0) {
      const zeroY = Math.round(yOf(0)) + 0.5
      ctx.save()
      ctx.strokeStyle = zeroColor
      ctx.lineWidth = 1.25
      ctx.setLineDash([4, 4])
      ctx.beginPath()
      ctx.moveTo(padLeft, zeroY)
      ctx.lineTo(padLeft + plotW, zeroY)
      ctx.stroke()

      if (hasBidir) {
        ctx.font = `600 10px ${monoFont}`
        ctx.fillStyle = axisColor
        ctx.textAlign = "right"
        ctx.textBaseline = "bottom"
        ctx.fillText("0 W", padLeft + plotW - 4, zeroY - 3)
      }
      ctx.restore()
    }

    // 1) Bidirectional meters: zero-crossed emerald (export) & amber (import) fills + strokes
    const zeroY = yOf(0)
    const bidirSeries = visible.filter((s) => s.mode === "bidirectional")
    for (const s of bidirSeries) {
      const gapMs = computeGapThreshold(s.points, this.payload.bucket_seconds, spanT)
      this.drawBidirectionalSeries(ctx, s, xOfT, yOf, zeroY, gapMs, {
        exportColor,
        importColor,
        exportFill,
        importFill,
      })
    }

    // 2) Unidirectional / load meters: crisp overlaid lines on top
    const unidirSeries = visible.filter((s) => s.mode !== "bidirectional")
    for (const s of unidirSeries) {
      const gapMs = computeGapThreshold(s.points, this.payload.bucket_seconds, spanT)
      this.drawUnidirectionalSeries(ctx, s, xOfT, yOf, gapMs, this.seriesColor(s))
    }

    // Active brush selection band (suppresses hover overlay while dragging)
    if (this.brush && this.brush.isDragging()) {
      this.brush.draw(ctx, this.plotGeom, width)
      this.tooltipEl.classList.add("hidden")
      return
    }

    // 3) Hover crosshair, active dots, and floating tooltip
    if (this.hoverT !== null) {
      this.drawHoverOverlay(ctx, visible, xOfT, yOf, width, spanT, {
        exportColor,
        importColor,
      })
    } else {
      this.tooltipEl.classList.add("hidden")
    }
  },

  drawBidirectionalSeries(ctx, series, xOfT, yOf, zeroY, gapMs, colors) {
    const pts = series.points
    if (!pts || pts.length === 0) return

    const dash = series.role_index > 0 ? [6, 3] : []

    const runs = []
    let currentRun = []
    for (const [t, v] of pts) {
      if (currentRun.length > 0 && t - currentRun[currentRun.length - 1][0] > gapMs) {
        runs.push(currentRun)
        currentRun = []
      }
      currentRun.push([t, v])
    }
    if (currentRun.length > 0) runs.push(currentRun)

    for (const run of runs) {
      if (run.length === 1) {
        const [t, v] = run[0]
        const x = xOfT(t)
        const y = yOf(v)
        ctx.save()
        ctx.fillStyle = v < 0 ? colors.exportColor : colors.importColor
        ctx.beginPath()
        ctx.arc(x, y, 3, 0, Math.PI * 2)
        ctx.fill()
        ctx.restore()
        continue
      }

      for (let i = 0; i < run.length - 1; i++) {
        const [t1, v1] = run[i]
        const [t2, v2] = run[i + 1]
        const x1 = xOfT(t1)
        const y1 = yOf(v1)
        const x2 = xOfT(t2)
        const y2 = yOf(v2)

        const crossesZero = (v1 < 0 && v2 > 0) || (v1 > 0 && v2 < 0)

        if (crossesZero) {
          const frac = (0 - v1) / (v2 - v1)
          const xz = x1 + frac * (x2 - x1)
          this.fillAndStrokeTrapezoid(ctx, x1, y1, xz, zeroY, zeroY, v1 < 0, colors, dash)
          this.fillAndStrokeTrapezoid(ctx, xz, zeroY, x2, y2, zeroY, v2 < 0, colors, dash)
        } else {
          const isExport = v1 < 0 || v2 < 0
          this.fillAndStrokeTrapezoid(ctx, x1, y1, x2, y2, zeroY, isExport, colors, dash)
        }
      }
    }
  },

  fillAndStrokeTrapezoid(ctx, x1, y1, x2, y2, zeroY, isExport, colors, dash) {
    ctx.save()
    ctx.fillStyle = isExport ? colors.exportFill : colors.importFill
    ctx.beginPath()
    ctx.moveTo(x1, zeroY)
    ctx.lineTo(x1, y1)
    ctx.lineTo(x2, y2)
    ctx.lineTo(x2, zeroY)
    ctx.closePath()
    ctx.fill()

    ctx.strokeStyle = isExport ? colors.exportColor : colors.importColor
    ctx.lineWidth = 2.1
    ctx.lineCap = "round"
    ctx.lineJoin = "round"
    if (dash.length > 0) ctx.setLineDash(dash)
    ctx.beginPath()
    ctx.moveTo(x1, y1)
    ctx.lineTo(x2, y2)
    ctx.stroke()
    ctx.restore()
  },

  drawUnidirectionalSeries(ctx, series, xOfT, yOf, gapMs, strokeColor) {
    const pts = series.points
    if (!pts || pts.length === 0) return

    ctx.save()
    ctx.strokeStyle = strokeColor
    ctx.lineWidth = 2.0
    ctx.lineCap = "round"
    ctx.lineJoin = "round"

    let drawing = false
    let prevT = null
    let runLen = 0
    let lastCoord = null
    const isolatedDots = []

    ctx.beginPath()
    for (const [t, v] of pts) {
      const x = xOfT(t)
      const y = yOf(v)

      if (prevT !== null && t - prevT > gapMs) {
        if (runLen === 1 && lastCoord) isolatedDots.push(lastCoord)
        drawing = false
        runLen = 0
      }

      if (!drawing) {
        ctx.moveTo(x, y)
        drawing = true
      } else {
        ctx.lineTo(x, y)
      }

      prevT = t
      runLen += 1
      lastCoord = { x, y }
    }
    if (runLen === 1 && lastCoord) isolatedDots.push(lastCoord)
    ctx.stroke()

    if (isolatedDots.length > 0) {
      ctx.fillStyle = strokeColor
      for (const dot of isolatedDots) {
        ctx.beginPath()
        ctx.arc(dot.x, dot.y, 2.8, 0, Math.PI * 2)
        ctx.fill()
      }
    }
    ctx.restore()
  },

  drawHoverOverlay(ctx, visible, xOfT, yOf, width, spanT, colors) {
    const { padTop, plotH } = this.plotGeom
    const hx = xOfT(this.hoverT)

    const toleranceMs =
      this.payload.bucket_seconds > 0
        ? this.payload.bucket_seconds * 1000 * 0.75
        : Math.max(spanT * 0.02, 15_000)

    ctx.save()
    ctx.strokeStyle = readCssVar("--tv-border-strong", "#94a3b8")
    ctx.lineWidth = 1
    ctx.setLineDash([3, 3])
    ctx.beginPath()
    ctx.moveTo(Math.round(hx) + 0.5, padTop)
    ctx.lineTo(Math.round(hx) + 0.5, padTop + plotH)
    ctx.stroke()
    ctx.restore()

    const rows = []
    for (const s of visible) {
      const nearest = findNearestPoint(s.points, this.hoverT, toleranceMs)
      const val = nearest ? nearest[1] : null
      let color = this.seriesColor(s)
      let dirTag = null

      if (s.mode === "bidirectional") {
        if (typeof val === "number") {
          color = val < 0 ? colors.exportColor : colors.importColor
          dirTag = val < 0 ? this.i18n.exportTag || "Export" : this.i18n.importTag || "Import"
        } else {
          color = readCssVar("--tv-ink-muted", "#94a3b8")
        }
      }

      if (typeof val === "number") {
        const dotX = xOfT(nearest[0])
        const hy = yOf(val)
        ctx.save()
        ctx.fillStyle = color
        ctx.strokeStyle = readCssVar("--tv-surface", "#ffffff")
        ctx.lineWidth = 2
        ctx.beginPath()
        ctx.arc(dotX, hy, 4, 0, Math.PI * 2)
        ctx.fill()
        ctx.stroke()
        ctx.restore()
      }

      rows.push({ name: s.name, color, val, dirTag })
    }

    this.tooltipEl.innerHTML = ""

    const header = document.createElement("div")
    header.className = "tv-mono mb-1.5 border-b border-white/10 pb-1 text-[11px] font-medium text-slate-300"
    header.textContent = formatTooltipTimestamp(
      this.hoverT,
      this.payload.bucket_seconds,
      this.payload.timezone
    )
    this.tooltipEl.appendChild(header)

    for (const row of rows) {
      const line = document.createElement("div")
      line.className = "flex items-center justify-between gap-3 py-0.5 text-[11px]"

      const left = document.createElement("span")
      left.className = "flex min-w-0 items-center gap-1.5"

      const dot = document.createElement("span")
      dot.className = "inline-block h-2 w-2 shrink-0 rounded-full"
      dot.style.backgroundColor = row.color

      const label = document.createElement("span")
      label.className = "truncate text-slate-200"
      label.textContent = row.name

      left.appendChild(dot)
      left.appendChild(label)

      const right = document.createElement("span")
      right.className = "tv-mono shrink-0 font-semibold text-white"
      if (typeof row.val === "number") {
        right.textContent = row.dirTag
          ? `${formatPowerReading(row.val)} · ${row.dirTag}`
          : formatPowerReading(row.val)
      } else {
        right.className = "tv-mono shrink-0 text-slate-400"
        right.textContent = "—"
      }

      line.appendChild(left)
      line.appendChild(right)
      this.tooltipEl.appendChild(line)
    }

    this.tooltipEl.classList.remove("hidden")
    const tipWidth = this.tooltipEl.offsetWidth || 220
    const placeLeft = hx + 14 + tipWidth > width - 8
    const leftPos = placeLeft ? Math.max(8, hx - tipWidth - 14) : Math.min(width - tipWidth - 8, hx + 14)
    this.tooltipEl.style.left = `${Math.round(leftPos)}px`
  },
}
