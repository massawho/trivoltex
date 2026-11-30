---
name: Trivoltex
description: Swiss technical metrology design system for real-time three-phase electrical telemetry monitoring.
colors:
  cobalt-import: "#1d4ed8"
  cobalt-import-hover: "#1e40af"
  cobalt-import-soft: "#eff6ff"
  emerald-export: "#047857"
  emerald-export-soft: "#ecfdf5"
  amber-warning: "#b45309"
  amber-warning-soft: "#fffbeb"
  crimson-fault: "#be123c"
  phase-a-vermilion: "#d94e2a"
  phase-b-ochre: "#b7791f"
  phase-c-teal: "#0f766e"
  rail-obsidian: "#101824"
  rail-border: "#202d40"
  rail-ink: "#f1f5f9"
  chalk-canvas: "#f3f5f8"
  paper-surface: "#ffffff"
  mist-subtle: "#ebeef3"
  hairline-border: "#d5dce6"
  ink-primary: "#0f1722"
  ink-secondary: "#3f4f63"
  ink-muted: "#5c6d82"
  console-canvas-dark: "#0b1017"
  console-surface-dark: "#121923"
  console-subtle-dark: "#182230"
  console-border-dark: "#243144"
  console-ink-dark: "#eef3f9"
typography:
  headline:
    fontFamily: "Inter, ui-sans-serif, system-ui, sans-serif"
    fontSize: "1.25rem"
    fontWeight: 600
    lineHeight: 1.3
    letterSpacing: "-0.02em"
  title:
    fontFamily: "Inter, ui-sans-serif, system-ui, sans-serif"
    fontSize: "0.875rem"
    fontWeight: 600
    lineHeight: 1.4
    letterSpacing: "-0.01em"
  body:
    fontFamily: "Inter, ui-sans-serif, system-ui, sans-serif"
    fontSize: "0.875rem"
    fontWeight: 400
    lineHeight: 1.5
  label:
    fontFamily: "Inter, ui-sans-serif, system-ui, sans-serif"
    fontSize: "0.75rem"
    fontWeight: 600
    lineHeight: 1.35
    letterSpacing: "0.04em"
  telemetry-hero:
    fontFamily: "JetBrains Mono, ui-monospace, monospace"
    fontSize: "2.75rem"
    fontWeight: 600
    lineHeight: 1
    letterSpacing: "-0.03em"
  telemetry-register:
    fontFamily: "JetBrains Mono, ui-monospace, monospace"
    fontSize: "0.875rem"
    fontWeight: 600
    lineHeight: 1.4
rounded:
  xs: "4px"
  sm: "6px"
  md: "8px"
  pill: "9999px"
spacing:
  xs: "4px"
  sm: "8px"
  md: "16px"
  lg: "20px"
  xl: "24px"
components:
  nav-rail:
    backgroundColor: "{colors.rail-obsidian}"
    textColor: "{colors.rail-ink}"
    height: "56px"
    padding: "0 24px"
  button-primary:
    backgroundColor: "{colors.cobalt-import}"
    textColor: "{colors.paper-surface}"
    rounded: "{rounded.sm}"
    padding: "8px 14px"
  button-primary-hover:
    backgroundColor: "{colors.cobalt-import-hover}"
  button-secondary:
    backgroundColor: "{colors.paper-surface}"
    textColor: "{colors.ink-primary}"
    rounded: "{rounded.sm}"
    padding: "8px 14px"
  ledger-panel:
    backgroundColor: "{colors.paper-surface}"
    textColor: "{colors.ink-primary}"
    rounded: "{rounded.md}"
    padding: "20px"
  flow-badge-import:
    backgroundColor: "{colors.cobalt-import-soft}"
    textColor: "{colors.cobalt-import}"
    rounded: "{rounded.xs}"
    padding: "2px 8px"
  flow-badge-export:
    backgroundColor: "{colors.emerald-export-soft}"
    textColor: "{colors.emerald-export}"
    rounded: "{rounded.xs}"
    padding: "2px 8px"
  warning-badge:
    backgroundColor: "{colors.amber-warning-soft}"
    textColor: "{colors.amber-warning}"
    rounded: "{rounded.xs}"
    padding: "2px 6px"
---

# Design System: Trivoltex

## Overview

**Creative North Star: "Swiss Technical Metrology"**

Trivoltex is an Operate-mode electrical telemetry system designed to read like a precision substation instrument ledger rather than a generic SaaS dashboard. Every surface commits to hairline architectural structure, calm neutral grounds, and unambiguous IEC-inspired electrical coding so facility engineers can assess net power direction, power quality, and three-phase balance in under two seconds.

The interface supports both a crisp cool-chalk daylight workstation theme and a deep slate-graphite night console theme, defaulting to the user's system preference with instant manual switching (`System`, `Light`, `Dark`). All UI chrome is written in pure Tailwind CSS v4 driven by CSS custom properties (`--tv-*`) with zero DaisyUI presets.

**Key Characteristics:**
- Hardware-agnostic data-driven density: every KPI, table column, chart series, and diagnostic register group adapts solely to non-nil `Reading` columns.
- Committed dark slate top navigation rail anchoring both light and dark modes.
- Self-hosted variable `Inter` and `JetBrains Mono` with strict `tabular-nums lining-nums` so real-time PubSub updates never shift horizontally.
- Flat hairline-ruled panels separated by 1px borders rather than drop-shadowed nested cards.

## Colors

A restrained cool-neutral canvas and dark slate navigation rail give complete semantic clarity to directional power flow, electrical phases, and power-quality thresholds.

### Primary
- **Cobalt Import (`cobalt-import`)**: Net importing active power (`pt >= 0`), primary action buttons, active switcher selection, and keyboard focus rings.
- **Emerald Export (`emerald-export`)**: Net exporting active power (`pt < 0`), generated energy (`ept_g`), nominal power factor (`pft >= 0.92`), and live stream heartbeats.

### Secondary
- **Phase A Vermilion (`phase-a-vermilion`)**: Phase A (`L1`) waveform lines, phase indicator dots, and load-share bar segments.
- **Phase B Ochre (`phase-b-ochre`)**: Phase B (`L2`) waveform lines, phase indicator dots, and load-share bar segments.
- **Phase C Teal (`phase-c-teal`)**: Phase C (`L3`) waveform lines, phase indicator dots, and load-share bar segments.

### Tertiary
- **Amber Warning (`amber-warning`)**: Low power factor threshold alerts (`|pf| < 0.92`) on both system `pft` and per-phase `pfa..pfc`.
- **Crimson Fault (`crimson-fault`)**: Form validation errors and connection-loss flash alerts.

### Neutral
- **Rail Obsidian (`rail-obsidian`)**: Committed top navigation shell in both light and dark modes (`#101824` light / `#080c12` dark).
- **Chalk Canvas (`chalk-canvas`) / Console Canvas Dark (`console-canvas-dark`)**: Primary page ground (`#f3f5f8` light / `#0b1017` dark).
- **Paper Surface (`paper-surface`) / Console Surface Dark (`console-surface-dark`)**: Primary operational panels and tables (`#ffffff` light / `#121923` dark).
- **Mist Subtle (`mist-subtle`) / Console Subtle Dark (`console-subtle-dark`)**: Table headers, segmented controls, inactive channel bars, and hover fills (`#ebeef3` light / `#182230` dark).
- **Hairline Border (`hairline-border`) / Console Border Dark (`console-border-dark`)**: 1px structural dividers (`#d5dce6` light / `#243144` dark).
- **Ink Primary / Secondary / Muted**: Three-step neutral text ramp maintaining ≥4.5:1 contrast across surfaces.

### Named Rules
**The Semantic Color Discipline Rule.** Saturated hues appear only when encoding electrical meaning (phase identity, import/export direction, live status, or `< 0.92` power factor warning), never as decorative panel accents.

## Typography

**Display & UI Font:** Self-hosted variable `Inter` (`/fonts/inter-latin-wght-normal.woff2`, weights 100–900) with `ui-sans-serif, system-ui, sans-serif` fallback.
**Measurement & Register Font:** Self-hosted variable `JetBrains Mono` (`/fonts/jetbrains-mono-latin-wght-normal.woff2`, weights 100–800) with `ui-monospace, monospace` fallback.

**Character:** Clinical, crisp Swiss grotesque for headings and controls paired with tabular geometric monospace strictly for live electrical measurements, units, register codes, timestamps, and meter references.

### Hierarchy
- **Telemetry Hero** (600, `2.75rem`, line-height `1`, tracking `-0.03em`): Primary net active power (`pt`) value in JetBrains Mono with `tabular-nums`.
- **Headline** (600, `1.25rem`, line-height `1.3`, tracking `-0.02em`): Page-level titles on `/devices` views.
- **Title** (600, `0.875rem`, line-height `1.4`): Section headings (`Net Active Power`, `Energy Totals`, `Grid Health`, `Active Power Trend`, `RMS Voltage Trend`, `Per-Phase Balance`, `Engineering Registers`).
- **Body** (400, `0.875rem`, line-height `1.5`): Operational descriptions, empty states, and device lists.
- **Label** (600, `0.75rem`, line-height `1.35`, tracking `0.04em`, uppercase): Table column headers and secondary register group headings.
- **Telemetry Register** (600, `0.875rem`, line-height `1.4`): All numeric measurements, units, and register codes (`pt`, `pft`, `uarms`, `ept_c`).

### Named Rules
**The Zero-Jitter Tabular Rule.** Every numeric measurement, chart axis tick, timestamp, and register counter uses `font-variant-numeric: tabular-nums lining-nums` (`.tv-mono` / `.tv-tabular`) so live PubSub ticks never shift horizontal alignment.
**The No-Eyebrow Heading Rule.** Section headings stand on their own weight without uppercase kicker/eyebrow labels stacked above them.

## Layout

- **Max container width:** `1440px` (`wide={true}`) on the telemetry dashboard; `1024px` (`max-w-5xl`) on `/devices` CRUD views.
- **Top architecture:** Sticky `56px` dark navigation rail (`z-40`), followed on `md+` viewports by a sticky telemetry control bar (`top-16 z-30`) holding the searchable device switcher, time-window selector (`15m | 1h | 6h | 24h`), and `LIVE` heartbeat timestamp.
- **Primary Operational Ledger:** Asymmetric 12-column hairline-divided surface (`5` Net Active Power / `4` Energy Totals / `3` Grid Health) stacking cleanly to a single column below `lg` (`1024px`).
- **Time-Series Canvas Grid:** 2-column equal split (`lg:grid-cols-2`, `20px` gap) pairing Active Power Trend and RMS Voltage Trend charts (`228px` canvas plot height).
- **Spacing Rhythm:** `20px` vertical spacing (`space-y-5`) between major ledger bands; `20px` internal panel padding (`p-5`) on desktop (`p-4` on mobile).

## Elevation & Depth

Surfaces are flat by default and establish structure through `1px` hairline borders (`--tv-border`) and subtle tonal fills (`--tv-surface` over `--tv-canvas`). Ambient shadows are reserved strictly for floating top-layer overlays (the searchable Device Switcher dialog, Canvas hover tooltips, and transient flash notices).

### Named Rules
**The Flat-By-Default Rule.** Operational panels, tables, and disclosure strips never combine borders with heavy drop shadows; elevation shadows appear exclusively on floating overlays (`shadow-2xl` on the device switcher dialog, `shadow-lg` on tooltips and flash alerts).

## Shapes

- **Panels & tables:** Gently squared corners (`8px` radius) with `1px` full perimeter borders.
- **Interactive controls & inputs:** Crisp tool corners (`6px` radius) for buttons, search inputs, and segmented controls.
- **Status & register badges:** Tight precision chips (`4px` radius) for flow badges (`Importing`/`Exporting`), `< 0.92` PF warnings, and register tags.
- **Indicator dots & load bars:** Fully rounded (`9999px`) for phase swatches, live heartbeat dots, and the proportional phase load-share bar.

## Components

### Navigation Rail
Committed dark-slate `56px` sticky bar carrying the dual-sine-wave Trivoltex brand emblem, `Overview` (`/`), `Telemetry` (`/telemetry`), and `Devices` (`/devices`) links, the PT-BR/EN locale switcher, and a 3-way `System / Light / Dark` theme segmented toggle. Below `640px`, the wordmark text and link icons hide and controls compact to preserve clear horizontal breathing room at `390px`.

### Combined Daily Overview (`/`)
Wiring-agnostic multi-meter daily ledger comparing all active meters over one local calendar day (`00:00`–`23:59`, timezone-accurate via `OverviewTimezone` hook with `America/Sao_Paulo` fallback):
- **Date & Live Control Bar:** Sticky bar with `Prev` / `<input type="date">` / `Next` stepper, quick `Today` button synced to `?date=YYYY-MM-DD`, active meter count, timezone chip, and `LIVE` (debounced PubSub `"readings:new"`) vs. `HISTORICAL` indicator.
- **Daily Summary Strip:** Per-meter flat hairline cards—never summing or subtracting across meters—showing `Exported Today` (`Δ ept_g`, emerald), `Imported Today` (`Δ ept_c`, amber), `Net Grid Balance` (`|Δ ept_g − Δ ept_c|` with `Net Export` / `Net Import` badge), and unidirectional `<device.name> Today` (`Δ ept`) using scalable load-meter accent tokens (`--tv-meter-0` through `--tv-meter-5`: Sky, Indigo, Violet, Cyan, Fuchsia, Rose).
- **Daily Power Distribution (`DailyPowerChart`) & Hourly Energy Distribution (`HourlyEnergyChart`):** Paired HiDPI Canvas hooks (`phx-update="ignore"`) with synchronized cross-chart hour hover highlights, interactive per-series legend toggles, nice engineering Y-axis ticks passing cleanly through `0 W`, zero-crossed emerald/amber bidirectional shading, and side-by-side non-stacked hourly `kWh` counter-delta bars.

### Searchable Device Switcher
Trigger button showing active meter pulse dot (green when live, amber when paused), name, `ref` chip, and `/` keyboard shortcut hint. Clicking or pressing `/` or `Cmd/Ctrl+K` opens a centered top-layer dialog (`max-w-[480px]`, backdrop dim) backed by server-side `ilike` search and a bounded 50-item LiveView stream with `Load more` pagination.

### Interactive Stream Control (`LIVE` / `PAUSED`)
Clickable pill in the sticky telemetry control bar next to the browser-local last-reading timestamp (`LocalTime` hook). Clicking pauses real-time UI updates to inspect transient dips or phase imbalances, displays an amber `PAUSED` state with a `+N` buffered tick counter while backend ingestion continues, and reloads the latest telemetry immediately on resume.

### Synchronized Canvas Telemetry Charts
Zero-dependency HiDPI HTML5 Canvas charts wired via `phx-hook="TelemetryChart"` + `phx-update="ignore"`. Support live incremental appends (`telemetry:append`), full device/window swaps (`telemetry:series`), consistent inactive-phase suppression (`< 5.0 V` or `nil`) across all timeframes, time-proportional X-axis with dropout gap breaking, local timezone axis & tooltip formatting, inline latest values inside interactive legend pills, nominal voltage compliance bounds (`116/133 V` for ~127 V; `202/231 V` for ~220 V), synchronized cross-chart crosshair hover tooltips, and instant theme redraw via `MutationObserver`.

### Per-Phase Balance Matrix
Adaptive three-phase table displaying active channels (`u*rms >= 5.0 V`) alongside an integrated proportional Load Share bar and a subtle system `Total` footer row (`itrms`, `pt`, `qt`, `st`, `pft`, `100%`). Columns for Reactive (with explicit `+`/`-` sign), Apparent, and Power Factor appear only when present on active channels; inactive phases (`nil` or `< 5.0 V`) collapse into a quiet bottom strip with an on-demand `Inspect raw` toggle.

### Engineering Diagnostics Slide-Over Drawer
Triggered from the `Diagnostics` button (with active group-count badge) in the sticky control bar; hidden automatically when all diagnostic registers are `nil`. Opens a right-hand slide-over drawer (`max-w-[440px]`, dimmed backdrop, `X` and `Escape` close controls) rendering compact tabular label-value rows for populated groups (`Phase Angles`, `Line-to-Line Angles`, `Per-Phase Active Energy`, `Reactive Energy`).

## Do's and Don'ts

### Do:
- **Do** drive every visible metric, column, chart line, and diagnostic group exclusively from non-nil `Reading` fields and numeric thresholds (`< 5.0 V` inactive phase, `< 0.92` low PF, `>= 0` import vs `< 0` export).
- **Do** use `.tv-mono` (`JetBrains Mono` with `tabular-nums`) for all numeric telemetry values, register codes, timestamps, and meter references.
- **Do** theme browser surfaces (`::selection`, scrollbars, `caret-color`, `:focus-visible`) from `--tv-*` CSS tokens.
- **Do** keep `phx-hook="TelemetryChart"` elements paired with `phx-update="ignore"` and unique DOM IDs.

### Don't:
- **Don't** branch UI logic on device model names, external references, or assumed hardware profiles.
- **Don't** introduce DaisyUI component classes (`btn`, `card`, `table-zebra`, `alert`) or Tailwind `@apply` rules.
- **Don't** place uppercase eyebrow/kicker labels above section headings or nest bordered cards inside cards.
- **Don't** use one-sided colored border bars (`border-l-4`) on rounded containers; use full borders, subtle tints, or leading phase dots/badges.
