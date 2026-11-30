// Pure zero-dependency Canvas telemetry chart hook for LiveView.
// Supports incremental real-time appends (`telemetry:append`) without resetting
// chart interaction or series visibility state, plus full window/device swaps
// (`telemetry:series`), HiDPI scaling, hover crosshair tooltips, and live theme sync.

const INACTIVE_VOLTAGE_V = 5.0
const MAX_BUFFER_POINTS = 600

const SERIES_CONFIG = {
  power: [
    { key: "pt", label: "Net Pt", cssVar: "--tv-chart-total", width: 2.25, primary: true },
    { key: "pa", voltageKey: "uarms", label: "Phase A", cssVar: "--tv-phase-a", width: 1.5, primary: false },
    { key: "pb", voltageKey: "ubrms", label: "Phase B", cssVar: "--tv-phase-b", width: 1.5, primary: false },
    { key: "pc", voltageKey: "ucrms", label: "Phase C", cssVar: "--tv-phase-c", width: 1.5, primary: false },
  ],
  voltage: [
    { key: "uarms", label: "Ua (L1)", cssVar: "--tv-phase-a", width: 1.9, primary: true },
    { key: "ubrms", label: "Ub (L2)", cssVar: "--tv-phase-b", width: 1.9, primary: true },
    { key: "ucrms", label: "Uc (L3)", cssVar: "--tv-phase-c", width: 1.9, primary: true },
  ],
}

function readCssVar(name, fallback) {
  const val = getComputedStyle(document.documentElement).getPropertyValue(name).trim()
  return val || fallback
}

function formatClock(ms, spanMs) {
  const d = new Date(ms)
  const hh = String(d.getUTCHours()).padStart(2, "0")
  const mm = String(d.getUTCMinutes()).padStart(2, "0")
  const ss = String(d.getUTCSeconds()).padStart(2, "0")
  if (spanMs > 6 * 3600 * 1000) {
    return `${hh}:${mm}`
  }
  return `${hh}:${mm}:${ss}`
}

function formatAxisValue(val, kind, useKw) {
  if (kind === "power") {
    if (useKw) {
      return `${(val / 1000).toFixed(1)} kW`
    }
    return `${Math.round(val)} W`
  }
  return `${val.toFixed(1)} V`
}

function formatTooltipValue(val, kind) {
  if (val === null || val === undefined || Number.isNaN(val)) return "—"
  if (kind === "power") {
    if (Math.abs(val) >= 1000) {
      return `${(val / 1000).toFixed(2)} kW`
    }
    return `${val.toFixed(1)} W`
  }
  return `${val.toFixed(1)} V`
}

export const TelemetryChart = {
  mounted() {
    this.kind = this.el.dataset.chartKind || "power"
    this.deviceId = this.el.dataset.deviceId || null
    this.windowSeconds = Number(this.el.dataset.windowSeconds || 3600)
    this.hiddenSeries = new Set()
    this.hoverIndex = null
    this.points = []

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
      if (nextDeviceId !== this.deviceId) {
        this.hiddenSeries.clear()
      }
      this.deviceId = nextDeviceId
      this.windowSeconds = Number(payload.window_seconds || this.windowSeconds)
      this.points = Array.isArray(payload.points) ? payload.points.slice(-MAX_BUFFER_POINTS) : []
      this.hoverIndex = null
      this.syncLegend()
      this.draw()
    })

    this.handleEvent("telemetry:append", (payload) => {
      if (!payload || !payload.point) return
      if (this.deviceId && payload.device_id && payload.device_id !== this.deviceId) {
        return
      }
      this.appendPoint(payload.point)
    })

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

  destroyed() {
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
    this.canvas.setAttribute(
      "aria-label",
      this.kind === "power" ? "Active power time series chart" : "RMS voltage time series chart"
    )

    this.tooltipEl = document.createElement("div")
    this.tooltipEl.className =
      "pointer-events-none absolute top-2 z-10 hidden min-w-[164px] rounded-md border px-2.5 py-2 text-xs shadow-lg"
    this.tooltipEl.style.backgroundColor = "var(--tv-chart-tooltip-bg)"
    this.tooltipEl.style.color = "var(--tv-chart-tooltip-ink)"
    this.tooltipEl.style.borderColor = "var(--tv-chart-tooltip-border)"

    this.canvasWrap.appendChild(this.canvas)
    this.canvasWrap.appendChild(this.tooltipEl)

    this.el.appendChild(this.legendEl)
    this.el.appendChild(this.canvasWrap)

    this.canvas.addEventListener("mousemove", (e) => this.onPointerMove(e.clientX))
    this.canvas.addEventListener("mouseleave", () => this.clearHover())
    this.canvas.addEventListener(
      "touchmove",
      (e) => {
        if (e.touches && e.touches.length > 0) {
          this.onPointerMove(e.touches[0].clientX)
        }
      },
      { passive: true }
    )
    this.canvas.addEventListener("touchend", () => this.clearHover())
  },

  appendPoint(point) {
    const last = this.points[this.points.length - 1]
    if (last && last.t === point.t) {
      this.points[this.points.length - 1] = point
    } else {
      this.points.push(point)
    }

    const cutoff = point.t - this.windowSeconds * 1000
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
    return config.filter((s) => {
      if (this.kind === "voltage") {
        // Hide voltage channels that are entirely null or inactive (< 5V) across the buffer
        return this.points.some((p) => typeof p[s.key] === "number" && p[s.key] >= INACTIVE_VOLTAGE_V)
      }
      const hasNumeric = this.points.some((p) => typeof p[s.key] === "number")
      if (!hasNumeric) return false
      if (s.voltageKey) {
        const hasVoltageTelemetry = this.points.some((p) => typeof p[s.voltageKey] === "number")
        if (hasVoltageTelemetry) {
          return this.points.some(
            (p) => typeof p[s.voltageKey] === "number" && p[s.voltageKey] >= INACTIVE_VOLTAGE_V
          )
        }
      }
      return true
    })
  },

  syncLegend() {
    const series = this.activeSeries()
    this.legendLeft.innerHTML = ""

    for (const s of series) {
      const hidden = this.hiddenSeries.has(s.key)
      const color = readCssVar(s.cssVar, "#1d4ed8")
      const btn = document.createElement("button")
      btn.type = "button"
      btn.className =
        "inline-flex cursor-pointer items-center gap-1.5 rounded border px-2 py-0.5 text-[11px] font-medium transition-opacity duration-150"
      btn.style.borderColor = "var(--tv-border)"
      btn.style.backgroundColor = hidden ? "transparent" : "var(--tv-surface-subtle)"
      btn.style.color = hidden ? "var(--tv-ink-muted)" : "var(--tv-ink)"
      btn.style.opacity = hidden ? "0.55" : "1"
      btn.setAttribute("aria-pressed", String(!hidden))

      const swatch = document.createElement("span")
      swatch.className = "inline-block h-2 w-2 rounded-full"
      swatch.style.backgroundColor = color

      const label = document.createElement("span")
      label.textContent = s.label

      btn.appendChild(swatch)
      btn.appendChild(label)

      btn.addEventListener("click", () => {
        if (this.hiddenSeries.has(s.key)) {
          this.hiddenSeries.delete(s.key)
        } else {
          // Keep at least one series visible
          const visibleCount = series.filter((item) => !this.hiddenSeries.has(item.key)).length
          if (visibleCount > 1) {
            this.hiddenSeries.add(s.key)
          }
        }
        this.syncLegend()
        this.draw()
      })

      this.legendLeft.appendChild(btn)
    }

    const sampleCount = this.points.length
    this.legendRight.textContent =
      sampleCount === 1 ? "1 sample" : `${sampleCount} samples`
  },

  onPointerMove(clientX) {
    if (!this.plotGeom || this.points.length === 0) return
    const rect = this.canvas.getBoundingClientRect()
    const x = clientX - rect.left
    const { padLeft, plotW, minT, spanT } = this.plotGeom

    const clamped = Math.max(padLeft, Math.min(padLeft + plotW, x))
    const targetT = minT + ((clamped - padLeft) / Math.max(plotW, 1)) * spanT

    let bestIdx = 0
    let bestDist = Infinity
    for (let i = 0; i < this.points.length; i++) {
      const dist = Math.abs(this.points[i].t - targetT)
      if (dist < bestDist) {
        bestDist = dist
        bestIdx = i
      }
    }

    if (this.hoverIndex !== bestIdx) {
      this.hoverIndex = bestIdx
      this.draw()
    }
  },

  clearHover() {
    if (this.hoverIndex !== null) {
      this.hoverIndex = null
      this.tooltipEl.classList.add("hidden")
      this.draw()
    }
  },

  draw() {
    const rect = this.canvasWrap.getBoundingClientRect()
    const width = Math.max(Math.floor(rect.width), 240)
    const height = Math.max(Math.floor(rect.height), 180)
    const dpr = Math.min(window.devicePixelRatio || 1, 2)

    if (this.canvas.width !== Math.floor(width * dpr) || this.canvas.height !== Math.floor(height * dpr)) {
      this.canvas.width = Math.floor(width * dpr)
      this.canvas.height = Math.floor(height * dpr)
    }

    const ctx = this.canvas.getContext("2d")
    if (!ctx) return
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
    ctx.clearRect(0, 0, width, height)

    const gridColor = readCssVar("--tv-chart-grid", "rgba(15,23,34,0.08)")
    const zeroColor = readCssVar("--tv-chart-zero", "rgba(15,23,34,0.28)")
    const axisColor = readCssVar("--tv-chart-axis", "#5c6d82")
    const importColor = readCssVar("--tv-import", "#1d4ed8")
    const exportColor = readCssVar("--tv-export", "#047857")
    const totalFill = readCssVar("--tv-chart-total-fill", "rgba(29,78,216,0.10)")
    const exportFill = readCssVar("--tv-chart-export-fill", "rgba(4,120,87,0.12)")
    const monoFont = readCssVar("--tv-font-mono", "ui-monospace, monospace")

    const active = this.activeSeries()
    const visible = active.filter((s) => !this.hiddenSeries.has(s.key))

    if (this.points.length === 0 || visible.length === 0) {
      ctx.fillStyle = axisColor
      ctx.font = `12px ${readCssVar("--tv-font-sans", "sans-serif")}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      const message =
        this.points.length === 0
          ? "No samples in this time window — waiting for live telemetry"
          : "No active channels reported in this time window"
      ctx.fillText(message, width / 2, height / 2)
      this.tooltipEl.classList.add("hidden")
      this.plotGeom = null
      return
    }

    // Collect numeric domain across visible series
    let minVal = Infinity
    let maxVal = -Infinity
    for (const p of this.points) {
      for (const s of visible) {
        const v = p[s.key]
        if (typeof v === "number" && !Number.isNaN(v)) {
          if (this.kind === "voltage" && v < INACTIVE_VOLTAGE_V) continue
          if (v < minVal) minVal = v
          if (v > maxVal) maxVal = v
        }
      }
    }

    if (!Number.isFinite(minVal) || !Number.isFinite(maxVal)) {
      this.tooltipEl.classList.add("hidden")
      return
    }

    if (this.kind === "power") {
      const allNonNegative = minVal >= 0
      const allNonPositive = maxVal <= 0
      if (minVal > 0 && minVal < maxVal * 0.35) minVal = 0
      if (maxVal < 0 && Math.abs(maxVal) < Math.abs(minVal) * 0.35) maxVal = 0
      const range = maxVal - minVal
      const pad = range === 0 ? Math.max(Math.abs(maxVal) * 0.15, 25) : range * 0.12
      minVal = allNonNegative ? Math.max(0, minVal - pad) : minVal - pad
      maxVal = allNonPositive ? Math.min(0, maxVal + pad) : maxVal + pad
    } else {
      // Voltage: tight precision band around RMS readings
      const range = maxVal - minVal
      const pad = Math.max(range * 0.18, 2.5)
      minVal = Math.max(0, minVal - pad)
      maxVal += pad
    }

    const useKw = this.kind === "power" && Math.max(Math.abs(minVal), Math.abs(maxVal)) >= 1000

    const padLeft = 58
    const padRight = 14
    const padTop = 12
    const padBottom = 26
    const plotW = Math.max(width - padLeft - padRight, 40)
    const plotH = Math.max(height - padTop - padBottom, 40)

    const minT = this.points[0].t
    const maxT = this.points[this.points.length - 1].t
    const spanT = Math.max(maxT - minT, 1000)

    const xOf = (t) =>
      this.points.length === 1
        ? padLeft + plotW / 2
        : padLeft + ((t - minT) / spanT) * plotW
    const yOf = (v) => padTop + plotH - ((v - minVal) / Math.max(maxVal - minVal, 1e-6)) * plotH

    this.plotGeom = { padLeft, padRight, padTop, padBottom, plotW, plotH, minT, maxT, spanT, xOf, yOf }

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

    // X axis labels
    const xTicks = Math.min(4, Math.max(2, Math.floor(plotW / 120)))
    ctx.fillStyle = axisColor
    ctx.textAlign = "center"
    ctx.textBaseline = "top"
    for (let i = 0; i <= xTicks; i++) {
      const frac = i / xTicks
      const t = minT + frac * spanT
      const x = padLeft + frac * plotW
      if (i === 0) ctx.textAlign = "left"
      else if (i === xTicks) ctx.textAlign = "right"
      else ctx.textAlign = "center"
      ctx.fillText(formatClock(t, spanT), x, padTop + plotH + 8)
    }

    // Subtle area fill under primary Net Pt line
    if (this.kind === "power" && visible.some((s) => s.key === "pt") && this.points.length > 1) {
      const baseVal = minVal < 0 && maxVal > 0 ? 0 : minVal
      const baseY = yOf(baseVal)
      const lastPt = [...this.points].reverse().find((p) => typeof p.pt === "number")
      const isExporting = lastPt && lastPt.pt < 0

      ctx.save()
      ctx.fillStyle = isExporting ? exportFill : totalFill
      ctx.beginPath()
      let started = false
      let firstX = padLeft
      let lastX = padLeft
      for (const p of this.points) {
        if (typeof p.pt !== "number") continue
        const x = xOf(p.t)
        const y = yOf(p.pt)
        if (!started) {
          ctx.moveTo(x, baseY)
          ctx.lineTo(x, y)
          firstX = x
          started = true
        } else {
          ctx.lineTo(x, y)
        }
        lastX = x
      }
      if (started) {
        ctx.lineTo(lastX, baseY)
        ctx.lineTo(firstX, baseY)
        ctx.closePath()
        ctx.fill()
      }
      ctx.restore()
    }

    // Draw each visible line (secondary first, primary on top)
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
      let plottedCount = 0
      let singlePoint = null

      ctx.beginPath()
      for (const p of this.points) {
        const v = p[s.key]
        const valid =
          typeof v === "number" &&
          !Number.isNaN(v) &&
          (this.kind !== "voltage" || v >= INACTIVE_VOLTAGE_V)

        if (!valid) {
          drawing = false
          continue
        }

        const x = xOf(p.t)
        const y = yOf(v)
        plottedCount += 1
        singlePoint = { x, y }

        if (!drawing) {
          ctx.moveTo(x, y)
          drawing = true
        } else {
          ctx.lineTo(x, y)
        }
      }
      ctx.stroke()

      // Single-point dot fallback so 1-sample buffers still display visibly
      if (plottedCount === 1 && singlePoint) {
        ctx.fillStyle = strokeColor
        ctx.beginPath()
        ctx.arc(singlePoint.x, singlePoint.y, 4, 0, Math.PI * 2)
        ctx.fill()
      }

      ctx.restore()
    }

    // Hover crosshair & tooltip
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
        const v = point[s.key]
        if (typeof v !== "number" || Number.isNaN(v)) continue
        if (this.kind === "voltage" && v < INACTIVE_VOLTAGE_V) continue

        let dotColor = readCssVar(s.cssVar, "#1d4ed8")
        if (s.key === "pt") {
          dotColor = v < 0 ? exportColor : importColor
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

      this.renderTooltip(point, visible, hx, width)
    } else {
      this.tooltipEl.classList.add("hidden")
    }
  },

  renderTooltip(point, visible, hx, width) {
    const timeStr = `${formatClock(point.t, 0)} UTC`
    const rowsHtml = visible
      .map((s) => {
        const v = point[s.key]
        if (typeof v !== "number" || Number.isNaN(v)) return ""
        if (this.kind === "voltage" && v < INACTIVE_VOLTAGE_V) return ""
        let color = readCssVar(s.cssVar, "#60a5fa")
        if (s.key === "pt") {
          color = v < 0 ? readCssVar("--tv-export", "#34d399") : readCssVar("--tv-import", "#60a5fa")
        }
        return `<div class="flex items-center justify-between gap-4 py-0.5">
          <span class="inline-flex items-center gap-1.5 opacity-85">
            <span style="background:${color}" class="inline-block h-2 w-2 rounded-full"></span>
            ${s.label}
          </span>
          <span class="tv-mono font-semibold">${formatTooltipValue(v, this.kind)}</span>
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

    const tooltipW = this.tooltipEl.offsetWidth || 176
    const placeLeft = hx + 14 + tooltipW > width
    const leftPx = placeLeft ? Math.max(8, hx - tooltipW - 14) : Math.min(width - tooltipW - 8, hx + 14)
    this.tooltipEl.style.left = `${leftPx}px`
  },
}
