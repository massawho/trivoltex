# Surface Brief: Real-Time Telemetry Dashboard (`/`)

- **Target:** `lib/trivoltex_web/live/dashboard_live.ex` (`DashboardLive`, routed at `/`)
- **Mode:** Operate
- **Audience & Task:** Facility and electrical engineers monitoring real-time meter telemetry, diagnosing phase imbalance or low power factor (`< 0.92`), tracking import/export power flow, and inspecting optional diagnostic registers on demand.
- **Constraints:** Pure Tailwind CSS (no DaisyUI); strictly data-driven from non-nil `Reading` fields; system-default light/dark theme with manual toggle; `?device_id` + `?window` URL state; PubSub `"readings:new"` real-time streaming; `phx-hook` + `phx-update="ignore"` chart append without reset.

## Direction contract

- **THESIS:** An engineering-grade hairline-ruled substation ledger where live three-phase electrical state, bidirectional power flow, and synchronized time-series charts read as one coherent precision instrument—refusing the generic SaaS grid of identical icon-and-number KPI cards.
- **OWN-WORLD:** Crisp cool-chalk daylight ground (`#f3f5f8`) and deep slate-graphite night console (`#0c1118`) anchored by a committed deep-slate top navigation rail (`#0f1722`), hairline architectural borders (`1px`), tabular monospace engineering readouts, and IEC-inspired high-contrast phase coding (Phase A vermilion, Phase B amber-ochre, Phase C cobalt-teal) plus semantic import (cobalt) and export (emerald) flow accents.
- **STORY:** Within two seconds the operator confirms which meter is selected, whether the stream is live, whether the site is importing or exporting power, whether power factor is healthy (`>= 0.92`) or flagged, how load balances across active phases, and how power and voltage have trended; with one click they switch meters across hundreds of devices, change the time window (`15m`/`1h`/`6h`/`24h`), or unfold populated engineering registers.
- **FIRST VIEWPORT:** Top navigation rail (`Trivoltex` brand mark, `Telemetry` / `Devices` links, system/light/dark switcher); directly beneath sits the sticky telemetry control bar (searchable device combobox with `ref` & live pulse, window selector `15m|1h|6h|24h`, last-reading timestamp); below opens an asymmetric 12-column operational ledger—primary headline power/energy/grid-health band across the top, dual synchronized Canvas time-series charts (Net/Phase Active Power & Per-Phase RMS Voltage) at primary focus, followed by the adaptive Per-Phase Balance Matrix with proportional load-share bar and collapsed inactive phases, and the on-demand collapsible Engineering Registers bar below.
- **FORM:** Code-led Operate surface (Swiss Technical Metrology / Substation Ledger); seed: none (unavailable) — launcher CLI unavailable in session, resolved directly with user answers for route, ambient scene, and time-window scope.
- **FINISH:** unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
