# metrics-client-kit

Thin QML helpers for DMS plugins that consume the [metricsHub](../metricsHub) bus.

```
┌────────────── consumer plugin ───────────────┐
│                                              │
│   MetricsClient { id: metrics }              │
│   Sparkline    { values: …; color: … }       │
│   Format       { id: fmt }                   │
│                                              │
└──────────────────┬───────────────────────────┘
                   │  setGlobalVar / globalVarChanged
                   ▼
            ┌─────────────┐
            │ metricsHub  │ → VictoriaMetrics
            └─────────────┘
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
