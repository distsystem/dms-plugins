# miniGrafana

Lightweight Grafana-style dashboard widget for DMS. Panels read over two paths: VictoriaMetrics via [`metricsHub`](../metricsHub) for history and trends, or the live local `DgopService` (realtime CPU/mem, ~3s) when a panel sets `"source": "dgop"`.

```
┌─── DankBar pill ───┐
│   📊                │   click
└──────┬──────────────┘
       ▼
┌────────────── popout (520 × 540) ──────────────┐
│ System                                          │
│ ┌─ CPU  3.2% ╱╲╱╲ ─┐ ┌─ Mem  23.5% ▂▄▆ ────┐  │
│ │ Disk  38.2%       │ │ Load1  1.63           │ │
│ │ Net Rx 229K/s     │ │ Net Tx 393K/s         │ │
│ └───────────────────┘ └───────────────────────┘ │
│                                                  │
│ Containers (podman)                              │
│ ┌─ Running 18 ──┐ ┌─ Total CPU 32mC ▂▄ ──────┐  │
│ │ Top CPU                                     │  │
│ │   systemd-victoriametri…   6mC              │  │
│ │   systemd-process…         5mC              │  │
│ │   …                                         │  │
│ └─────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────┘
```

## Requirements

- [`metricsHub`](../metricsHub) plugin enabled (provides the VictoriaMetrics query bus).
- VictoriaMetrics reachable at `http://vmetrics.localhost:1024` (default; configurable in `metricsHub`).

## Install

```sh
ln -s "$(pwd)/miniGrafana" ~/.config/DankMaterialShell/plugins/miniGrafana
```

Enable in DMS Settings → Plugins and add `miniGrafana` to your DankBar widget list.

## Configure

On first launch the plugin loads its own `panels.example.json` as a fallback. Copy it to your config dir and edit:

```sh
mkdir -p ~/.config/DankMaterialShell/plugins/miniGrafana
cp panels.example.json ~/.config/DankMaterialShell/plugins/miniGrafana/panels.json
```

Edits are picked up live — `FileView { watchChanges: true }` reloads on save.

## panels.json schema

```jsonc
{
    "window": 300,        // history depth in seconds (per-panel override allowed)
    "step":   "30s",      // sample interval (per-panel override allowed)
    "sections": [
        {
            "name": "System",
            "panels": [
                {
                    "type":       "stat",      // "stat" | "list"
                    "title":      "CPU",
                    "query":      "100 - (avg(rate(node_cpu_seconds_total{mode=\"idle\"}[1m])) * 100)",
                    "unit":       "%",
                    "decimals":   1,
                    "reduceFunc": "lastNotNull",  // last | lastNotNull | mean | max | min
                    "color":      "primary"       // primary | secondary | tertiary | error | warning
                },
                {
                    "type":   "stat",
                    "title":  "Net Rx",
                    "query":  "sum(rate(node_network_receive_bytes_total{device!~\"lo|br-.*|docker.*\"}[1m]))",
                    "format": "bytesPerSec",      // overrides unit: humanises to KB/s, MB/s, …
                    "reduceFunc": "lastNotNull"
                }
            ]
        },
        {
            "name": "Containers",
            "panels": [
                {
                    "type":       "list",
                    "title":      "Top CPU",
                    "query":      "topk(5, sum by (id) (rate(podman_container_cpu_seconds_total[1m])) * on(id) group_left(name) podman_container_info)",
                    "instant":    true,           // list panels use /api/v1/query, not query_range
                    "labelField": "name",         // which Prometheus label to use as row label
                    "limit":      5,
                    "unit":       "mC"
                }
            ]
        }
    ]
}
```

### Panel types

| `type`     | What it draws                                | Data source        |
|------------|----------------------------------------------|--------------------|
| `stat`     | Big reduced value + sparkline background     | `query_range` stream |
| `list`     | Top-N rows, label + value                    | `query` (instant)  |

### Data source (`source`)

Each gauge/stat panel reads from one of two backends:

| `source`         | Backend                          | Freshness | Identifies data with |
|------------------|----------------------------------|-----------|----------------------|
| (omitted) / `vm` | VictoriaMetrics via `metricsHub` | ~30s      | `query` (PromQL) + `window` + `step` |
| `dgop`           | local `DgopService`              | ~3s       | `metric` + `field` (no PromQL)       |

A `dgop` panel names what to read instead of a query — e.g. `"metric": "cpu", "field": "total"`. The same `unit` / `format` / `decimals` / `reduceFunc` / `max` / `color` apply; `window` / `step` are ignored. On gauges, `secondaryMetric` / `secondaryField` drive the secondary value the way `secondaryQuery` does on the VM path.

`metric` / `field` options: `cpu` → `total` · `temperature` · `frequency`; `memory` → `used` · `usedMB` · `usedBytes` · `totalMB` · `totalBytes` · `swapUsedKB`.

The shipped example puts the header CPU/Mem gauges on `dgop` (live) while keeping their "Plot in VMUI" action pointed at VM history — realtime up top, trend on drill-down. Needs `dgop` on `PATH`; if absent those gauges show `—`.

### Reduce functions (`reduceFunc`)

Used by `stat` panels to collapse the time series into a single displayed number.

| Name           | Behaviour                              |
|----------------|----------------------------------------|
| `last`         | Take the most recent sample            |
| `lastNotNull`  | Most recent finite sample (default)    |
| `mean`         | Arithmetic mean of finite samples      |
| `max` / `min`  | Range extreme                          |

### `format` shortcuts

| Value           | Effect                                          |
|-----------------|-------------------------------------------------|
| `"bytes"`       | Humanises with B/K/M/G/T suffix                 |
| `"bytesPerSec"` | Same plus `/s`                                  |
| (omitted)       | `value.toFixed(decimals) + unit` (raw display)  |

## Known blind spots

- **Per-docker-container CPU/mem is not visible.** `dockerd`'s own prometheus endpoint (see `dotfiles/system/docker/daemon.json` and `containers/systemd/observability/scrape.yaml`) gives us daemon-level totals — `engine_daemon_container_states_containers{state="running|paused|stopped"}` — but it does not break those down by container. cAdvisor running inside rootless podman cannot reach docker's `system.slice/docker-*.scope` cgroups either. Running a second, system-scope cAdvisor would close this gap; we chose not to.
- **Podman side is fully covered** via `podman_container_*` + `podman_container_info` join, so the `Top CPU (podman)` list and per-container drilldowns work for the 18 quadlet containers but only show podman.
- **Sparkline shows raw scale**, not Theme color-scaled by value — heavy traffic uses the same hue as idle.
- **List panel layout** uses a thin progress underline rather than an inline overlay bar — overlay collided with label text at popout density.
