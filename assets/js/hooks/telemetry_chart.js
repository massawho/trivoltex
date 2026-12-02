// Pure zero-dependency Canvas telemetry chart hook for DashboardLive.
// Supports:
// - Incremental real-time appends (`telemetry:append`) when live (unpinned)
// - Full range/device swaps (`telemetry:series`) with adaptive SQL bucketing
// - Dynamic metric switching (`telemetry:metric`: voltage | current | pf)
// - Live settings updates (`telemetry:settings`: nominal voltage band, PF threshold, inactive cutoff)
// - Datadog-style click-and-drag horizontal brush-to-zoom (`select_range`),
//   micro-click guard (< 10px / < 30s), Escape cancel, and dblclick reset (`reset_range`)
// - Smart solo-first legend tag selection with `All` reset pill and Y-axis auto-scaling
// - Consistent inactive-phase suppression (< inactive_phase_voltage_v), dropout gap breaking,
//   nominal voltage compliance bounds / PF threshold reference line, and synchronized hover tooltips.

import {
  LegendSelection,
  createBrushController,
  pad2,
  readCssVar,
} from "./chart_interactions"

const DEFAULT_INACTIVE_VOLTAGE_V = 5.0
const DEFAULT_PF_THRESHOLD = 0.92
const DEFAULT_VOLTAGE_BAND = { nominal: 127, low: 116, high: 133 }
const MAX_BUFFER_POINTS = 3600
const HOVER_SYNC_EVENT = "trivoltex:chart-hover"

const SERIES_CONFIG = {
  power: [
    { key: "pt", label: "Net Pt", cssVar: "--tv-chart-total", width: 2.25, primary: true },
    {
      key: "pa",
      voltageKey: "uarms",
      label: "Phase A",
      cssVar: "--tv-phase-a",
      width: 1.5,
      primary: false,
    },
    {
      key: "pb",
      voltageKey: "ubrms",
      label: "Phase B",
      cssVar: "--tv-phase-b",
      width: 1.5,
      primary: false,
    },
    {
      key: "pc",
      voltageKey: "ucrms",
      label: "Phase C",
      cssVar: "--tv-phase-c",
      width: 1.5,
      primary: false,
    },
  ],
  voltage: [
    { key: "uarms", label: "Ua (L1)", cssVar: "--tv-phase-a", width: 1.9, primary: true },
    { key: "ubrms", label: "Ub (L2)", cssVar: "--tv-phase-b", width: 1.9, primary: true },
    { key: "ucrms", label: "Uc (L3)", cssVar: "--tv-phase-c", width: 1.9, primary: true },
  ],
  current: [
    { key: "itrms", label: "Total It", cssVar: "--tv-chart-total", width: 2.15, primary: true },
    {
      key: "iarms",
      voltageKey: "uarms",
      label: "Ia (L1)",
      cssVar: "--tv-phase-a",
      width: 1.75,
      primary: false,
    },
    {
      key: "ibrms",
      voltageKey: "ubrms",
      label: "Ib (L2)",
      cssVar: "--tv-phase-b",
      width: 1.75,
      primary: false,
    },
    {
      key: "icrms",
      voltageKey: "ucrms",
      label: "Ic (L3)",
      cssVar: "--tv-phase-c",
      width: 1.75,
      primary: false,
    },
  ],
  pf: [
    { key: "pft", label: "System PF", cssVar: "--tv-chart-total", width: 2.15, primary: true },
    {
      key: "pfa",
      voltageKey: "uarms",
      label: "PFa (L1)",
      cssVar: "--tv-phase-a",
      width: 1.65,
      primary: false,
    },
    {
      key: "pfb",
      voltageKey: "ubrms",
      label: "PFb (L2)",
      cssVar: "--tv-phase-b",
      width: 1.65,
      primary: false,
    },
    {
      key: "pfc",
      voltageKey: "ucrms",
      label: "PFc (L3)",
      cssVar: "--tv-phase-c",
      width: 1.65,
      primary: false,
    },
  ],
}

function formatAxisTick(ms, spanMs, timezone) {
  const d = new Date(ms)
  const opts = { hourCycle: "h23" }
  if (timezone) opts.timeZone = timezone

  if (spanMs > 72 * 3600 * 1000) {
    opts.month = "2-digit"
    opts.day = "2-digit"
  } else if (spanMs > 18 * 3600 * 1000) {
    opts.month = "2-digit"
    opts.day = "2-digit"
    opts.hour = "2-digit"
    opts.minute = "2-digit"
  } else if (spanMs > 3 * 3600 * 1000) {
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
    if (spanMs > 72 * 3600 * 1000) {
      return `${get("day")}/${get("month")}`
    }
    if (spanMs > 18 * 3600 * 1000) {
      return `${get("day")}/${get("month")} ${hh}:${get("minute")}`
    }
    if (spanMs > 3 * 3600 * 1000) {
      return `${hh}:${get("minute")}`
    }
    return `${hh}:${get("minute")}:${get("second")}`
  } catch (_err) {
    const hh = pad2(d.getHours())
    const mm = pad2(d.getMinutes())
    const ss = pad2(d.getSeconds())
    if (spanMs > 72 * 3600 * 1000) {
      return `${pad2(d.getDate())}/${pad2(d.getMonth() + 1)}`
    }
    if (spanMs > 18 * 3600 * 1000) {
      return `${pad2(d.getDate())}/${pad2(d.getMonth() + 1)} ${hh}:${mm}`
    }
    if (spanMs > 3 * 3600 * 1000) {
      return `${hh}:${mm}`
    }
    return `${hh}:${mm}:${ss}`
  }
}

function formatLocalTooltipTime(ms, timezone) {
  const d = new Date(ms)
  const locale = document.documentElement.lang || undefined
  const opts = {
    month: "short",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hour12: false,
    timeZoneName: "short",
  }
  if (timezone) opts.timeZone = timezone

  try {
    return new Intl.DateTimeFormat(locale, opts).format(d)
  } catch (_err) {
    return `${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`
  }
}

function formatAxisValue(val, kind, useKw) {
  if (kind === "power") {
    if (useKw) {
      return `${(val / 1000).toFixed(1)} kW`
    }
    return `${Math.round(val)} W`
  }
  if (kind === "current") {
    return `${val.toFixed(1)} A`
  }
  if (kind === "pf") {
    return val.toFixed(2)
  }
  return `${val.toFixed(1)} V`
}

function formatMetricValue(val, kind) {
  if (val === null || val === undefined || Number.isNaN(val)) return "—"
  if (kind === "power") {
    if (Math.abs(val) >= 1000) {
      return `${(val / 1000).toFixed(2)} kW`
    }
    return `${val.toFixed(1)} W`
  }
  if (kind === "current") {
    return `${val.toFixed(2)} A`
  }
  if (kind === "pf") {
    return Math.abs(val).toFixed(3)
  }
  return `${val.toFixed(1)} V`
}

function plotValue(val, kind) {
  if (kind === "pf") {
    return Math.min(1.0, Math.abs(val))
  }
  return val
}

function hasAnyVoltageTelemetry(points) {
  return points.some(
    (p) =>
      typeof p.uarms === "number" ||
      typeof p.ubrms === "number" ||
      typeof p.ucrms === "number"
  )
}

function isPhaseVoltageActive(points, voltageKey, inactiveVoltageV) {
  return points.some(
    (p) =>
      typeof p[voltageKey] === "number" &&
      !Number.isNaN(p[voltageKey]) &&
      p[voltageKey] >= inactiveVoltageV
  )
}

function isPointValidForSeries(p, s, kind, anyVoltage, inactiveVoltageV) {
  const v = p[s.key]
  if (typeof v !== "number" || Number.isNaN(v)) return false
  if (kind === "voltage") {
    return v >= inactiveVoltageV
  }
  if (s.voltageKey && anyVoltage) {
    const uv = p[s.voltageKey]
    return typeof uv === "number" && !Number.isNaN(uv) && uv >= inactiveVoltageV
  }
  return true
}

function computeGapThreshold(points, bucketSeconds, spanMs) {
  if (bucketSeconds > 0) {
    return Math.max(bucketSeconds * 1000 * 1.6, 60_000)
  }
  const deltas = []
  for (let i = 1; i < points.length; i++) {
    const dt = points[i].t - points[i - 1].t
    if (dt > 0) deltas.push(dt)
  }
  if (deltas.length >= 2) {
    deltas.sort((a, b) => a - b)
    const median = deltas[Math.floor(deltas.length / 2)]
    return Math.max(median * 4, 30_000)
  }
  return Math.max(spanMs * 0.15, 30_000)
}

export const TelemetryChart = {
  mounted() {
    this.kind = this.el.dataset.chartKind || "power"
    this.deviceId = this.el.dataset.deviceId || null
    this.fromMs = Number(this.el.dataset.fromMs || 0) || null
    this.toMs = Number(this.el.dataset.toMs || 0) || null
    this.pinned = this.el.dataset.pinned === "true"
    this.preset = this.el.dataset.preset || "1h"
    this.bucketSeconds = Number(this.el.dataset.bucketSeconds || 0)
    this.timezone = this.el.dataset.timezone || undefined
    this.windowSeconds = Number(this.el.dataset.windowSeconds || 3600)

    this.inactiveVoltageV = DEFAULT_INACTIVE_VOLTAGE_V
    this.pfThreshold = DEFAULT_PF_THRESHOLD
    this.voltageBand = { ...DEFAULT_VOLTAGE_BAND }

    try {
      const parsedSettings = JSON.parse(this.el.dataset.settings || "{}")
      this.applySettings(parsedSettings)
    } catch (_err) {
      // Keep defaults
    }

    this.legendSelection = new LegendSelection()
    this.hoverIndex = null
    this.points = []
    this.i18n = {}

    try {
      const parsedI18n = JSON.parse(this.el.dataset.i18n || "{}")
      if (parsedI18n && typeof parsedI18n === "object") {
        this.i18n = parsedI18n
      }
    } catch (_err) {
      this.i18n = {}
    }

    try {
      const parsed = JSON.parse(this.el.dataset.initialPoints || "[]")
      if (Array.isArray(parsed)) {
        this.points = parsed
      }
    } catch (_err) {
      this.points = []
    }

    this.buildDom()
    this.syncLegend()
    this.draw()

    this.handleEvent("telemetry:series", (payload) => {
      if (!payload) return
      const nextDeviceId = payload.device_id || null
      if (payload.reset_legend || nextDeviceId !== this.deviceId) {
        this.legendSelection.reset()
      }
      const prevHoverT =
        payload.live_refresh && this.hoverIndex !== null && this.points[this.hoverIndex]
          ? this.points[this.hoverIndex].t
          : null

      this.deviceId = nextDeviceId
      if (typeof payload.from_ms === "number") this.fromMs = payload.from_ms
      if (typeof payload.to_ms === "number") this.toMs = payload.to_ms
      this.pinned = Boolean(payload.pinned)
      this.preset = payload.preset || null
      this.bucketSeconds = Number(payload.bucket_seconds || 0)
      if (payload.timezone) this.timezone = payload.timezone
      this.windowSeconds = Number(payload.window_seconds || this.windowSeconds)
      this.points = Array.isArray(payload.points) ? payload.points.slice(-MAX_BUFFER_POINTS) : []

      if (prevHoverT !== null && this.points.length > 0) {
        this.hoverIndex = this.findNearestPointIndex(prevHoverT)
      } else {
        this.hoverIndex = null
      }

      if (!payload.live_refresh && this.brush) this.brush.cancel()
      this.syncLegend()
      this.draw()
    })

    this.handleEvent("telemetry:append", (payload) => {
      if (!payload || !payload.point || this.pinned) return
      if (this.deviceId && payload.device_id && payload.device_id !== this.deviceId) {
        return
      }
      this.appendPoint(payload.point)
    })

    this.handleEvent("telemetry:metric", (payload) => {
      if (!payload || payload.target_id !== this.el.id) return
      const nextMetric = payload.metric
      if (!SERIES_CONFIG[nextMetric] || nextMetric === this.kind) return
      this.kind = nextMetric
      this.el.dataset.chartKind = nextMetric
      this.legendSelection.reset()
      this.hoverIndex = null
      this.tooltipEl.classList.add("hidden")
      this.updateCanvasAriaLabel()
      this.syncLegend()
      this.draw()
    })

    this.handleEvent("telemetry:settings", (payload) => {
      if (!payload || typeof payload !== "object") return
      this.applySettings(payload)
      this.syncLegend()
      this.draw()
    })

    this.onExternalHover = (e) => {
      const detail = e.detail
      if (!detail || detail.sourceId === this.el.id) return
      if (this.deviceId && detail.deviceId && detail.deviceId !== this.deviceId) return
      if (this.brush && this.brush.isDragging()) return

      const syncedT = detail.t ?? detail.ms
      if (syncedT === null || syncedT === undefined || this.points.length === 0) {
        if (this.hoverIndex !== null) {
          this.hoverIndex = null
          this.tooltipEl.classList.add("hidden")
          this.draw()
        }
        return
      }

      const bestIdx = this.findNearestPointIndex(syncedT)
      if (this.hoverIndex !== bestIdx) {
        this.hoverIndex = bestIdx
        this.draw()
      }
    }
    window.addEventListener(HOVER_SYNC_EVENT, this.onExternalHover)

    this.resizeObserver = new ResizeObserver(() => {
      this.draw()
    })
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

  applySettings(settings) {
    if (!settings || typeof settings !== "object") return
    if (typeof settings.inactive_phase_voltage_v === "number") {
      this.inactiveVoltageV = settings.inactive_phase_voltage_v
    }
    if (typeof settings.pf_threshold === "number") {
      this.pfThreshold = settings.pf_threshold
    }
    if (
      typeof settings.nominal_voltage_v === "number" &&
      typeof settings.voltage_low === "number" &&
      typeof settings.voltage_high === "number"
    ) {
      this.voltageBand = {
        nominal: settings.nominal_voltage_v,
        low: settings.voltage_low,
        high: settings.voltage_high,
      }
    }
  },

  updateCanvasAriaLabel() {
    if (!this.canvas) return
    const labels = {
      power: this.i18n.ariaPower || "Active power time series chart",
      voltage: this.i18n.ariaVoltage || "RMS voltage time series chart",
      current: this.i18n.ariaCurrent || "RMS current time series chart",
      pf: this.i18n.ariaPf || "Power factor time series chart",
    }
    this.canvas.setAttribute("aria-label", labels[this.kind] || labels.voltage)
  },

  destroyed() {
    if (this.brush) this.brush.destroy()
    if (this.onExternalHover) {
      window.removeEventListener(HOVER_SYNC_EVENT, this.onExternalHover)
    }
    if (this.resizeObserver) this.resizeObserver.disconnect()
    if (this.themeObserver) this.themeObserver.disconnect()
  },

  buildDom() {
    this.el.innerHTML = ""

    this.legendEl = document.createElement("div")
    this.legendEl.className = "mb-2.5 flex flex-wrap items-center justify-between gap-2"
    this.legendLeft = document.createElement("div")
    this.legendLeft.className = "flex flex-wrap items-center gap-1.5"
    this.legendRight = document.createElement("div")
    this.legendRight.className = "tv-mono text-[11px] text-[var(--tv-ink-muted)]"
    this.legendEl.appendChild(this.legendLeft)
    this.legendEl.appendChild(this.legendRight)

    this.canvasWrap = document.createElement("div")
    this.canvasWrap.className = "relative h-[228px] w-full select-none"

    this.canvas = document.createElement("canvas")
    this.canvas.className = "block h-full w-full cursor-crosshair"
    this.canvas.setAttribute("role", "img")
    this.updateCanvasAriaLabel()

    this.tooltipEl = document.createElement("div")
    this.tooltipEl.className =
      "pointer-events-none absolute top-2 z-10 hidden min-w-[184px] rounded-md border px-2.5 py-2 text-xs shadow-lg"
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
      getTimezone: () => this.timezone,
      onStateChange: () => {
        if (this.brush && this.brush.isDragging()) {
          this.hoverIndex = null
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

  appendPoint(point) {
    if (this.bucketSeconds > 0) {
      const bucketMs = this.bucketSeconds * 1000
      const bucketT = Math.floor(point.t / bucketMs) * bucketMs
      const bucketPoint = { ...point, t: bucketT }
      const last = this.points[this.points.length - 1]
      if (last && last.t === bucketT) {
        this.points[this.points.length - 1] = bucketPoint
      } else {
        this.points.push(bucketPoint)
      }
    } else {
      const last = this.points[this.points.length - 1]
      if (last && last.t === point.t) {
        this.points[this.points.length - 1] = point
      } else {
        this.points.push(point)
      }
    }

    if (typeof this.toMs === "number") {
      this.toMs = Math.max(this.toMs, point.t)
    }
    if (this.preset && this.preset !== "today" && typeof this.toMs === "number") {
      this.fromMs = this.toMs - this.windowSeconds * 1000
    }

    const cutoff =
      typeof this.fromMs === "number" ? this.fromMs : point.t - this.windowSeconds * 1000
    while (this.points.length > 1 && this.points[0].t < cutoff) {
      this.points.shift()
    }
    if (this.points.length > MAX_BUFFER_POINTS) {
      this.points = this.points.slice(-MAX_BUFFER_POINTS)
    }

    this.syncLegend()
    this.draw()
  },

  activeSeries() {
    const config = SERIES_CONFIG[this.kind] || []
    const anyVoltage = hasAnyVoltageTelemetry(this.points)

    return config.filter((s) => {
      if (this.kind === "voltage") {
        return isPhaseVoltageActive(this.points, s.key, this.inactiveVoltageV)
      }

      const hasNumeric = this.points.some(
        (p) => typeof p[s.key] === "number" && !Number.isNaN(p[s.key])
      )
      if (!hasNumeric) return false

      if (s.voltageKey && anyVoltage) {
        return isPhaseVoltageActive(this.points, s.voltageKey, this.inactiveVoltageV)
      }
      return true
    })
  },

  latestSeriesValue(s, anyVoltage) {
    for (let i = this.points.length - 1; i >= 0; i--) {
      const p = this.points[i]
      if (isPointValidForSeries(p, s, this.kind, anyVoltage, this.inactiveVoltageV)) {
        return p[s.key]
      }
    }
    return null
  },

  seriesLabel(s) {
    return (this.i18n.series && this.i18n.series[s.key]) || s.label
  },

  syncLegend() {
    const series = this.activeSeries()
    const allTags = series.map((s) => s.key)
    const anyVoltage = hasAnyVoltageTelemetry(this.points)
    const tooltipHint = this.legendSelection.tooltipHint(allTags, this.i18n)

    this.legendLeft.innerHTML = ""

    for (const s of series) {
      const selected = this.legendSelection.isSelected(s.key, allTags)
      const latestVal = this.latestSeriesValue(s, anyVoltage)

      let color = readCssVar(s.cssVar, "#1d4ed8")
      if (s.key === "pt" && typeof latestVal === "number") {
        color =
          latestVal < 0
            ? readCssVar("--tv-export", "#047857")
            : readCssVar("--tv-import", "#1d4ed8")
      }

      const btn = document.createElement("button")
      btn.type = "button"
      btn.dataset.seriesKey = s.key
      btn.title = tooltipHint
      btn.className = selected
        ? "inline-flex cursor-pointer items-center gap-1.5 rounded border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] px-2 py-0.5 text-[11px] font-medium text-[var(--tv-ink)] transition-all duration-150 hover:border-[var(--tv-border-strong)]"
        : "inline-flex cursor-pointer items-center gap-1.5 rounded border border-[var(--tv-border)] bg-transparent px-2 py-0.5 text-[11px] font-medium text-[var(--tv-ink-muted)] opacity-40 transition-all duration-150 hover:opacity-70"
      btn.setAttribute("aria-pressed", String(selected))

      const swatch = document.createElement("span")
      swatch.className = "inline-block h-2 w-2 shrink-0 rounded-full"
      swatch.style.backgroundColor = color

      const label = document.createElement("span")
      label.textContent = this.seriesLabel(s)

      btn.appendChild(swatch)
      btn.appendChild(label)

      if (latestVal !== null) {
        const valueSpan = document.createElement("span")
        valueSpan.className = "tv-mono font-semibold"
        valueSpan.style.color = selected ? "var(--tv-ink-secondary)" : "var(--tv-ink-muted)"
        valueSpan.textContent = formatMetricValue(latestVal, this.kind)
        btn.appendChild(valueSpan)
      }

      btn.addEventListener("click", () => {
        this.legendSelection.clickTag(s.key, allTags)
        this.syncLegend()
        this.draw()
      })

      this.legendLeft.appendChild(btn)
    }

    this.legendSelection.appendResetPillIfNeeded(this.legendLeft, allTags, this.i18n, () => {
      this.syncLegend()
      this.draw()
    })

    const sampleCount = this.points.length
    if (sampleCount === 1) {
      this.legendRight.textContent = this.i18n.sampleOne || "1 sample"
    } else {
      const template = this.i18n.sampleOther || "__COUNT__ samples"
      this.legendRight.textContent = template.replace("__COUNT__", String(sampleCount))
    }
  },

  findNearestPointIndex(targetT) {
    let bestIdx = 0
    let bestDist = Infinity
    for (let i = 0; i < this.points.length; i++) {
      const dist = Math.abs(this.points[i].t - targetT)
      if (dist < bestDist) {
        bestDist = dist
        bestIdx = i
      }
    }
    return bestIdx
  },

  broadcastHover(t) {
    window.dispatchEvent(
      new CustomEvent(HOVER_SYNC_EVENT, {
        detail: { sourceId: this.el.id, deviceId: this.deviceId, t },
      })
    )
  },

  onPointerMove(clientX) {
    if (!this.plotGeom || this.points.length === 0) return
    const rect = this.canvas.getBoundingClientRect()
    const x = clientX - rect.left
    const { padLeft, plotW, domainStartMs, spanT } = this.plotGeom

    const clamped = Math.max(padLeft, Math.min(padLeft + plotW, x))
    const targetT = domainStartMs + ((clamped - padLeft) / Math.max(plotW, 1)) * spanT
    const bestIdx = this.findNearestPointIndex(targetT)

    if (this.hoverIndex !== bestIdx) {
      this.hoverIndex = bestIdx
      this.draw()
    }
    this.broadcastHover(this.points[bestIdx].t)
  },

  clearHover(broadcast = false) {
    if (this.hoverIndex !== null) {
      this.hoverIndex = null
      this.tooltipEl.classList.add("hidden")
      this.draw()
    }
    if (broadcast) {
      this.broadcastHover(null)
    }
  },

  draw() {
    const rect = this.canvasWrap.getBoundingClientRect()
    const width = Math.max(Math.floor(rect.width), 240)
    const height = Math.max(Math.floor(rect.height), 180)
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
    const zeroColor = readCssVar("--tv-chart-zero", "rgba(15,23,34,0.28)")
    const boundColor = readCssVar("--tv-chart-bound", "rgba(180,83,9,0.34)")
    const boundInk = readCssVar("--tv-chart-bound-ink", "rgba(180,83,9,0.78)")
    const axisColor = readCssVar("--tv-chart-axis", "#5c6d82")
    const importColor = readCssVar("--tv-import", "#1d4ed8")
    const exportColor = readCssVar("--tv-export", "#047857")
    const totalFill = readCssVar("--tv-chart-total-fill", "rgba(29,78,216,0.10)")
    const exportFill = readCssVar("--tv-chart-export-fill", "rgba(4,120,87,0.12)")
    const monoFont = readCssVar("--tv-font-mono", "ui-monospace, monospace")

    const anyVoltage = hasAnyVoltageTelemetry(this.points)
    const active = this.activeSeries()
    const allTags = active.map((s) => s.key)
    const visible = active.filter((s) => this.legendSelection.isSelected(s.key, allTags))

    if (this.points.length === 0 || visible.length === 0) {
      ctx.fillStyle = axisColor
      ctx.font = `12px ${readCssVar("--tv-font-sans", "sans-serif")}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      const message =
        this.points.length === 0
          ? this.i18n.emptyNoSamples ||
            "No samples in this time window — waiting for live telemetry"
          : active.length > 0
            ? this.i18n.allHidden || "All series hidden — click a legend item or All to display"
            : this.i18n.emptyNoChannels || "No active channels reported in this time window"
      ctx.fillText(message, width / 2, height / 2)
      this.tooltipEl.classList.add("hidden")
      this.plotGeom = null
      return
    }

    // Collect numeric domain strictly across visible series
    let minVal = Infinity
    let maxVal = -Infinity

    for (const p of this.points) {
      for (const s of visible) {
        if (!isPointValidForSeries(p, s, this.kind, anyVoltage, this.inactiveVoltageV)) continue
        const v = plotValue(p[s.key], this.kind)
        if (v < minVal) minVal = v
        if (v > maxVal) maxVal = v
      }
    }

    if (!Number.isFinite(minVal) || !Number.isFinite(maxVal)) {
      this.tooltipEl.classList.add("hidden")
      return
    }

    let voltageBand = null

    if (this.kind === "power") {
      const allNonNegative = minVal >= 0
      const allNonPositive = maxVal <= 0
      if (minVal > 0 && minVal < maxVal * 0.35) minVal = 0
      if (maxVal < 0 && Math.abs(maxVal) < Math.abs(minVal) * 0.35) maxVal = 0
      const range = maxVal - minVal
      const pad = range === 0 ? Math.max(Math.abs(maxVal) * 0.15, 25) : range * 0.12
      minVal = allNonNegative ? Math.max(0, minVal - pad) : minVal - pad
      maxVal = allNonPositive ? Math.min(0, maxVal + pad) : maxVal + pad
    } else if (this.kind === "current") {
      const range = maxVal - minVal
      const pad = range === 0 ? Math.max(Math.abs(maxVal) * 0.15, 1.0) : range * 0.14
      minVal = Math.max(0, minVal > 0 && minVal < maxVal * 0.35 ? 0 : minVal - pad)
      maxVal = maxVal + pad
    } else if (this.kind === "pf") {
      minVal = 0.0
      maxVal = 1.0
    } else {
      voltageBand = this.voltageBand
      const range = maxVal - minVal
      const pad = Math.max(range * 0.18, 2.5)
      minVal = Math.max(0, minVal - pad)
      maxVal += pad

      if (voltageBand) {
        minVal = Math.max(0, Math.min(minVal, voltageBand.low - 2.0))
        maxVal = Math.max(maxVal, voltageBand.high + 2.0)
      }
    }

    const useKw = this.kind === "power" && Math.max(Math.abs(minVal), Math.abs(maxVal)) >= 1000

    const padLeft = 58
    const padRight = 14
    const padTop = 12
    const padBottom = 26
    const plotW = Math.max(width - padLeft - padRight, 40)
    const plotH = Math.max(height - padTop - padBottom, 40)

    const ptMinT = this.points[0].t
    const ptMaxT = this.points[this.points.length - 1].t
    const domainStartMs =
      typeof this.fromMs === "number" && typeof this.toMs === "number" && this.toMs > this.fromMs
        ? this.fromMs
        : ptMinT
    const domainEndMs =
      typeof this.fromMs === "number" && typeof this.toMs === "number" && this.toMs > this.fromMs
        ? this.toMs
        : Math.max(ptMaxT, ptMinT + 1000)

    const spanT = Math.max(domainEndMs - domainStartMs, 1000)
    const gapThreshold = computeGapThreshold(this.points, this.bucketSeconds, spanT)

    const xOf = (t) => padLeft + ((t - domainStartMs) / spanT) * plotW
    const yOf = (v) =>
      padTop + plotH - ((v - minVal) / Math.max(maxVal - minVal, 1e-6)) * plotH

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
      xOf,
      yOf,
    }

    // Horizontal gridlines & Y ticks
    const yTicks = 4
    ctx.font = `11px ${monoFont}`
    ctx.textAlign = "right"
    ctx.textBaseline = "middle"

    for (let i = 0; i <= yTicks; i++) {
      const frac = i / yTicks
      const val = maxVal - frac * (maxVal - minVal)
      const y = padTop + frac * plotH

      ctx.strokeStyle = gridColor
      ctx.lineWidth = 1
      ctx.beginPath()
      ctx.moveTo(padLeft, Math.round(y) + 0.5)
      ctx.lineTo(padLeft + plotW, Math.round(y) + 0.5)
      ctx.stroke()

      ctx.fillStyle = axisColor
      ctx.fillText(formatAxisValue(val, this.kind, useKw), padLeft - 8, y)
    }

    // Zero baseline for bidirectional power
    if (this.kind === "power" && minVal < 0 && maxVal > 0) {
      const zeroY = Math.round(yOf(0)) + 0.5
      ctx.save()
      ctx.strokeStyle = zeroColor
      ctx.lineWidth = 1.25
      ctx.setLineDash([4, 4])
      ctx.beginPath()
      ctx.moveTo(padLeft, zeroY)
      ctx.lineTo(padLeft + plotW, zeroY)
      ctx.stroke()
      ctx.restore()
    }

    // Nominal voltage compliance reference lines (RMS Voltage Trend)
    if (this.kind === "voltage" && voltageBand) {
      const bounds = [
        { val: voltageBand.high, label: `${voltageBand.high} V`, offsetY: -5, baseline: "bottom" },
        { val: voltageBand.low, label: `${voltageBand.low} V`, offsetY: 5, baseline: "top" },
      ]

      ctx.save()
      ctx.font = `10px ${monoFont}`
      ctx.textAlign = "right"

      for (const b of bounds) {
        if (b.val < minVal || b.val > maxVal) continue
        const by = Math.round(yOf(b.val)) + 0.5

        ctx.strokeStyle = boundColor
        ctx.lineWidth = 1
        ctx.setLineDash([5, 4])
        ctx.beginPath()
        ctx.moveTo(padLeft, by)
        ctx.lineTo(padLeft + plotW, by)
        ctx.stroke()

        ctx.fillStyle = boundInk
        ctx.textBaseline = b.baseline
        const labelY = Math.max(padTop + 10, Math.min(padTop + plotH - 10, by + b.offsetY))
        ctx.fillText(b.label, padLeft + plotW - 4, labelY)
      }
      ctx.restore()
    }

    // Power Factor threshold reference line (Power Factor Trend)
    if (this.kind === "pf" && typeof this.pfThreshold === "number") {
      const ty = Math.round(yOf(this.pfThreshold)) + 0.5
      ctx.save()
      ctx.strokeStyle = boundColor
      ctx.lineWidth = 1.15
      ctx.setLineDash([5, 4])
      ctx.beginPath()
      ctx.moveTo(padLeft, ty)
      ctx.lineTo(padLeft + plotW, ty)
      ctx.stroke()

      ctx.font = `10px ${monoFont}`
      ctx.textAlign = "right"
      ctx.textBaseline = "top"
      ctx.fillStyle = boundInk
      const labelY = Math.min(padTop + plotH - 12, ty + 4)
      ctx.fillText(`PF ${this.pfThreshold.toFixed(2)}`, padLeft + plotW - 4, labelY)
      ctx.restore()
    }

    // X axis labels in local timezone
    const xTicks = Math.min(4, Math.max(2, Math.floor(plotW / 120)))
    ctx.font = `11px ${monoFont}`
    ctx.fillStyle = axisColor
    ctx.textBaseline = "top"
    for (let i = 0; i <= xTicks; i++) {
      const frac = i / xTicks
      const t = domainStartMs + frac * spanT
      const x = padLeft + frac * plotW
      if (i === 0) ctx.textAlign = "left"
      else if (i === xTicks) ctx.textAlign = "right"
      else ctx.textAlign = "center"
      ctx.fillText(formatAxisTick(t, spanT, this.timezone), x, padTop + plotH + 8)
    }

    // Subtle segmented area fill under primary Net Pt line (respecting dropout gaps)
    if (this.kind === "power" && visible.some((s) => s.key === "pt") && this.points.length > 1) {
      const baseVal = minVal < 0 && maxVal > 0 ? 0 : minVal
      const baseY = yOf(baseVal)
      const lastPt = [...this.points].reverse().find((p) => typeof p.pt === "number")
      const isExporting = lastPt && lastPt.pt < 0

      ctx.save()
      ctx.fillStyle = isExporting ? exportFill : totalFill

      let segment = []
      const flushSegment = () => {
        if (segment.length < 2) {
          segment = []
          return
        }
        ctx.beginPath()
        ctx.moveTo(segment[0].x, baseY)
        for (const pt of segment) {
          ctx.lineTo(pt.x, pt.y)
        }
        ctx.lineTo(segment[segment.length - 1].x, baseY)
        ctx.closePath()
        ctx.fill()
        segment = []
      }

      let prevT = null
      for (const p of this.points) {
        if (typeof p.pt !== "number" || Number.isNaN(p.pt)) {
          flushSegment()
          prevT = null
          continue
        }
        if (prevT !== null && p.t - prevT > gapThreshold) {
          flushSegment()
        }
        segment.push({ x: xOf(p.t), y: yOf(p.pt) })
        prevT = p.t
      }
      flushSegment()
      ctx.restore()
    }

    // Draw each visible line (secondary first, primary on top), breaking across dropout gaps
    const ordered = [...visible].sort((a, b) => Number(a.primary) - Number(b.primary))
    for (const s of ordered) {
      let strokeColor = readCssVar(s.cssVar, "#1d4ed8")
      if (s.key === "pt") {
        const lastPt = [...this.points].reverse().find((p) => typeof p.pt === "number")
        strokeColor = lastPt && lastPt.pt < 0 ? exportColor : importColor
      }

      ctx.save()
      ctx.strokeStyle = strokeColor
      ctx.lineWidth = s.width
      ctx.lineJoin = "round"
      ctx.lineCap = "round"

      let drawing = false
      let prevT = null
      let segmentLen = 0
      let segmentLast = null
      const isolatedDots = []

      ctx.beginPath()
      for (const p of this.points) {
        const valid = isPointValidForSeries(p, s, this.kind, anyVoltage, this.inactiveVoltageV)
        const isGap = prevT !== null && p.t - prevT > gapThreshold

        if (!valid || isGap) {
          if (segmentLen === 1 && segmentLast) {
            isolatedDots.push(segmentLast)
          }
          drawing = false
          segmentLen = 0
          segmentLast = null
          if (!valid) {
            prevT = null
            continue
          }
        }

        const x = xOf(p.t)
        const y = yOf(plotValue(p[s.key], this.kind))

        if (!drawing) {
          ctx.moveTo(x, y)
          drawing = true
          segmentLen = 1
        } else {
          ctx.lineTo(x, y)
          segmentLen += 1
        }
        segmentLast = { x, y }
        prevT = p.t
      }

      if (segmentLen === 1 && segmentLast) {
        isolatedDots.push(segmentLast)
      }
      ctx.stroke()

      if (isolatedDots.length > 0) {
        ctx.fillStyle = strokeColor
        const radius = this.points.length === 1 ? 4 : 2.6
        for (const dot of isolatedDots) {
          ctx.beginPath()
          ctx.arc(dot.x, dot.y, radius, 0, Math.PI * 2)
          ctx.fill()
        }
      }

      ctx.restore()
    }

    // Active brush selection band (suppresses hover overlay while dragging)
    if (this.brush && this.brush.isDragging()) {
      this.brush.draw(ctx, this.plotGeom, width)
      this.tooltipEl.classList.add("hidden")
      return
    }

    // Synchronized hover crosshair & tooltip
    if (this.hoverIndex !== null && this.points[this.hoverIndex]) {
      const point = this.points[this.hoverIndex]
      const hx = xOf(point.t)

      ctx.save()
      ctx.strokeStyle = zeroColor
      ctx.lineWidth = 1
      ctx.beginPath()
      ctx.moveTo(Math.round(hx) + 0.5, padTop)
      ctx.lineTo(Math.round(hx) + 0.5, padTop + plotH)
      ctx.stroke()

      for (const s of visible) {
        if (!isPointValidForSeries(point, s, this.kind, anyVoltage, this.inactiveVoltageV)) {
          continue
        }
        const rawV = point[s.key]
        const v = plotValue(rawV, this.kind)

        let dotColor = readCssVar(s.cssVar, "#1d4ed8")
        if (s.key === "pt") {
          dotColor = rawV < 0 ? exportColor : importColor
        }
        const hy = yOf(v)
        ctx.fillStyle = dotColor
        ctx.beginPath()
        ctx.arc(hx, hy, 3.8, 0, Math.PI * 2)
        ctx.fill()
        ctx.strokeStyle = readCssVar("--tv-surface", "#ffffff")
        ctx.lineWidth = 1.5
        ctx.stroke()
      }
      ctx.restore()

      this.renderTooltip(point, visible, anyVoltage, hx, width)
    } else {
      this.tooltipEl.classList.add("hidden")
    }
  },

  renderTooltip(point, visible, anyVoltage, hx, width) {
    const timeStr = formatLocalTooltipTime(point.t, this.timezone)
    const exportLabel = this.i18n.exportTag || "Export"
    const importLabel = this.i18n.importTag || "Import"

    const rowsHtml = visible
      .map((s) => {
        if (!isPointValidForSeries(point, s, this.kind, anyVoltage, this.inactiveVoltageV)) {
          return ""
        }
        const v = point[s.key]
        let color = readCssVar(s.cssVar, "#60a5fa")
        if (s.key === "pt") {
          color =
            v < 0
              ? readCssVar("--tv-export", "#34d399")
              : readCssVar("--tv-import", "#60a5fa")
        }

        let formattedVal = formatMetricValue(v, this.kind)
        if (this.kind === "pf") {
          const quadrantTag =
            v < 0
              ? `<span style="color:${readCssVar("--tv-export", "#34d399")}" class="ml-1 text-[10px] font-medium">${exportLabel}</span>`
              : `<span class="ml-1 text-[10px] opacity-65">${importLabel}</span>`
          formattedVal = `${formattedVal}${quadrantTag}`
        }

        return `<div class="flex items-center justify-between gap-4 py-0.5">
          <span class="inline-flex items-center gap-1.5 opacity-85">
            <span style="background:${color}" class="inline-block h-2 w-2 rounded-full"></span>
            ${this.seriesLabel(s)}
          </span>
          <span class="tv-mono font-semibold">${formattedVal}</span>
        </div>`
      })
      .filter(Boolean)
      .join("")

    if (!rowsHtml) {
      this.tooltipEl.classList.add("hidden")
      return
    }

    this.tooltipEl.innerHTML = `
      <div class="tv-mono mb-1 border-b border-white/10 pb-1 text-[10px] opacity-70">${timeStr}</div>
      ${rowsHtml}
    `
    this.tooltipEl.classList.remove("hidden")

    const tooltipW = this.tooltipEl.offsetWidth || 190
    const placeLeft = hx + 14 + tooltipW > width
    const leftPx = placeLeft
      ? Math.max(8, hx - tooltipW - 14)
      : Math.min(width - tooltipW - 8, hx + 14)
    this.tooltipEl.style.left = `${leftPx}px`
  },
}
