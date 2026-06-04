# dms-plugins

Personal collection of [DankMaterialShell](https://github.com/AvengeMedia/DankMaterialShell) plugins and shared QML libraries.

## Plugins

### [containerManager](./containerManager)

Multi-runtime container manager — monitor and control Docker **and** Podman containers from one DankBar pill (per-runtime icon + count). Inline CPU sparkline per container via `metricsHub`. Fork of [LuckShiba/DmsDockerManager](https://github.com/LuckShiba/DmsDockerManager).

### [miniGrafana](./miniGrafana)

Lightweight Grafana-style dashboard widget. Panels declared in `panels.json` (stat / list types, supports reduce funcs, byte humanisation, hot-reload on save) and rendered into a 2-column popout grid grouped by section. Consumes `metricsHub` so concurrent panels with identical queries share one fetcher.

### [serviceStatus](./serviceStatus)

Unified SaaS status widget for Statuspage-style pages such as Claude, GitHub, and OpenAI. Polls each source's `api/v2/summary.json`, aggregates the worst severity into one DankBar pill, and expands into affected components plus active incidents.

### [powerControl](./powerControl)

DankBar pill showing live charge / discharge wattage; popout exposes AMD APU TDP control (STAPM / Slow PPT / Fast PPT) on hosts where `power-ctl` reports support. The AMD ALIB reference backend ships under [powerControl/backend/](./powerControl/backend/) as a pacman package (`cd powerControl/backend && makepkg -si`; remove with `pacman -R power-ctl`). The plugin only speaks one CLI contract, so other power backends (Intel RAPL, ryzenadj, …) drop in without QML changes.

### [metricsHub](./metricsHub)

VictoriaMetrics query bus for DMS plugins. Other plugins post `request:<id>` / `subscribe:<id>` via `PluginService.setGlobalVar` and receive `response:<id>` / `data:<id>` back. Deduplicates concurrent queries so N subscribers to the same series share one HTTP poll loop.

### [metricsHubProbe](./metricsHubProbe)

PoC consumer that exercises the full `metricsHub` bus (one-shot and streaming paths). Kept disabled by default; enable for end-to-end smoke-testing the wire protocol.

## Libraries

### [metrics-client-kit](./metrics-client-kit)

Vendorable QML helpers for `metricsHub` consumers — `MetricsClient` (request/subscribe wrapper), `Sparkline` (Canvas line chart), `Format` (bytes / percent / rate). Copy or `git subtree` into your plugin under `lib/`.

## Install

Each plugin subdirectory is a self-contained DMS plugin. Drop a symlink into your DMS plugins dir:

```sh
ln -s "$(pwd)/containerManager"  ~/.config/DankMaterialShell/plugins/containerManager
ln -s "$(pwd)/serviceStatus"     ~/.config/DankMaterialShell/plugins/serviceStatus
ln -s "$(pwd)/metricsHub"        ~/.config/DankMaterialShell/plugins/metricsHub
```

Then enable from DMS Settings → Plugins. `metricsHub` is a `launcher`-type plugin with no UI of its own — it just needs to be enabled to listen on the bus.

Plugins that want to use the metrics bus should `lib/metrics-client-kit -> ../../metrics-client-kit` (symlink) or copy the directory in.
