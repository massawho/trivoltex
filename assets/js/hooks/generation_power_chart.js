// Reusable HiDPI Canvas dual-series line chart for Generation / Injection — Active (W/kW) & Reactive (VAr/kVAr) Power.
// Dual Y-axis with shared aligned zero baseline so negative reactive power renders cleanly below 0.
// Responsive mobile padding (< 480px), touch support, standardized hover sync, and raw signed VAr/kVAr formatting.

import {
  LegendSelection,
  createBrushController,
  pad2,
  readCssVar,
} from "./chart_interactions"

function formatActivePower(val) {
  if (val === null || val === undefined || Number.isNaN(val)) return "—"
  const abs = Math.abs(val)
  if (abs >= 1000) return `${(val / 1000).toFixed(2)} kW`
  return `${val.toFixed(1)} W`
}

function formatReactivePower(val) {
  if (val === null || val === undefined || Number.isNaN(val)) return "—"
  const abs = Math.abs(val)
  const sign = val > 0 ? "+" : val < 0 ? "-" : ""
  if (abs >= 1000) return `${sign}${(abs / 1000).toFixed(2)} kVAr`
  return `${sign}${abs.toFixed(1)} VAr`
}

function formatAxisUnit(val, smallUnit, largeUnit, signed = false, compact = false) {
  if (Math.abs(val) < 1e-6) return compact ? "0" : `0 ${smallUnit}`
  const sign = signed && val > 0 ? "+" : val < 0 ? "-" : ""
  const abs = Math.abs(val)
  if (abs >= 1000) {
    const k = abs / 1000
    const txt = Math.abs(k % 1) < 1e-6 ? k.toFixed(0) : k.toFixed(1)
    return compact ? `${sign}${txt}k` : `${sign}${txt} ${largeUnit}`
  }
  return compact ? `${sign}${Math.round(abs)}` : `${sign}${Math.round(abs)} ${smallUnit}`
}

function niceStep(rawStep) {
  const safe = Math.max(rawStep, 1)
  const mag = Math.pow(10, Math.floor(Math.log10(safe)))
  const norm = safe / mag
  let niceNorm = 1
  if (norm <= 1) niceNorm = 1
  else if (norm <= 2) niceNorm = 2
  else if (norm <= 2.5) niceNorm = 2.5
  else if (norm <= 5) niceNorm = 5
  else niceNorm = 10
  return niceNorm * mag
}

function computeAlignedDualAxes(maxActive, minReactive, maxReactive, showActive, showReactive) {
  const safeMaxActive = Math.max(maxActive, 10)
  const safeMinQ = Math.min(minReactive, 0)
  const safeMaxQ = Math.max(maxReactive, 0)
  const qSpan = Math.max(safeMaxQ - safeMinQ, 20)

  if (showReactive && !showActive) {
    const qStep = niceStep(qSpan / 4)
    const kBelow = Math.max(0, Math.ceil((Math.abs(safeMinQ) * 1.1) / qStep))
    const kAbove = Math.max(1, Math.ceil((safeMaxQ * 1.1) / qStep))
    return {
      kBelow,
      kAbove,
      pStep: niceStep(safeMaxActive / kAbove),
      qStep,
    }
  }

  if (showActive && !showReactive) {
    const pStep = niceStep((safeMaxActive * 1.08) / 4)
    const kAbove = Math.max(1, Math.ceil((safeMaxActive * 1.08) / pStep))
    return {
      kBelow: 0,
      kAbove,
      pStep,
      qStep: niceStep(qSpan / kAbove),
    }
  }

  const qStep = niceStep((qSpan * 1.1) / 4)
  const kBelow = safeMinQ < 0 ? Math.max(1, Math.ceil((Math.abs(safeMinQ) * 1.1) / qStep)) : 0
  const kAbove = Math.max(2, Math.ceil((Math.max(safeMaxQ, qStep) * 1.1) / qStep))
  const pStep = niceStep((safeMaxActive * 1.08) / kAbove)

  return { kBelow, kAbove, pStep, qStep }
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

function computeGapThreshold(points, spanMs, bucketSeconds) {
  if (bucketSeconds > 0) {
    return Math.max(bucketSeconds * 2.5 * 1000, 90_000)
  }
  const diffs = []
  for (let i = 1; i < points.length && diffs.length < 200; i++) {
    const dt = points[i][0] - points[i - 1][0]
    if (dt > 0) diffs.push(dt)
  }
  if (diffs.length === 0) return Math.max(spanMs * 0.15, 60_000)
  diffs.sort((a, b) => a - b)
  const median = diffs[Math.floor(diffs.length / 2)]
  return Math.max(median * 6, 45_000)
}

function findNearestTuple(points, targetMs, maxDistMs) {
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

export const GenerationPowerChart = {
  mounted() {
    this.syncGroup = this.el.dataset.syncGroup || "overview"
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
      this.payload = { points: [] }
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

  activeLabel() {
    return this.payload?.source_mode === "gross_generation"
      ? this.i18n.activePower || "Active Power"
      : this.i18n.activeInjection || this.i18n.activePower || "Active Injection"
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
      this.i18n.ariaLabel || "Generation active and reactive power time series chart"
    )

    this.tooltip = document.createElement("div")
    this.tooltip.className =
      "pointer-events-none absolute top-2 z-20 hidden max-w-[calc(100%-16px)] min-w-[185px] rounded-md border px-2.5 py-2 text-xs shadow-lg"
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

    this.handleEvent("generation_power:update", (data) => {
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
      if (this.syncGroup !== "overview" || !data || !data.generation_power_chart) return
      this.payload = data.generation_power_chart
      this.renderLegend()
      this.draw()
    })

    this.handleEvent("generation_power:append", (data) => {
      if (!data || !this.payload || this.payload.pinned) return
      if (this.payload.bucket_mode !== "raw") return
      if (data.target_id && data.target_id !== this.el.id) return
      const pt = data.point
      if (!Array.isArray(pt) || typeof pt[0] !== "number") return
      if (!Array.isArray(this.payload.points)) this.payload.points = []

      const windowMs = (data.window_seconds || this.payload.window_seconds || 3600) * 1000
      this.payload.to_ms = Math.max(this.payload.to_ms || pt[0], pt[0])
      if (this.payload.preset !== "today") {
        this.payload.from_ms = this.payload.to_ms - windowMs
      }
      const cutoff = this.payload.from_ms

      this.payload.points.push(pt)
      while (this.payload.points.length > 0 && this.payload.points[0][0] < cutoff) {
        this.payload.points.shift()
      }

      this.renderLegend()
      this.draw()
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

  renderLegend() {
    const points = this.payload?.points || []
    const hasActive = points.some((p) => typeof p[1] === "number")
    const hasReactive = points.some((p) => typeof p[2] === "number")

    const items = []
    if (hasActive) {
      const last = [...points].reverse().find((p) => typeof p[1] === "number")
      items.push({
        key: "active",
        label: this.activeLabel(),
        color: readCssVar("--tv-export", "#047857"),
        dashed: false,
        latest: last ? formatActivePower(last[1]) : null,
      })
    }
    if (hasReactive) {
      const latestPt = points.length > 0 ? points[points.length - 1] : null
      const lastVal = latestPt && typeof latestPt[2] === "number" ? latestPt[2] : null
      items.push({
        key: "reactive",
        label: this.i18n.reactivePower || "Reactive Power",
        color: readCssVar("--tv-reactive", "#4f46e5"),
        dashed: true,
        latest: lastVal !== null ? formatReactivePower(lastVal) : "—",
      })
    }

    const allTags = items.map((i) => i.key)
    this.legendContainer.innerHTML = ""

    if (points.length === 1) {
      this.metaEl.textContent = this.i18n.sampleOne || "1 sample"
    } else if (points.length > 1) {
      this.metaEl.textContent = (this.i18n.samplesMany || "%{count} samples").replace(
        "%{count}",
        String(points.length)
      )
    } else {
      this.metaEl.textContent = ""
    }

    const hint = this.legendSelection.tooltipHint(allTags, this.i18n)

    for (const item of items) {
      const selected = this.legendSelection.isSelected(item.key, allTags)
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
      swatch.className = "inline-block shrink-0"
      swatch.style.width = "14px"
      swatch.style.height = "0px"
      swatch.style.borderTop = item.dashed
        ? `2px dashed ${item.color}`
        : `2.5px solid ${item.color}`

      const name = document.createElement("span")
      name.textContent = item.label

      btn.appendChild(swatch)
      btn.appendChild(name)

      if (item.latest) {
        const val = document.createElement("span")
        val.className = "tv-mono text-[10px] text-[var(--tv-ink-secondary)]"
        val.textContent = item.latest
        btn.appendChild(val)
      }

      btn.addEventListener("click", () => {
        this.legendSelection.clickTag(item.key, allTags)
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
    const activeColor = readCssVar("--tv-export", "#047857")
    const activeFill = readCssVar("--tv-chart-export-fill", "rgba(4, 120, 87, 0.12)")
    const reactiveColor = readCssVar("--tv-reactive", "#4f46e5")
    const monoFont = readCssVar("--tv-font-mono", "ui-monospace, monospace")
    const sansFont = readCssVar("--tv-font-sans", "ui-sans-serif, sans-serif")

    const points = this.payload?.points || []
    const hasActive = points.some((p) => typeof p[1] === "number")
    const hasReactive = points.some((p) => typeof p[2] === "number")

    if (points.length === 0 || (!hasActive && !hasReactive)) {
      this.lastGeom = null
      this.tooltip.classList.add("hidden")
      ctx.fillStyle = axisColor
      ctx.font = `500 12px ${sansFont}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      ctx.fillText(
        this.i18n.emptyState || "No generation power samples recorded in this range",
        width / 2,
        height / 2
      )
      return
    }

    const allTags = []
    if (hasActive) allTags.push("active")
    if (hasReactive) allTags.push("reactive")

    const showActive = hasActive && this.legendSelection.isSelected("active", allTags)
    const showReactive = hasReactive && this.legendSelection.isSelected("reactive", allTags)

    if (!showActive && !showReactive) {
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

    let maxActive = 0
    let minReactive = 0
    let maxReactive = 0
    for (const [, pVal, qVal] of points) {
      if (typeof pVal === "number" && pVal > maxActive) maxActive = pVal
      if (typeof qVal === "number") {
        if (qVal < minReactive) minReactive = qVal
        if (qVal > maxReactive) maxReactive = qVal
      }
    }

    const { kBelow, kAbove, pStep, qStep } = computeAlignedDualAxes(
      maxActive,
      minReactive,
      maxReactive,
      showActive,
      showReactive
    )

    const totalSteps = kBelow + kAbove
    const pMin = -kBelow * pStep
    const pMax = kAbove * pStep
    const qMin = -kBelow * qStep
    const qMax = kAbove * qStep

    const narrow = width < 480
    const padLeft = showActive ? (narrow ? 44 : 58) : 14
    const padRight = showReactive ? (narrow ? 50 : 68) : 14
    const padTop = 10
    const padBottom = 26
    const plotW = Math.max(width - padLeft - padRight, 40)
    const plotH = Math.max(height - padTop - padBottom, 40)

    const domainStartMs = this.payload.from_ms || points[0][0]
    const domainEndMs = Math.max(
      this.payload.to_ms || points[points.length - 1][0],
      domainStartMs + 1000
    )
    const spanMs = domainEndMs - domainStartMs

    this.lastGeom = { padLeft, padTop, plotW, plotH, domainStartMs, domainEndMs }

    const xOf = (t) => padLeft + ((t - domainStartMs) / spanMs) * plotW
    const yOfP = (v) => padTop + plotH - ((v - pMin) / (pMax - pMin)) * plotH
    const yOfQ = (v) => padTop + plotH - ((v - qMin) / (qMax - qMin)) * plotH
    const zeroY = yOfP(0)

    ctx.font = `500 ${narrow ? 9 : 10}px ${monoFont}`
    ctx.textBaseline = "middle"
    for (let k = -kBelow; k <= kAbove; k++) {
      const y = Math.round(padTop + plotH - ((k + kBelow) / totalSteps) * plotH) + 0.5
      const isZero = k === 0

      ctx.strokeStyle = isZero ? zeroColor : gridColor
      ctx.lineWidth = isZero ? 1.3 : 1
      ctx.beginPath()
      ctx.moveTo(padLeft, y)
      ctx.lineTo(padLeft + plotW, y)
      ctx.stroke()

      if (showActive && k >= 0) {
        ctx.textAlign = "right"
        ctx.fillStyle = isZero ? axisColor : activeColor
        ctx.fillText(formatAxisUnit(k * pStep, "W", "kW", false, narrow), padLeft - 6, y)
      }

      if (showReactive) {
        ctx.textAlign = "left"
        ctx.fillStyle = isZero ? axisColor : reactiveColor
        ctx.fillText(
          formatAxisUnit(k * qStep, "VAr", "kVAr", true, narrow),
          padLeft + plotW + 6,
          y
        )
      }
    }

    const minTicks = plotW < 240 ? 2 : 3
    const tickCount = Math.max(minTicks, Math.min(6, Math.floor(plotW / 135)))
    ctx.textAlign = "center"
    ctx.textBaseline = "top"
    ctx.fillStyle = axisColor
    for (let i = 0; i <= tickCount; i++) {
      const t = domainStartMs + (spanMs * i) / tickCount
      const x = xOf(t)
      ctx.strokeStyle = gridColor
      ctx.lineWidth = 1
      ctx.beginPath()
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

    const gapThreshold = computeGapThreshold(points, spanMs, this.payload.bucket_seconds || 0)

    ctx.save()
    ctx.beginPath()
    ctx.rect(padLeft, padTop, plotW, plotH)
    ctx.clip()

    if (showActive) {
      const runs = []
      let current = []
      let prevT = null
      for (const [t, pVal] of points) {
        if (typeof pVal === "number") {
          if (prevT !== null && t - prevT > gapThreshold && current.length > 0) {
            runs.push(current)
            current = []
          }
          current.push({ x: xOf(t), y: yOfP(pVal) })
          prevT = t
        } else if (current.length > 0) {
          runs.push(current)
          current = []
          prevT = null
        }
      }
      if (current.length > 0) runs.push(current)

      for (const run of runs) {
        if (run.length >= 2) {
          ctx.fillStyle = activeFill
          ctx.beginPath()
          ctx.moveTo(run[0].x, zeroY)
          for (const pt of run) ctx.lineTo(pt.x, pt.y)
          ctx.lineTo(run[run.length - 1].x, zeroY)
          ctx.closePath()
          ctx.fill()
        }

        ctx.strokeStyle = activeColor
        ctx.lineWidth = 2.2
        ctx.lineJoin = "round"
        ctx.lineCap = "round"
        ctx.setLineDash([])
        ctx.beginPath()
        for (let j = 0; j < run.length; j++) {
          if (j === 0) ctx.moveTo(run[j].x, run[j].y)
          else ctx.lineTo(run[j].x, run[j].y)
        }
        ctx.stroke()
      }
    }

    if (showReactive) {
      const qRuns = []
      let current = []
      let prevT = null
      for (const [t, _pVal, qVal] of points) {
        if (typeof qVal === "number") {
          if (prevT !== null && t - prevT > gapThreshold && current.length > 0) {
            qRuns.push(current)
            current = []
          }
          current.push({ x: xOf(t), y: yOfQ(qVal) })
          prevT = t
        } else if (current.length > 0) {
          qRuns.push(current)
          current = []
          prevT = null
        }
      }
      if (current.length > 0) qRuns.push(current)

      ctx.strokeStyle = reactiveColor
      ctx.fillStyle = reactiveColor
      ctx.lineWidth = 1.85
      ctx.lineJoin = "round"
      ctx.lineCap = "round"

      for (const run of qRuns) {
        if (run.length === 1) {
          ctx.setLineDash([])
          ctx.beginPath()
          ctx.arc(run[0].x, run[0].y, 3, 0, Math.PI * 2)
          ctx.fill()
        } else {
          ctx.setLineDash([5, 4])
          ctx.beginPath()
          for (let j = 0; j < run.length; j++) {
            if (j === 0) ctx.moveTo(run[j].x, run[j].y)
            else ctx.lineTo(run[j].x, run[j].y)
          }
          ctx.stroke()
        }
      }
      ctx.setLineDash([])
    }

    ctx.restore()

    if (this.brush) {
      this.brush.draw(ctx, this.lastGeom, width)
    }

    if (this.hoverMs !== null && !this.brush?.isDragging()) {
      const maxDist = Math.max(gapThreshold, spanMs * 0.04)
      const pt = findNearestTuple(points, this.hoverMs, maxDist)
      if (pt) {
        const cx = xOf(pt[0])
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

          if (showActive && typeof pt[1] === "number") {
            ctx.fillStyle = activeColor
            ctx.beginPath()
            ctx.arc(cx, yOfP(pt[1]), 4, 0, Math.PI * 2)
            ctx.fill()
            ctx.strokeStyle = readCssVar("--tv-surface", "#ffffff")
            ctx.lineWidth = 1.5
            ctx.stroke()
          }
          if (showReactive && typeof pt[2] === "number") {
            ctx.fillStyle = reactiveColor
            ctx.beginPath()
            ctx.arc(cx, yOfQ(pt[2]), 3.5, 0, Math.PI * 2)
            ctx.fill()
            ctx.strokeStyle = readCssVar("--tv-surface", "#ffffff")
            ctx.lineWidth = 1.5
            ctx.stroke()
          }
          ctx.restore()

          if (this.isPointerLocal) {
            this.renderTooltip(pt, showActive, showReactive, cx, width)
          } else {
            this.tooltip.classList.add("hidden")
          }
          return
        }
      }
    }

    this.tooltip.classList.add("hidden")
  },

  renderTooltip(pt, showActive, showReactive, cx, canvasWidth) {
    const activeColor = readCssVar("--tv-tooltip-export", "#34d399")
    const reactiveColor = readCssVar("--tv-reactive", "#818cf8")
    const header = formatTooltipTime(
      pt[0],
      this.payload.bucket_mode,
      this.payload.bucket_seconds || 0,
      this.payload.timezone
    )

    const rows = []
    if (showActive && typeof pt[1] === "number") {
      rows.push(`
        <div class="flex items-center justify-between gap-4 py-0.5">
          <span class="flex items-center gap-1.5 truncate">
            <span class="inline-block h-2 w-2 shrink-0 rounded-full" style="background:${activeColor}"></span>
            <span>${this.activeLabel()}</span>
          </span>
          <span class="tv-mono shrink-0 font-semibold">${formatActivePower(pt[1])}</span>
        </div>
      `)
    }
    if (showReactive && typeof pt[2] === "number") {
      rows.push(`
        <div class="flex items-center justify-between gap-4 py-0.5">
          <span class="flex items-center gap-1.5 truncate">
            <span class="inline-block w-3 shrink-0" style="border-top:2px dashed ${reactiveColor}"></span>
            <span>${this.i18n.reactivePower || "Reactive Power"}</span>
          </span>
          <span class="tv-mono shrink-0 font-semibold">${formatReactivePower(pt[2])}</span>
        </div>
      `)
    }

    this.tooltip.innerHTML = `
      <div class="tv-mono mb-1 border-b border-white/10 pb-1 text-[10px] opacity-75">${header}</div>
      ${rows.join("")}
    `
    this.tooltip.classList.remove("hidden")

    const tipW = this.tooltip.offsetWidth || 195
    const rawLeft = cx + 14 + tipW > canvasWidth ? cx - tipW - 14 : cx + 14
    const left = Math.max(8, Math.min(Math.max(8, canvasWidth - tipW - 8), rawLeft))
    this.tooltip.style.left = `${left}px`
  },
}
