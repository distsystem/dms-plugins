# AGENTS.md — miniGrafana

DMS widget plugin that renders Grafana-style panels backed by VictoriaMetrics. Consumes [`metricsHub`](../metricsHub) over the `PluginService.setGlobalVar` bus via the vendored `lib/metrics-client-kit` symlink.

## Architecture

```
plugin.json   →  type=widget, capabilities=["dankbar-widget"]
qmldir        →  module miniGrafana
MiniGrafana.qml  →  PluginComponent root, bar pill + popout + PanelCard
panels.example.json  →  shipped default fallback when ~/.config/.../panels.json absent
lib/metrics-client-kit -> ../../metrics-client-kit  (symlink)
```

`MiniGrafana.qml` carries the whole rendering pipeline:

- `FileView { watchChanges: true }` watches `$XDG_CONFIG_HOME/DankMaterialShell/plugins/miniGrafana/panels.json`. On load failure it falls back to the plugin-local `panels.example.json` via a second `FileView`. Both end up calling `_applyText(text())` which `JSON.parse`s into the `dashboard` property.
- `dashboard.sections[].panels[]` is fed to a `Repeater` inside the popout, each panel rendered as a `PanelCard`.
- Each `PanelCard` owns its own subscription: `Component.onCompleted` subscribes through `MetricsClient`, `Component.onDestruction` unsubscribes. Since `metricsHub` deduplicates by `(query, window, step)`, multiple panels with the same query share one upstream fetcher.
- `instant: true` panels (e.g. `topk` for list panels) use one-shot `query` instead of streaming `query_range` — `topk` is not meaningful as a streaming query because the membership changes per scrape.

## Design decisions

**Why not GridLayout.** The popout uses plain `Grid { columns: 2 }` + a manual `(parent.width - spacingM) / 2` cardWidth. `GridLayout` (QtQuick.Layouts) would auto-distribute but its sizing semantics fight with `Repeater` model changes during hot-reload. Hand-sized `Grid` mirrors how `DankDash/OverviewTab` and `WeatherTab` do it.

**Why hardcode the schema (no auto-discovery).** Grafana's full dashboard JSON includes `transformations`, `overrides`, `fieldConfig.defaults.*`, `gridPos`, `datasource` refs — all of it carries weight for the Grafana editor's UI round-trip but is dead weight for a static popout. The schema in `panels.json` keeps only the seven fields actually rendered.

**Why two FileView instances.** The user-config FileView fires `onLoadFailed` when the file is missing on disk (very common at first install). The fallback FileView is its own `id: _examplePanels` so the primary one can stay armed for `watchChanges` on the user file — that way creating the user file later picks up live without a restart.

**Why `Quickshell.env("XDG_CONFIG_HOME")` and not `StandardPaths`.** `StandardPaths` requires `import Qt.labs.platform` which is unavailable here without extra imports — `Quickshell.env` is already pulled in via `import Quickshell`.

## Conventions inherited from the broader plugin ecosystem

- `console.log` is silenced (`QT_LOGGING_RULES=*.debug=false` on DMS); use `console.info` / `console.warn` / `console.error`. (See `metricsHub/AGENTS.md`-equivalent body in its commit.)
- `widget` type plugins are lazily instantiated by DMS when the dankbar mounts their pill — adding the widget to `~/.config/DankMaterialShell/settings.json` `dankBar.widgets[]` is what triggers `Component.onCompleted`. Hot-reload of the QML works; manifest changes (`plugin.json`) still require `dms restart`.

## Adding a new panel type

Two places to touch:

1. `PanelCard` in `MiniGrafana.qml`: branch on `panel.type` for the visual layout (right now `list` is a special-case `Repeater` of rows; `stat` is the default with sparkline + big number).
2. `panels.example.json`: add a sample entry so the schema is discoverable.

If the new type needs a different fetch (e.g. heatmap → multi-series `query_range`), update `_resubscribe()` to pass appropriate params and add a consume function alongside `_consumeStream` / `_consumeInstant`.

## Things that look odd but are intentional

- The `panels.example.json` fallback is not a deep copy — it's read live from disk too. If a user wants to revert from a broken `panels.json`, deleting the user file is enough; the example reloads automatically.
- `list` rows show the proportional bar as a 2px underline below the row, not as an overlay behind the label. The overlay variant collided with the label `StyledText`; the underline keeps the visual comparison without fighting text.
- `Running` panel (count) renders a placeholder sparkline dash because the underlying `count()` series collapses to one point per scrape; this is correct behaviour, not a bug.
- Docker per-container CPU/mem is intentionally not in the example. Docker daemon metrics on `:9323` (via `dotfiles/system/docker/daemon.json` + `containers/systemd/observability/scrape.yaml`) only expose daemon-level `engine_daemon_container_states_containers{state}` — `Docker Running` panel uses that. Adding per-container would require system-scope cAdvisor (deliberately not done).
