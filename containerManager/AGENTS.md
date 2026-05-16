# AGENTS.md — containerManager

Fork of [LuckShiba/DmsDockerManager](https://github.com/LuckShiba/DmsDockerManager). Upstream is added as `upstream` remote; the local `main` is a squash import, so cherry-pick from upstream is unavailable — port content manually when syncing.

## Architecture

```
plugin.json   ──→  PluginComponent loaded by DMS host
DockerWidget.qml   bar pill(s), popout list, keyboard nav, action menus
DockerService.qml  singleton: runtime probing, events stream, container/compose state, action dispatch
DockerSettings.qml declarative PluginSettings — keys: dockerBinary, debounceDelay, shellPath, showPorts, autoScrollOnExpand
qmldir             singleton DockerService 1.0
```

Service publishes four globals via `PluginService.setGlobalVar(pluginId, …)`: `dockerAvailable`, `containers`, `runningContainers`, `composeProjects`, `runtimes`. Widget subscribes via `PluginGlobalVar`.

## Design decisions

**Multi-runtime is a strict superset of upstream.** `dockerBinary` is split on `,` into `runtimes` (a computed property). Per-runtime state lives in three dicts (`runtimeAvailable`, `runtimeContainers`, `containerRuntime`), and `publishMerged()` aggregates them into the four globals. Compose project keys are `${runtime}:${project}` so same-named projects on docker+podman don't collide.

**Terminals go through `xdg-terminal-exec`, never a hard-coded command.** `runInTerminal(argv, cwd?)` is the single entry point; `openLogs`, `openExec`, and `compose logs` all use it. Reasoning: terminal `-e` semantics diverge per-terminal (gnome-terminal treats it as a shell string, foot/kitty silently drop it), so the freedesktop-blessed launcher is the only portable surface. Missing launcher → ToastService error, no fake fallback. User configures the chosen terminal in DMS Settings → Default Apps or `~/.config/xdg-terminals.list`.

**Detached actions are wrapped in `systemd-run --user --scope`** when available, so the resulting process is parented by a transient unit and survives DMS restarts. Routed through `runDetached(argv, {systemdRun, workingDirectory})`. The shell never sees the argv — `Quickshell.execDetached` takes a list, and `workingDirectory` is passed via the exec context dict, not `cd && …`.

**No `sh -c "$(… ls -aq)"` form** for container inspection. `fetchContainersFor(rt)` does two passes: `<rt> container ls -aq` to collect ids, then `<rt> container inspect id1 id2 …`. Avoids both command substitution and the "set -e on empty arg" failure mode.

**Events stream multiplexing** is the one place `sh -c` remains. With multiple runtimes we run `rt1 events & rt2 events & wait` because Quickshell `Process` doesn't compose well with `Repeater`/`Instantiator` for stream consumers. Runtime names are sanitised by `split(",").map(trim).filter(length)`, so injection isn't reachable.

**Keyboard navigation reads `ActionButton.enabled` directly** from `currentActionsList` instead of re-deriving enablement state from container/project data in a parallel switch. Single source of truth.

## Working with the upstream remote

```sh
git remote -v                                  # upstream → LuckShiba/DmsDockerManager
git fetch upstream --tags
git log --oneline upstream/main                # see what's new
```

Upstream layout differs: it lives at the repo root, our fork lives inside `containerManager/`. Diff specific files:

```sh
git show upstream/main:DockerService.qml | diff - DockerService.qml
```

When syncing improvements, port by hand — don't try to merge or cherry-pick across the squash boundary.

## Things that look odd but are intentional

- `terminalApp` setting key was removed. Old user data with that key is silently ignored.
- `groupByCompose` is persisted via `pluginService.savePluginData` directly from the widget, not declared in `DockerSettings.qml`. It's runtime UI state with no dedicated control, only the in-popout toggle.
- `RuntimePill` uses Nerd Font Devicons glyphs (`U+E7B0` docker, `U+E866` podman) hardcoded as text. If you add a new runtime binary that contains neither "podman" nor "docker" in its name, it'll fall back to the docker glyph.
