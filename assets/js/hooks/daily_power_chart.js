// HiDPI Canvas chart for OverviewLive's Daily Power Distribution Curve (00:00 – 23:59).
// Features:
// - Fixed 24-hour proportional X-axis (288 five-minute buckets)
// - Bidirectional meters: 0 W reference line + exact zero-crossing split area fills
//   (emerald for pt < 0 exporting surplus; amber for pt >= 0 importing from grid)
// - Unidirectional / load meters: crisp overlaid lines in distinct high-contrast accents
// - Interactive legend pills to toggle any meter series on/off (scales cleanly to N devices)
// - Synchronized vertical crosshair & floating tooltip showing exact bucket timestamp and
//   every visible meter's W/kW reading ("—" when a meter had no data in that bucket)
// - Cross-chart hour hover synchronization with HourlyEnergyChart
// - Instant light/dark theme redraw via MutationObserver

const OVERVIEW_HOVER_EVENT = "trivoltex:overview-hover"
const BUCKETS_PER_DAY = 288
const BUCKET_MINUTES = 5

function readCssVar(name, fallback) {
  const val = getComputedStyle(document.documentElement).getPropertyValue(name).trim()
  return val || fallback
}

function pad2(n) {
  return String(n).padStart(2, "0")
}

function formatBucketTime(bucketIdx) {
  const totalMin = Math.max(0, Math.min(24 * 60 - 1, bucketIdx * BUCKET_MINUTES))
  const hh = Math.floor(totalMin / 60)
  const mm = totalMin % 60
  return `${pad2(hh)}:${pad2(mm)}`
}

function formatBucketRange(bucketIdx) {
  const startMin = bucketIdx * BUCKET_MINUTES
  const endMin = Math.min(24 * 60, startMin + BUCKET_MINUTES)
  const sh = Math.floor(startMin / 60)
  const sm = startMin % 60
  const eh = Math.floor(endMin / 60)
  const em = endMin % 60
  if (endMin >= 24 * 60) {
    return `${pad2(sh)}:${pad2(sm)} – 23:59`
  }
  return `${pad2(sh)}:${pad2(sm)} – ${pad2(eh)}:${pad2(em)}`
}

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

function currentLocalBucketIndex(timezone) {
  try {
    const parts = new Intl.DateTimeFormat("en-GB", {
      timeZone: timezone || undefined,
      hour: "2-digit",
      minute: "2-digit",
      hourCycle: "h23",
    }).formatToParts(new Date())
    const hh = Number(parts.find((p) => p.type === "hour")?.value || 0) % 24
    const mm = Number(parts.find((p) => p.type === "minute")?.value || 0)
    return Math.max(0, Math.min(BUCKETS_PER_DAY - 1, Math.floor((hh * 60 + mm) / BUCKET_MINUTES)))
  } catch (_err) {
    const now = new Date()
    return Math.floor((now.getHours() * 60 + now.getMinutes()) / BUCKET_MINUTES)
  }
}

export const DailyPowerChart = {
  mounted() {
    this.hiddenSeries = new Set()
    this.hoverBucket = null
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
      const dateChanged = data.power_chart.date !== this.payload.date
      this.applyPayload(data.power_chart)
      if (dateChanged) {
        this.hoverBucket = null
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

  applyPayload(raw) {
    const rawSeries = Array.isArray(raw.series) ? raw.series : []
    const normalizedSeries = rawSeries.map((s) => {
      const bucketMap = new Map()
      const points = Array.isArray(s.points) ? s.points : []
      let latestVal = null
      for (const pair of points) {
        if (Array.isArray(pair) && pair.length >= 2 && typeof pair[1] === "number") {
          bucketMap.set(pair[0], pair[1])
          latestVal = pair[1]
        }
      }
      return { ...s, points, bucketMap, latestVal }
    })

    this.payload = {
      date: raw.date || null,
      timezone: raw.timezone || null,
      viewing_today: Boolean(raw.viewing_today),
      bucket_count: Number(raw.bucket_count || BUCKETS_PER_DAY),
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
      this.i18n.ariaPower || "Daily 24-hour active power distribution curve across all meters"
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
    this.legendLeft.innerHTML = ""

    const exportColor = readCssVar("--tv-export", "#047857")
    const importColor = readCssVar("--tv-warn", "#b45309")

    for (const s of series) {
      const hidden = this.hiddenSeries.has(s.id)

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
        valSpan.style.color = hidden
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
        if (this.hiddenSeries.has(s.id)) {
          this.hiddenSeries.delete(s.id)
        } else {
          this.hiddenSeries.add(s.id)
        }
        this.syncLegend()
        this.draw()
      })

      this.legendLeft.appendChild(btn)
    }

    const populatedBuckets = new Set()
    for (const s of series) {
      if (this.hiddenSeries.has(s.id)) continue
      for (const b of s.bucketMap.keys()) populatedBuckets.add(b)
    }

    const template = this.i18n.activeBuckets || "__COUNT__ active 5m buckets"
    this.legendRight.textContent = template.replace("__COUNT__", String(populatedBuckets.size))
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
    const { padLeft, plotW, bucketCount } = this.plotGeom

    const clamped = Math.max(padLeft, Math.min(padLeft + plotW, x))
    const frac = (clamped - padLeft) / Math.max(plotW, 1)
    const bucketIdx = Math.max(0, Math.min(bucketCount - 1, Math.round(frac * (bucketCount - 1))))

    if (this.hoverBucket !== bucketIdx) {
      this.hoverBucket = bucketIdx
      this.draw()
    }

    const hour = Math.floor((bucketIdx * BUCKET_MINUTES) / 60)
    this.broadcastHover(hour)
  },

  clearHover(broadcast = false) {
    if (this.hoverBucket !== null) {
      this.hoverBucket = null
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
    const visible = allSeries.filter((s) => !this.hiddenSeries.has(s.id))

    if (allSeries.length === 0 || visible.length === 0) {
      ctx.fillStyle = axisColor
      ctx.font = `12px ${sansFont}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      const msg =
        allSeries.length === 0
          ? this.i18n.emptyNoPower || "No active power samples recorded for this day"
          : this.i18n.allHidden || "All series hidden — click a legend item to display"
      ctx.fillText(msg, width / 2, height / 2)
      this.tooltipEl.classList.add("hidden")
      this.plotGeom = null
      return
    }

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
        this.i18n.emptyNoPower || "No active power samples recorded for this day",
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
    const bucketCount = this.payload.bucket_count || BUCKETS_PER_DAY

    const padLeft = 60
    const padRight = 16
    const padTop = 16
    const padBottom = 26
    const plotW = Math.max(width - padLeft - padRight, 40)
    const plotH = Math.max(height - padTop - padBottom, 40)

    const xOfBucket = (b) => padLeft + (b / Math.max(bucketCount - 1, 1)) * plotW
    const yOf = (v) =>
      padTop + plotH - ((v - domainMin) / Math.max(domainMax - domainMin, 1e-6)) * plotH

    this.plotGeom = { padLeft, padRight, padTop, padBottom, plotW, plotH, bucketCount, xOfBucket, yOf }

    // Highlight external hovered hour band (when user hovers a bar in HourlyEnergyChart)
    if (this.externalHoverHour !== null && this.hoverBucket === null) {
      const hStart = this.externalHoverHour * 12
      const hEnd = Math.min(bucketCount - 1, hStart + 12)
      const x1 = xOfBucket(hStart)
      const x2 = xOfBucket(hEnd)
      ctx.fillStyle = hourHoverFill
      ctx.fillRect(x1, padTop, Math.max(2, x2 - x1), plotH)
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

    // Vertical hourly guide hairlines & X-axis local clock ticks (00:00 – 23:59)
    const stepHours = width < 520 ? 6 : 3
    ctx.font = `11px ${monoFont}`
    ctx.textBaseline = "top"

    for (let h = 0; h <= 24; h += stepHours) {
      const b = h === 24 ? bucketCount - 1 : h * 12
      const x = xOfBucket(b)

      if (h > 0 && h < 24) {
        ctx.strokeStyle = gridColor
        ctx.lineWidth = 1
        ctx.beginPath()
        ctx.moveTo(Math.round(x) + 0.5, padTop)
        ctx.lineTo(Math.round(x) + 0.5, padTop + plotH)
        ctx.stroke()
      }

      ctx.fillStyle = axisColor
      if (h === 0) ctx.textAlign = "left"
      else if (h === 24) ctx.textAlign = "right"
      else ctx.textAlign = "center"
      const label = h === 24 ? "23:59" : `${pad2(h)}:00`
      ctx.fillText(label, x, padTop + plotH + 8)
    }

    // Current-time marker when viewing Today
    if (this.payload.viewing_today) {
      const nowBucket = currentLocalBucketIndex(this.payload.timezone)
      const nowX = Math.round(xOfBucket(nowBucket)) + 0.5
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

    // 1) Bidirectional meters: zero-crossed emerald (export, pt < 0) & amber (import, pt >= 0) fills + strokes
    const zeroY = yOf(0)
    const bidirSeries = visible.filter((s) => s.mode === "bidirectional")
    for (const s of bidirSeries) {
      this.drawBidirectionalSeries(ctx, s, xOfBucket, yOf, zeroY, {
        exportColor,
        importColor,
        exportFill,
        importFill,
      })
    }

    // 2) Unidirectional / load meters: crisp overlaid lines on top
    const unidirSeries = visible.filter((s) => s.mode !== "bidirectional")
    for (const s of unidirSeries) {
      this.drawUnidirectionalSeries(ctx, s, xOfBucket, yOf, this.seriesColor(s))
    }

    // 3) Hover crosshair, active dots, and floating tooltip
    if (this.hoverBucket !== null) {
      this.drawHoverOverlay(ctx, visible, xOfBucket, yOf, width, {
        exportColor,
        importColor,
      })
    } else {
      this.tooltipEl.classList.add("hidden")
    }
  },

  drawBidirectionalSeries(ctx, series, xOfBucket, yOf, zeroY, colors) {
    const pts = series.points
    if (!pts || pts.length === 0) return

    const dash = series.role_index > 0 ? [6, 3] : []

    // Split into contiguous runs (consecutive 5-min buckets)
    const runs = []
    let currentRun = []
    for (const [b, v] of pts) {
      if (currentRun.length > 0 && b - currentRun[currentRun.length - 1][0] > 1) {
        runs.push(currentRun)
        currentRun = []
      }
      currentRun.push([b, v])
    }
    if (currentRun.length > 0) runs.push(currentRun)

    // Draw area fills & sign-colored line segments with exact zero-crossing interpolation
    for (const run of runs) {
      if (run.length === 1) {
        const [b, v] = run[0]
        const x = xOfBucket(b)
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
        const [b1, v1] = run[i]
        const [b2, v2] = run[i + 1]
        const x1 = xOfBucket(b1)
        const y1 = yOf(v1)
        const x2 = xOfBucket(b2)
        const y2 = yOf(v2)

        const crossesZero = (v1 < 0 && v2 > 0) || (v1 > 0 && v2 < 0)

        if (crossesZero) {
          const t = (0 - v1) / (v2 - v1)
          const xz = x1 + t * (x2 - x1)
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

  drawUnidirectionalSeries(ctx, series, xOfBucket, yOf, strokeColor) {
    const pts = series.points
    if (!pts || pts.length === 0) return

    ctx.save()
    ctx.strokeStyle = strokeColor
    ctx.lineWidth = 2.0
    ctx.lineCap = "round"
    ctx.lineJoin = "round"

    let drawing = false
    let prevB = null
    let runLen = 0
    let lastCoord = null
    const isolatedDots = []

    ctx.beginPath()
    for (const [b, v] of pts) {
      const x = xOfBucket(b)
      const y = yOf(v)

      if (prevB !== null && b - prevB > 1) {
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

      prevB = b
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

  drawHoverOverlay(ctx, visible, xOfBucket, yOf, width, colors) {
    const { padTop, plotH } = this.plotGeom
    const hx = xOfBucket(this.hoverBucket)

    // Vertical crosshair
    ctx.save()
    ctx.strokeStyle = readCssVar("--tv-border-strong", "#94a3b8")
    ctx.lineWidth = 1
    ctx.setLineDash([3, 3])
    ctx.beginPath()
    ctx.moveTo(Math.round(hx) + 0.5, padTop)
    ctx.lineTo(Math.round(hx) + 0.5, padTop + plotH)
    ctx.stroke()
    ctx.restore()

    // Dots on visible series that have data at this exact bucket
    const rows = []
    for (const s of visible) {
      const val = s.bucketMap.has(this.hoverBucket) ? s.bucketMap.get(this.hoverBucket) : null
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
        const hy = yOf(val)
        ctx.save()
        ctx.fillStyle = color
        ctx.strokeStyle = readCssVar("--tv-surface", "#ffffff")
        ctx.lineWidth = 2
        ctx.beginPath()
        ctx.arc(hx, hy, 4, 0, Math.PI * 2)
        ctx.fill()
        ctx.stroke()
        ctx.restore()
      }

      rows.push({ name: s.name, color, val, dirTag })
    }

    // Build floating tooltip safely with DOM nodes
    this.tooltipEl.innerHTML = ""

    const header = document.createElement("div")
    header.className = "tv-mono mb-1.5 border-b border-white/10 pb-1 text-[11px] font-medium text-slate-300"
    header.textContent = formatBucketRange(this.hoverBucket)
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
