# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Users

Electrical engineers, facility managers, and energy technicians monitoring single- and three-phase power meters at a daylight engineering workstation or facility monitor (with dark mode support matching system preference).

## Product Purpose

Trivoltex ingests real-time electrical telemetry from heterogeneous energy meters and gives operators immediate visibility into net active power flow (import vs. export), cumulative energy consumption and generation, power quality (power factor, grid frequency, thermal health), three-phase load balance, historical trends, and on-demand engineering diagnostic registers.

## Positioning

Strictly data-driven and hardware-agnostic telemetry: the interface never branches on device model names or hardware profiles. Every KPI, phase row, chart series, and diagnostic register group adapts dynamically from whichever of the 41 typed nullable columns are present on the active `Reading` record.

## Operating Context

- Web application built with Elixir, Phoenix 1.8, LiveView 1.2, Ecto/PostgreSQL, and Tailwind CSS v4.
- Devices are registered under `/devices` (`id`, `ref`, `name`, `description`) and push JSON payloads to `POST /api/v1/readings`.
- Live telemetry streams over `Phoenix.PubSub` topic `"readings:new"`.
- Fleet size starts small (2 devices) but must scale cleanly to hundreds of devices without layout breakage.
- Selected device and history window persist in URL query parameters (`?device_id=...&window=...`) for bookmarking and reconnect resilience.

## Capabilities and Constraints

- 41 nullable float electrical metrics on `readings`: active power (`pa..pt`), reactive power (`qa..qt`), apparent power (`sa..st`), RMS voltage (`uarms..ucrms`), RMS current (`iarms..itrms`), power factor (`pfa..pft`), phase angles (`pga..pgc`), grid frequency (`freq`), active/reactive cumulative energy (`epa..eqt`), line-to-line angles (`yuaub..yubuc`), internal temperature (`tpsd`), and bidirectional energy totals (`ept_g`, `ept_c`).
- Primary route: `/` (`OverviewLive`), with real-time per-meter telemetry at `/telemetry` (`DashboardLive`) and `/devices` CRUD preserved and linked from the shared header navigation.
- Pure Tailwind CSS without DaisyUI component presets.
- Historical trend windows selectable across `15m`, `1h`, `6h`, and `24h`.
- Inactive phases (`nil` or RMS voltage `< 5.0V`) de-emphasized or collapsed; empty secondary diagnostic groups hidden automatically.
- Power factor `< 0.92` flagged visually.

## Product Principles

- Hardware-agnostic adaptation: null registers disappear or recede gracefully; present registers surface with exact engineering units.
- Zero horizontal jitter during live updates: tabular numerals (`tabular-nums`) and stable spatial slots everywhere.
- Progressive disclosure: high-signal operational metrics lead above the fold; low-frequency diagnostic registers stay one click away without cluttering the primary canvas.
- Scale-proof navigation: searchable, bounded device switching that handles 2 or 500 meters with identical ergonomics.
