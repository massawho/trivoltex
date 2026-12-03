// Reusable HiDPI Canvas Energy (kWh) chart supporting:
// 1. "comparison" — Dual-series area/line chart (Grid Injection vs. Grid Import / Generation vs. Load)
// 2. "phase_gen"  — Multi-series line chart (Injected Energy Total + Phases A/B/C: epa_g..ept_g)
// 3. "phase_con"  — Multi-series line chart (Consumed Energy Total + Phases A/B/C: epa_c..ept_c or epa..ept)
// Strictly non-bar, shared Y-axis, WCAG AA dark tooltip contrast, mobile touch support, and hover sync.

import {
  LegendSelection,
  createBrushController,
  readCssVar,
} from "./chart_interactions"

function formatKwh(val) {
  if (val === null || val === undefined || Number.isNaN(val)) return "—"
  const abs = Math.abs(val)
  const decimals = abs > 0 && abs < 0.1 ? 3 : 2
  return `${Number(val).toFixed(decimals)} kWh`
}

function formatSignedKwh(val) {
  if (val === null || val === undefined || Number.isNaN(val)) return "—"
  const abs = Math.abs(val)
  const sign = val > 0 ? "+" : val < 0 ? "-" : ""
  const decimals = abs > 0 && abs < 0.1 ? 3 : 2
  return `${sign}${abs.toFixed(decimals)} kWh`
}

function formatAxisKwh(val, compact = false) {
  if (val === 0) return "0"
  const suffix = compact ? "" : " kWh"
  if (val >= 10) return `${Math.round(val)}${suffix}`
  if (val >= 1) return `${Math.abs(val % 1) < 1e-6 ? val.toFixed(0) : val.toFixed(1)}${suffix}`
  if (val >= 0.1) return `${val.toFixed(2)}${suffix}`
  return `${val.toFixed(3).replace(/0+$/, "").replace(/\.$/, "")}${suffix}`
}

function computeNiceKwhTicks(maxVal, targetCount = 4) {
  const safeMax = maxVal > 0 && maxVal < 0.1 ? Math.max(maxVal, 0.02) : Math.max(maxVal, 0.1)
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
  const top = Math.max(step, Math.ceil((safeMax * 1.12) / step) * step)
  const ticks = []
  for (let v = 0; v <= top + step * 0.001; v += step) {
    ticks.push(Math.round(v * 100000) / 100000)
  }
  return { max: top, ticks }
}

const COMPARISON_SERIES = [
  {
    key: "generation",
    strokeVar: "--tv-export",
    fillVar: "--tv-chart-export-fill",
    fallbackStroke: "#047857",
    fallbackFill: "rgba(4, 120, 87, 0.12)",
    area: true,
    lineWidth: 2.0,
  },
  {
    key: "consumption",
    strokeVar: "--tv-import",
    fillVar: "--tv-chart-total-fill",
    fallbackStroke: "#1d4ed8",
    fallbackFill: "rgba(29, 78, 216, 0.10)",
    area: true,
    lineWidth: 2.0,
  },
]

const SUBMETER_SERIES_META = {
  key: "submeter",
  strokeVar: "--tv-phase-b",
  fallbackStroke: "#b7791f",
  area: false,
  dashed: true,
  lineWidth: 1.8,
}

const PHASE_SERIES_META = {
  total: {
    key: "total",
    strokeVar: "--tv-chart-total",
    fallbackStroke: "#1d4ed8",
    area: false,
    lineWidth: 2.3,
    primary: true,
  },
  phase_a: {
    key: "phase_a",
    strokeVar: "--tv-phase-a",
    fallbackStroke: "#d94e2a",
    area: false,
    lineWidth: 1.5,
    primary: false,
  },
  phase_b: {
    key: "phase_b",
    strokeVar: "--tv-phase-b",
    fallbackStroke: "#b7791f",
    area: false,
    lineWidth: 1.5,
    primary: false,
  },
  phase_c: {
    key: "phase_c",
    strokeVar: "--tv-phase-c",
    fallbackStroke: "#0f766e",
    area: false,
    lineWidth: 1.5,
    primary: false,
  },
}

export const GenerationConsumptionChart = {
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

    this.activeView = this.resolveActiveView(null)
    this.legendSelection = new LegendSelection()
    this.hoverIdx = null
    this.isPointerLocal = false
    this.lastGeom = null

    this.buildDom()
    this.bindEvents()
    this.renderViewTabs()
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

  availableViews() {
    const views = this.payload?.available_views
    return Array.isArray(views) && views.length > 0 ? views : ["comparison"]
  },

  resolveActiveView(preferred) {
    const views = this.availableViews()
    if (preferred && views.includes(preferred)) return preferred
    const def = this.payload?.default_view
    if (def && views.includes(def)) return def
    return views[0]
  },

  activeViewData() {
    if (this.activeView === "phase_gen") {
      if (this.payload?.phase_gen) {
        const data = this.payload.phase_gen
        const keys = data.series_keys || []
        const seriesMeta = keys
          .map((k) => {
            const base = PHASE_SERIES_META[k]
            if (!base) return null
            return k === "total"
              ? { ...base, strokeVar: "--tv-export", fallbackStroke: "#047857" }
              : base
          })
          .filter(Boolean)
        return { kind: "phase", points: data.points || [], totals: data.totals || {}, seriesMeta }
      }

      return {
        kind: "phase",
        points: [],
        totals: {},
        seriesMeta: [],
        emptyMessage:
          this.i18n.noPhaseGenData ||
          "No per-phase grid injection/supply registers recorded in this range",
      }
    }

    if (this.activeView === "phase_con" && this.payload?.phase_con) {
      const data = this.payload.phase_con
      const keys = data.series_keys || []
      const seriesMeta = keys.map((k) => PHASE_SERIES_META[k]).filter(Boolean)
      return { kind: "phase", points: data.points || [], totals: data.totals || {}, seriesMeta }
    }

    const mode = this.payload?.source_mode || "grid_exchange"
    const seriesMeta = COMPARISON_SERIES.filter((m) => {
      if (mode === "gross_generation" && m.key === "consumption") return false
      return true
    })
    if (this.payload?.has_submeter) {
      seriesMeta.push(SUBMETER_SERIES_META)
    }

    return {
      kind: "comparison",
      points: this.payload?.points || [],
      totals: this.payload?.totals || {},
      seriesMeta,
    }
  },

  seriesLabel(key) {
    const mode = this.payload?.source_mode || "grid_exchange"
    if (key === "generation") {
      if (mode === "load_consumption" || mode === "grid_exchange") {
        return (
          this.i18n.gridInjectionSupply ||
          this.i18n.gridInjection ||
          this.i18n.totalGeneration ||
          "Grid Injection / Supply"
        )
      }
      return this.i18n.grossGeneration || this.i18n.totalGeneration || "PV Generation"
    }
    if (key === "consumption") {
      return mode === "grid_exchange"
        ? this.i18n.gridSupply || this.i18n.totalConsumption || "Grid Import"
        : this.i18n.loadConsumption || this.i18n.totalConsumption || "Load Consumption"
    }
    if (key === "submeter") {
      return this.payload?.submeter_label || this.i18n.submeter || "Submeters"
    }
    if (key === "total") return this.i18n.total || "Total"
    if (key === "phase_a") return this.i18n.phaseA || "Phase A"
    if (key === "phase_b") return this.i18n.phaseB || "Phase B"
    if (key === "phase_c") return this.i18n.phaseC || "Phase C"
    return key
  },

  tabLabel(view) {
    const mode = this.payload?.source_mode || "grid_exchange"
    if (view === "comparison") {
      return mode === "generation_vs_load"
        ? this.i18n.tabComparisonGenLoad || "Gen vs. Load"
        : this.i18n.tabComparison || "Grid Injection/Supply vs. Load Consumption"
    }
    if (view === "phase_gen") return this.i18n.tabPhaseGen || "Injection/Supply by Phase"
    if (view === "phase_con") return this.i18n.tabPhaseCon || "Consumed by Phase"
    return view
  },

  buildDom() {
    this.el.innerHTML = ""
    this.el.className = "relative select-none"

    this.tabsRow = document.createElement("div")
    this.tabsRow.className = "mb-2.5 hidden flex-wrap items-center gap-1"

    this.headerRow = document.createElement("div")
    this.headerRow.className = "mb-2.5 flex flex-wrap items-center justify-between gap-2"

    this.legendContainer = document.createElement("div")
    this.legendContainer.className = "flex flex-wrap items-center gap-1.5"

    this.balanceBadge = document.createElement("span")
    this.balanceBadge.className = "tv-mono text-[11px] font-semibold"

    this.headerRow.appendChild(this.legendContainer)
    this.headerRow.appendChild(this.balanceBadge)

    this.canvasWrap = document.createElement("div")
    this.canvasWrap.className = `relative w-full ${this.heightClass}`

    this.canvas = document.createElement("canvas")
    this.canvas.className = "block h-full w-full cursor-crosshair"
    this.canvas.setAttribute("role", "img")
    this.canvas.setAttribute("aria-label", this.i18n.ariaLabel || "Energy time series chart")

    this.tooltip = document.createElement("div")
    this.tooltip.className =
      "pointer-events-none absolute top-2 z-20 hidden max-w-[calc(100%-16px)] min-w-[190px] rounded-md border px-2.5 py-2 text-xs shadow-lg"
    this.tooltip.style.backgroundColor = "var(--tv-chart-tooltip-bg)"
    this.tooltip.style.color = "var(--tv-chart-tooltip-ink)"
    this.tooltip.style.borderColor = "var(--tv-chart-tooltip-border)"

    this.canvasWrap.appendChild(this.canvas)
    this.canvasWrap.appendChild(this.tooltip)
    this.el.appendChild(this.tabsRow)
    this.el.appendChild(this.headerRow)
    this.el.appendChild(this.canvasWrap)
  },

  renderViewTabs() {
    const views = this.availableViews()
    this.tabsRow.innerHTML = ""
    if (views.length <= 1) {
      this.tabsRow.classList.add("hidden")
      this.tabsRow.classList.remove("flex")
      return
    }

    this.tabsRow.classList.remove("hidden")
    this.tabsRow.classList.add("flex")

    const group = document.createElement("div")
    group.className =
      "inline-flex flex-wrap items-center rounded-md border border-[var(--tv-border)] bg-[var(--tv-surface-subtle)] p-0.5 text-[11px] font-medium"

    for (const view of views) {
      const active = view === this.activeView
      const btn = document.createElement("button")
      btn.type = "button"
      btn.dataset.energyView = view
      btn.setAttribute("aria-pressed", String(active))
      btn.className = [
        "cursor-pointer rounded-[4px] px-2 py-0.5 transition-colors duration-150",
        active
          ? "bg-[var(--tv-surface)] text-[var(--tv-ink)] shadow-xs"
          : "text-[var(--tv-ink-muted)] hover:text-[var(--tv-ink)]",
      ].join(" ")
      btn.textContent = this.tabLabel(view)
      btn.addEventListener("click", () => {
        if (this.activeView === view) return
        this.activeView = view
        this.legendSelection.reset()
        this.hoverIdx = null
        this.tooltip.classList.add("hidden")
        this.renderViewTabs()
        this.renderLegend()
        this.draw()
      })
      group.appendChild(btn)
    }

    this.tabsRow.appendChild(group)
  },

  handlePointerAt(clientX) {
    if (this.brush?.isDragging() || !this.lastGeom) return
    const { points } = this.activeViewData()
    if (points.length === 0) return

    const rect = this.canvas.getBoundingClientRect()
    const x = clientX - rect.left
    const { padLeft, plotW } = this.lastGeom
    if (x < padLeft || x > padLeft + plotW) {
      this.clearHover(true)
      return
    }

    const frac = (x - padLeft) / Math.max(plotW, 1)
    const idx =
      points.length === 1
        ? 0
        : Math.max(0, Math.min(points.length - 1, Math.round(frac * (points.length - 1))))

    this.isPointerLocal = true
    if (this.hoverIdx !== idx) {
      this.hoverIdx = idx
      this.draw()
    }
    const pt = points[idx]
    if (pt) {
      window.dispatchEvent(
        new CustomEvent(this.hoverEventName, {
          detail: {
            sourceId: this.el.id,
            t: pt.t,
            ms: pt.t,
            startMs: pt.t,
            endMs: pt.end_ms,
          },
        })
      )
    }
  },

  clearHover(broadcast) {
    if (this.hoverIdx === null) return
    this.hoverIdx = null
    this.isPointerLocal = false
    this.tooltip.classList.add("hidden")
    this.draw()
    if (broadcast) {
      window.dispatchEvent(
        new CustomEvent(this.hoverEventName, {
          detail: { sourceId: this.el.id, t: null, ms: null, startMs: null, endMs: null },
        })
      )
    }
  },

  bindEvents() {
    this.brush = createBrushController({
      canvas: this.canvas,
      getGeom: () => this.lastGeom,
      getTimezone: () => this.payload?.timezone,
      onStateChange: () => {
        if (this.brush.isDragging()) {
          this.hoverIdx = null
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
      const { points } = this.activeViewData()
      if (typeof synced !== "number" || points.length === 0) {
        if (this.hoverIdx !== null) {
          this.hoverIdx = null
          this.isPointerLocal = false
          this.draw()
        }
        return
      }
      let bestIdx = 0
      let bestDist = Infinity
      for (let i = 0; i < points.length; i++) {
        const mid =
          typeof points[i].end_ms === "number" ? (points[i].t + points[i].end_ms) / 2 : points[i].t
        const dist = Math.abs(mid - synced)
        if (dist < bestDist) {
          bestDist = dist
          bestIdx = i
        }
      }
      this.isPointerLocal = false
      if (this.hoverIdx !== bestIdx) {
        this.hoverIdx = bestIdx
        this.draw()
      }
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

    this.handleEvent("gen_vs_con:update", (data) => {
      if (!data) return
      if (data.target_id && data.target_id !== this.el.id) return
      if (data.reset_legend) this.legendSelection.reset()
      this.payload = data.payload || data
      this.activeView = this.resolveActiveView(data.reset_legend ? null : this.activeView)
      if (!data.live_refresh) {
        this.hoverIdx = null
        this.tooltip.classList.add("hidden")
      }
      this.renderViewTabs()
      this.renderLegend()
      this.draw()
    })

    this.handleEvent("overview:update", (data) => {
      if (this.syncGroup !== "overview" || !data || !data.gen_vs_con_chart) return
      this.payload = data.gen_vs_con_chart
      this.activeView = this.resolveActiveView(this.activeView)
      this.renderViewTabs()
      this.renderLegend()
      this.draw()
    })
  },

  renderLegend() {
    const { kind, points, totals, seriesMeta } = this.activeViewData()
    const allTags = seriesMeta.map((s) => s.key)
    this.legendContainer.innerHTML = ""

    const hint = this.legendSelection.tooltipHint(allTags, this.i18n)

    for (const meta of seriesMeta) {
      const selected = this.legendSelection.isSelected(meta.key, allTags)
      const color = readCssVar(meta.strokeVar, meta.fallbackStroke)
      const totalVal =
        kind === "comparison"
          ? meta.key === "generation"
            ? totals.generation_kwh
            : meta.key === "submeter"
              ? totals.submeter_kwh
              : totals.consumption_kwh
          : totals[meta.key]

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
      swatch.style.width = meta.primary ? "11px" : "8px"
      swatch.style.height = meta.primary ? "3px" : "8px"
      swatch.style.backgroundColor = color

      const name = document.createElement("span")
      name.textContent = this.seriesLabel(meta.key)

      const val = document.createElement("span")
      val.className = "tv-mono text-[10px] text-[var(--tv-ink-secondary)]"
      val.textContent = formatKwh(totalVal ?? 0)

      btn.appendChild(swatch)
      btn.appendChild(name)
      btn.appendChild(val)

      btn.addEventListener("click", () => {
        this.legendSelection.clickTag(meta.key, allTags)
        this.renderLegend()
        this.draw()
      })

      this.legendContainer.appendChild(btn)
    }

    this.legendSelection.appendResetPillIfNeeded(this.legendContainer, allTags, this.i18n, () => {
      this.renderLegend()
      this.draw()
    })

    const hasData = points.some((p) => seriesMeta.some((m) => typeof p[m.key] === "number"))
    if (
      kind === "comparison" &&
      seriesMeta.length > 1 &&
      hasData &&
      typeof totals.balance_kwh === "number"
    ) {
      const bal = totals.balance_kwh
      const balLabel = this.i18n.balance || "Balance"
      this.balanceBadge.textContent = `${balLabel}: ${formatSignedKwh(bal)}`
      this.balanceBadge.style.color =
        bal > 0
          ? readCssVar("--tv-export", "#047857")
          : bal < 0
            ? readCssVar("--tv-import", "#1d4ed8")
            : readCssVar("--tv-ink-muted", "#5c6d82")
    } else {
      this.balanceBadge.textContent = ""
    }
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

    const viewData = this.activeViewData()
    const { kind, points, seriesMeta } = viewData
    const hasValues = points.some((p) => seriesMeta.some((m) => typeof p[m.key] === "number"))

    if (!hasValues) {
      this.lastGeom = null
      this.tooltip.classList.add("hidden")
      ctx.fillStyle = axisColor
      ctx.font = `500 12px ${sansFont}`
      ctx.textAlign = "center"
      ctx.textBaseline = "middle"
      ctx.fillText(
        viewData.emptyMessage ||
          this.i18n.emptyState ||
          "No generation or consumption data recorded in this range",
        width / 2,
        height / 2,
        Math.max(width - 24, 120)
      )
      return
    }

    const allTags = seriesMeta.map((s) => s.key)
    const visibleMeta = seriesMeta.filter((m) => this.legendSelection.isSelected(m.key, allTags))

    if (visibleMeta.length === 0) {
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
    for (const p of points) {
      for (const m of visibleMeta) {
        const v = p[m.key]
        if (typeof v === "number" && v > maxVal) maxVal = v
      }
    }

    const { max: yMax, ticks: yTicks } = computeNiceKwhTicks(maxVal, 4)

    const narrow = width < 460
    const padLeft = narrow ? 44 : 60
    const padRight = narrow ? 10 : 14
    const padTop = 10
    const padBottom = 26
    const plotW = Math.max(width - padLeft - padRight, 40)
    const plotH = Math.max(height - padTop - padBottom, 40)

    const domainStartMs = this.payload.from_ms || points[0].t
    const domainEndMs = Math.max(
      this.payload.to_ms || points[points.length - 1].end_ms || points[points.length - 1].t + 1000,
      domainStartMs + 1000
    )

    this.lastGeom = { padLeft, padTop, plotW, plotH, domainStartMs, domainEndMs }

    const xOfIdx = (idx) =>
      points.length === 1 ? padLeft + plotW / 2 : padLeft + (idx / (points.length - 1)) * plotW
    const yOf = (v) => padTop + plotH - (Math.max(0, v) / yMax) * plotH
    const baseY = yOf(0)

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
      ctx.fillText(formatAxisKwh(tick, narrow), padLeft - 6, y)
    }

    const maxLabels = Math.max(narrow ? 3 : 4, Math.min(8, Math.floor(plotW / 72)))
    const stepIdx = Math.max(1, Math.ceil((points.length - 1) / Math.max(maxLabels - 1, 1)))
    ctx.textAlign = "center"
    ctx.textBaseline = "top"
    ctx.fillStyle = axisColor
    for (let i = 0; i < points.length; i += stepIdx) {
      const x = xOfIdx(i)
      ctx.strokeStyle = gridColor
      ctx.lineWidth = 1
      ctx.beginPath()
      ctx.moveTo(Math.round(x) + 0.5, padTop)
      ctx.lineTo(Math.round(x) + 0.5, padTop + plotH)
      ctx.stroke()

      const label = points[i].label || ""
      const halfW = ctx.measureText(label).width / 2 + 4
      const clampedX = Math.max(padLeft + halfW, Math.min(width - halfW, x))
      ctx.fillText(label, clampedX, padTop + plotH + 7)
    }

    // Draw phases first and primary total on top in phase mode
    const drawOrder =
      kind === "phase"
        ? [...visibleMeta.filter((m) => !m.primary), ...visibleMeta.filter((m) => m.primary)]
        : visibleMeta

    ctx.save()
    ctx.beginPath()
    ctx.rect(padLeft, padTop, plotW, plotH)
    ctx.clip()

    for (const meta of drawOrder) {
      const strokeColor = readCssVar(meta.strokeVar, meta.fallbackStroke)
      const fillColor = meta.fillVar ? readCssVar(meta.fillVar, meta.fallbackFill) : null

      const runs = []
      let current = []
      for (let i = 0; i < points.length; i++) {
        const v = points[i][meta.key]
        if (typeof v === "number") {
          current.push({ x: xOfIdx(i), y: yOf(v) })
        } else if (current.length > 0) {
          runs.push(current)
          current = []
        }
      }
      if (current.length > 0) runs.push(current)

      for (const run of runs) {
        if (meta.area && fillColor && run.length >= 2) {
          ctx.fillStyle = fillColor
          ctx.beginPath()
          ctx.moveTo(run[0].x, baseY)
          for (const pt of run) ctx.lineTo(pt.x, pt.y)
          ctx.lineTo(run[run.length - 1].x, baseY)
          ctx.closePath()
          ctx.fill()
        }

        ctx.strokeStyle = strokeColor
        ctx.lineWidth = meta.lineWidth || 2.0
        ctx.lineJoin = "round"
        ctx.lineCap = "round"
        ctx.setLineDash(meta.dashed ? [5, 3] : [])
        ctx.beginPath()
        for (let j = 0; j < run.length; j++) {
          if (j === 0) ctx.moveTo(run[j].x, run[j].y)
          else ctx.lineTo(run[j].x, run[j].y)
        }
        ctx.stroke()
        if (meta.dashed) ctx.setLineDash([])

        if (run.length === 1) {
          ctx.fillStyle = strokeColor
          ctx.beginPath()
          ctx.arc(run[0].x, run[0].y, 3.5, 0, Math.PI * 2)
          ctx.fill()
        }
      }
    }

    ctx.restore()

    if (this.brush) {
      this.brush.draw(ctx, this.lastGeom, width)
    }

    if (this.hoverIdx !== null && !this.brush?.isDragging()) {
      const p = points[this.hoverIdx]
      if (p && visibleMeta.some((m) => typeof p[m.key] === "number")) {
        const cx = xOfIdx(this.hoverIdx)
        ctx.save()
        ctx.strokeStyle = axisColor
        ctx.lineWidth = 1
        ctx.setLineDash([3, 3])
        ctx.beginPath()
        ctx.moveTo(Math.round(cx) + 0.5, padTop)
        ctx.lineTo(Math.round(cx) + 0.5, padTop + plotH)
        ctx.stroke()
        ctx.setLineDash([])

        for (const meta of visibleMeta) {
          const v = p[meta.key]
          if (typeof v === "number") {
            ctx.fillStyle = readCssVar(meta.strokeVar, meta.fallbackStroke)
            ctx.beginPath()
            ctx.arc(cx, yOf(v), meta.primary === false ? 3 : 4, 0, Math.PI * 2)
            ctx.fill()
            ctx.strokeStyle = readCssVar("--tv-surface", "#ffffff")
            ctx.lineWidth = 1.5
            ctx.stroke()
          }
        }
        ctx.restore()

        if (this.isPointerLocal) {
          this.renderTooltip(kind, p, visibleMeta, cx, width)
        } else {
          this.tooltip.classList.add("hidden")
        }
        return
      }
    }

    this.tooltip.classList.add("hidden")
  },

  renderTooltip(kind, point, visibleMeta, cx, canvasWidth) {
    // High-contrast light colors strictly for text inside the dark tooltip surface (WCAG AA)
    const tipExportColor = readCssVar("--tv-tooltip-export", "#34d399")
    const tipImportColor = readCssVar("--tv-tooltip-import", "#60a5fa")

    const rows = visibleMeta
      .filter((meta) => typeof point[meta.key] === "number")
      .map((meta) => {
        const color =
          meta.key === "generation"
            ? tipExportColor
            : meta.key === "consumption"
              ? tipImportColor
              : meta.key === "submeter"
                ? "#fbbf24"
                : readCssVar(meta.strokeVar, meta.fallbackStroke)
        return `
          <div class="flex items-center justify-between gap-4 py-0.5">
            <span class="flex items-center gap-1.5 truncate">
              <span class="inline-block h-2 w-2 shrink-0 rounded-full" style="background:${color}"></span>
              <span class="${meta.primary ? "font-semibold" : ""}">${this.seriesLabel(meta.key)}</span>
            </span>
            <span class="tv-mono shrink-0 font-semibold">${formatKwh(point[meta.key])}</span>
          </div>
        `
      })
      .join("")

    const bal = point.balance
    const showBalance = kind === "comparison" && visibleMeta.length > 1 && typeof bal === "number"
    const balColor =
      showBalance ? (bal > 0 ? tipExportColor : bal < 0 ? tipImportColor : "inherit") : "inherit"
    const balTag = showBalance
      ? bal > 0
        ? ` (${this.i18n.surplus || "Surplus"})`
        : bal < 0
          ? ` (${this.i18n.deficit || "Deficit"})`
          : ""
      : ""

    const balanceRow = showBalance
      ? `
          <div class="mt-1 flex items-center justify-between gap-4 border-t border-white/10 pt-1">
            <span class="opacity-80">${this.i18n.balance || "Balance"}${balTag}</span>
            <span class="tv-mono shrink-0 font-semibold" style="color:${balColor}">${formatSignedKwh(bal)}</span>
          </div>
        `
      : ""

    this.tooltip.innerHTML = `
      <div class="tv-mono mb-1 border-b border-white/10 pb-1 text-[10px] opacity-75">${point.full_label || point.label || ""}</div>
      ${rows}
      ${balanceRow}
    `
    this.tooltip.classList.remove("hidden")

    const tipW = this.tooltip.offsetWidth || 200
    const rawLeft = cx + 14 + tipW > canvasWidth ? cx - tipW - 14 : cx + 14
    const left = Math.max(8, Math.min(Math.max(8, canvasWidth - tipW - 8), rawLeft))
    this.tooltip.style.left = `${left}px`
  },
}
