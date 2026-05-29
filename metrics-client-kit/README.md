# metrics-client-kit

Thin QML helpers for DMS plugins that read metrics over two paths: the **grafana
path** (time series from VictoriaMetrics via [metricsHub](../metricsHub) — history,
trends, aggregation) and the **top path** (live machine stats off the DMS
`DgopService` singleton — ~3s fresh, no scrape/query/rate lag).

```
┌──────────────── consumer plugin ─────────────────┐
│  MetricsClient { id: metrics }   ──  grafana path │
│  DgopClient    { id: dgop }      ──  top path     │
│  Sparkline { values }   ·   Format { id: fmt }    │
└────────┬─────────────────────────────┬────────────┘
         │ setGlobalVar bus             │ addRef + bind
         ▼                              ▼
   ┌─────────────┐                ┌──────────────┐
   │ metricsHub  │ ──► VM         │ DgopService  │ ──► dgop
   └─────────────┘                └──────────────┘
    history · ~30s                  live · ~3s
```

## Vendoring

Two options.

**Copy-in** (simplest): copy this whole directory into your plugin as `lib/metrics-client-kit/`. Reference with a relative directory import:

```qml
import "lib/metrics-client-kit" as MK
```

**Git subtree** (tracks upstream): from your plugin repo root,

```sh
git subtree add --prefix=lib/metrics-client-kit \
    https://github.com/distsystem/dms-plugins.git main --squash
```

then periodically `git subtree pull`.

## API

### `MetricsClient`

```qml
import "lib/metrics-client-kit" as MK

MK.MetricsClient {
    id: metrics
    requester: "myPlugin"   // set to your plugin id; used as id prefix
}

// One-shot
metrics.query({ type: "query", query: "up" }, function(ok, error, data) {
    if (!ok) console.warn("query failed:", error);
    else     console.info("series:", data.data.result.length);
});

// Streaming
const token = metrics.subscribe({
    query: 'rate(podman_container_cpu_seconds_total[1m])',
    window: 300,    // seconds of history
    step:   "30s"   // fetch / refresh interval
}, function(payload) {
    // payload.series = [{labels:{…}, values:[[t,v], …]}, …]
});
metrics.unsubscribe(token);
```

### `DgopClient`

Live local stats off the DMS `DgopService` singleton — the "top" path. API-compatible with `MetricsClient`, so consumers reduce/render the identical payload shape.

```qml
MK.DgopClient { id: dgop }

const token = dgop.subscribe({ metric: "cpu", field: "total" }, function(payload) {
    // payload.series = [{ labels:{}, values:[[ts, value]] }]  — single live point
});
dgop.unsubscribe(token);
```

`metric` selects the DgopService module kept sampled; `field` selects the scalar:

| `metric`  | `field`                                                                  |
|-----------|--------------------------------------------------------------------------|
| `cpu`     | `total` (default) · `temperature` · `frequency`                          |
| `memory`  | `used` (default, %) · `usedMB` · `usedBytes` · `totalMB` · `totalBytes` · `swapUsedKB` |

DgopService is ref-counted: `subscribe` calls `addRef`, `unsubscribe` calls `removeRef`, and it only samples while something is subscribed. Requires `dgop` on `PATH`; when absent, `subscribe` emits `error: "dgop unavailable"` so the consumer can fall back to the VM path.

### `Sparkline`

```qml
MK.Sparkline {
    width: 60; height: 16
    values: payload.series.length ? payload.series[0].values : []
    color: Theme.primary
}
```

Auto-fits min/max. Empty / <2 points renders a faint dash placeholder.

### `Format`

```qml
MK.Format { id: fmt }
StyledText { text: fmt.bytes(rss) }              // 412M
StyledText { text: fmt.percent(usage / total) }  // 23.5%
StyledText { text: fmt.rate(reqsPerSec, "/s") }  // 4.32/s
```

## Conventions

- The `requester` field on `MetricsClient` is mandatory for traceability — `metricsHub` logs it on errors.
- Always `unsubscribe` when a delegate item is destroyed; the kit does not auto-clean. ListView delegate recycling means a forgotten subscription quietly leaves a Timer ticking on the Hub.
- `console.log` is dropped (DMS sets `QT_LOGGING_RULES=*.debug=false`). Use `console.info` / `console.warn` / `console.error`.
- Pick the path by question, not by metric: live "what is it right now" (CPU/mem gauges, dankbar pills) wants `DgopClient`; "how did it move / aggregate across targets / over time" wants `MetricsClient`. Sub-second realtime is neither path's job — drill down to `btop`.
