// Shared interactive chart utilities for Trivoltex telemetry views:
// 1. Smart Solo-First Legend Tag Selection state machine
// 2. Datadog-style click-and-drag horizontal brush-to-zoom with live local timestamps,
//    micro-click guard (< 10px or < 30s), Escape cancel, and double-click reset.

export const MIN_BRUSH_PX = 10
export const MIN_BRUSH_SPAN_MS = 30_000

export function readCssVar(name, fallback) {
  const val = getComputedStyle(document.documentElement).getPropertyValue(name).trim()
  return val || fallback
}

export function pad2(n) {
  return String(n).padStart(2, "0")
}

export function formatLocalBrushStamp(ms, spanMs, timezone) {
  const d = new Date(ms)
  const opts = {
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }
  if (timezone) opts.timeZone = timezone
  if (spanMs < 3 * 3600 * 1000) {
    opts.second = "2-digit"
  }
  if (spanMs >= 18 * 3600 * 1000) {
    opts.month = "2-digit"
    opts.day = "2-digit"
  }

  try {
    const parts = new Intl.DateTimeFormat("en-GB", opts).formatToParts(d)
    const get = (t) => parts.find((p) => p.type === t)?.value || "00"
    const hh = get("hour") === "24" ? "00" : get("hour")
    const mm = get("minute")
    const ss = opts.second ? `:${get("second")}` : ""
    if (opts.month) {
      return `${get("day")}/${get("month")} ${hh}:${mm}${ss}`
    }
    return `${hh}:${mm}${ss}`
  } catch (_err) {
    const hh = pad2(d.getHours())
    const mm = pad2(d.getMinutes())
    const ss = spanMs < 3 * 3600 * 1000 ? `:${pad2(d.getSeconds())}` : ""
    if (spanMs >= 18 * 3600 * 1000) {
      return `${pad2(d.getDate())}/${pad2(d.getMonth() + 1)} ${hh}:${mm}${ss}`
    }
    return `${hh}:${mm}${ss}`
  }
}

export function formatShortDuration(spanMs) {
  const totalSec = Math.max(0, Math.round(spanMs / 1000))
  if (totalSec < 60) return `${totalSec}s`
  const totalMin = Math.floor(totalSec / 60)
  if (totalMin < 60) return `${totalMin}m`
  const hours = Math.floor(totalMin / 60)
  const remMin = totalMin % 60
  if (hours < 24) {
    return remMin > 0 ? `${hours}h ${remMin}m` : `${hours}h`
  }
  const days = Math.floor(hours / 24)
  const remHours = hours % 24
  return remHours > 0 ? `${days}d ${remHours}h` : `${days}d`
}

/**
 * Smart Solo-First Legend Tag Selection state machine.
 *
 * - Initialized to all tags selected (`customSelected === null`).
 * - Clicking `tag`:
 *   - If ALL tags are currently selected (`selected.size === allTags.length`):
 *     unselect everything except `tag` (`selected = Set([tag])`).
 *   - Otherwise (partial or empty selection):
 *     toggle `tag` normally (remove if present, add if absent).
 *     If toggling restores every tag in `allTags`, returns to all-selected mode.
 */
export class LegendSelection {
  constructor() {
    this.customSelected = null
  }

  reset() {
    this.customSelected = null
  }

  getSelectedSet(allTags) {
    if (this.customSelected === null) {
      return new Set(allTags)
    }
    const available = new Set(allTags)
    const next = new Set()
    for (const tag of this.customSelected) {
      if (available.has(tag)) next.add(tag)
    }
    if (this.customSelected.size > 0 && allTags.length > 0 && next.size === 0) {
      this.customSelected = null
      return new Set(allTags)
    }
    return next
  }

  isAllSelected(allTags) {
    if (allTags.length === 0) return true
    if (this.customSelected === null) return true
    return this.getSelectedSet(allTags).size === allTags.length
  }

  isSelected(tag, allTags) {
    if (this.customSelected === null) return true
    return this.getSelectedSet(allTags).has(tag)
  }

  clickTag(tag, allTags) {
    if (allTags.length === 0) return
    const selected = this.getSelectedSet(allTags)

    if (selected.size === allTags.length) {
      if (allTags.length === 1) {
        this.customSelected = new Set([tag])
      } else {
        this.customSelected = new Set([tag])
      }
      return
    }

    const next = new Set(selected)
    if (next.has(tag)) {
      next.delete(tag)
    } else {
      next.add(tag)
    }

    if (next.size === allTags.length) {
      this.customSelected = null
    } else {
      this.customSelected = next
    }
  }

  tooltipHint(allTags, i18n = {}) {
    if (this.isAllSelected(allTags) && allTags.length > 1) {
      return i18n.clickToIsolate || "Click to isolate"
    }
    return i18n.clickToToggle || "Click to toggle"
  }

  appendResetPillIfNeeded(container, allTags, i18n = {}, onReset) {
    if (allTags.length === 0 || this.isAllSelected(allTags)) return

    const resetBtn = document.createElement("button")
    resetBtn.type = "button"
    resetBtn.dataset.legendReset = "all"
    resetBtn.title = i18n.showAllSeries || "Show all series"
    resetBtn.className =
      "inline-flex cursor-pointer items-center gap-1 rounded border border-[var(--tv-accent)]/40 bg-[var(--tv-accent-soft)] px-2 py-0.5 text-[11px] font-semibold text-[var(--tv-accent-ink)] transition-colors duration-150 hover:border-[var(--tv-accent)]"
    resetBtn.textContent = i18n.allPill || "All"
    resetBtn.addEventListener("click", () => {
      this.reset()
      if (typeof onReset === "function") onReset()
    })
    container.appendChild(resetBtn)
  }
}

/**
 * Creates a reusable horizontal brush-to-zoom controller bound to a canvas element.
 *
 * `getGeom()` must return `{ padLeft, padTop, plotW, plotH, domainStartMs, domainEndMs }` or `null`.
 */
export function createBrushController({
  canvas,
  getGeom,
  getTimezone,
  onStateChange,
  onZoom,
  onReset,
}) {
  let brush = null

  function clampPlotX(clientX, geom) {
    const rect = canvas.getBoundingClientRect()
    const x = clientX - rect.left
    return Math.max(geom.padLeft, Math.min(geom.padLeft + geom.plotW, x))
  }

  function xToMs(x, geom) {
    const frac = (x - geom.padLeft) / Math.max(geom.plotW, 1)
    const span = Math.max(geom.domainEndMs - geom.domainStartMs, 1000)
    return Math.round(geom.domainStartMs + frac * span)
  }

  function cleanupWindowListeners() {
    window.removeEventListener("mousemove", handleWindowMove)
    window.removeEventListener("mouseup", handleWindowUp)
    window.removeEventListener("keydown", handleKeyDown)
  }

  function cancelBrush() {
    if (!brush) return
    brush = null
    cleanupWindowListeners()
    onStateChange()
  }

  function handleMouseDown(e) {
    if (e.button !== 0) return
    const geom = getGeom()
    if (!geom || geom.plotW <= 0) return

    const rect = canvas.getBoundingClientRect()
    const relX = e.clientX - rect.left
    const relY = e.clientY - rect.top
    if (
      relX < geom.padLeft ||
      relX > geom.padLeft + geom.plotW ||
      relY < geom.padTop ||
      relY > geom.padTop + geom.plotH
    ) {
      return
    }

    e.preventDefault()
    const startX = clampPlotX(e.clientX, geom)
    brush = { startX, currentX: startX }

    window.addEventListener("mousemove", handleWindowMove)
    window.addEventListener("mouseup", handleWindowUp)
    window.addEventListener("keydown", handleKeyDown)
    onStateChange()
  }

  function handleWindowMove(e) {
    if (!brush) return
    const geom = getGeom()
    if (!geom) return
    brush.currentX = clampPlotX(e.clientX, geom)
    onStateChange()
  }

  function handleWindowUp(e) {
    if (!brush) return
    const geom = getGeom()
    const finalX = geom ? clampPlotX(e.clientX, geom) : brush.currentX
    const x1 = Math.min(brush.startX, finalX)
    const x2 = Math.max(brush.startX, finalX)
    const dragWidth = x2 - x1

    brush = null
    cleanupWindowListeners()

    if (geom && dragWidth >= MIN_BRUSH_PX) {
      const fromMs = xToMs(x1, geom)
      const toMs = xToMs(x2, geom)
      if (toMs - fromMs >= MIN_BRUSH_SPAN_MS) {
        onStateChange()
        onZoom({
          from: new Date(fromMs).toISOString(),
          to: new Date(toMs).toISOString(),
        })
        return
      }
    }

    onStateChange()
  }

  function handleKeyDown(e) {
    if (e.key === "Escape" && brush) {
      e.preventDefault()
      cancelBrush()
    }
  }

  function handleDblClick(e) {
    e.preventDefault()
    cancelBrush()
    if (typeof onReset === "function") {
      onReset()
    }
  }

  canvas.addEventListener("mousedown", handleMouseDown)
  canvas.addEventListener("dblclick", handleDblClick)

  function draw(ctx, geom, canvasWidth) {
    if (!brush || !geom) return
    const x1 = Math.min(brush.startX, brush.currentX)
    const x2 = Math.max(brush.startX, brush.currentX)
    const w = x2 - x1
    if (w < 2) return

    const fromMs = xToMs(x1, geom)
    const toMs = xToMs(x2, geom)
    const spanMs = Math.max(0, toMs - fromMs)
    const valid = w >= MIN_BRUSH_PX && spanMs >= MIN_BRUSH_SPAN_MS

    const fillColor = readCssVar("--tv-chart-brush-fill", "rgba(29, 78, 216, 0.14)")
    const borderColor = readCssVar("--tv-chart-brush-border", "rgba(29, 78, 216, 0.72)")
    const tooltipBg = readCssVar("--tv-chart-tooltip-bg", "rgba(16, 24, 36, 0.96)")
    const tooltipInk = readCssVar("--tv-chart-tooltip-ink", "#f8fafc")
    const tooltipBorder = readCssVar("--tv-chart-tooltip-border", "#2a394e")
    const monoFont = readCssVar("--tv-font-mono", "ui-monospace, monospace")

    ctx.save()
    ctx.fillStyle = fillColor
    ctx.globalAlpha = valid ? 1 : 0.45
    ctx.fillRect(x1, geom.padTop, w, geom.plotH)

    ctx.strokeStyle = borderColor
    ctx.lineWidth = 1.25
    ctx.beginPath()
    ctx.moveTo(Math.round(x1) + 0.5, geom.padTop)
    ctx.lineTo(Math.round(x1) + 0.5, geom.padTop + geom.plotH)
    ctx.moveTo(Math.round(x2) + 0.5, geom.padTop)
    ctx.lineTo(Math.round(x2) + 0.5, geom.padTop + geom.plotH)
    ctx.stroke()

    if (w >= 6) {
      const tz = typeof getTimezone === "function" ? getTimezone() : undefined
      const domainSpan = Math.max(geom.domainEndMs - geom.domainStartMs, 1000)
      const startText = formatLocalBrushStamp(fromMs, domainSpan, tz)
      const endText = formatLocalBrushStamp(toMs, domainSpan, tz)
      const durText = formatShortDuration(spanMs)
      const label = `${startText} – ${endText} (${durText})`

      ctx.globalAlpha = 1
      ctx.font = `600 10px ${monoFont}`
      const textW = ctx.measureText(label).width
      const pillPadX = 7
      const pillW = textW + pillPadX * 2
      const pillH = 20
      const center = (x1 + x2) / 2
      const pillX = Math.max(
        geom.padLeft + 4,
        Math.min(canvasWidth - pillW - 6, center - pillW / 2)
      )
      const pillY = geom.padTop + 6

      ctx.fillStyle = tooltipBg
      ctx.strokeStyle = valid ? borderColor : tooltipBorder
      ctx.lineWidth = 1
      ctx.beginPath()
      ctx.roundRect(pillX, pillY, pillW, pillH, 4)
      ctx.fill()
      ctx.stroke()

      ctx.fillStyle = tooltipInk
      ctx.textAlign = "left"
      ctx.textBaseline = "middle"
      ctx.fillText(label, pillX + pillPadX, pillY + pillH / 2 + 0.5)
    }

    ctx.restore()
  }

  return {
    isDragging: () => brush !== null,
    cancel: cancelBrush,
    draw,
    destroy() {
      cancelBrush()
      canvas.removeEventListener("mousedown", handleMouseDown)
      canvas.removeEventListener("dblclick", handleDblClick)
    },
  }
}
