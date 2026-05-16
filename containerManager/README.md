# Container Manager

![Preview of the plugin](./assets/screenshot.png)

Docker / Podman container monitoring and management plugin for [DankMaterialShell](https://danklinux.com/).

Fork of [LuckShiba/DmsDockerManager](https://github.com/LuckShiba/DmsDockerManager) — adds parallel multi-runtime support and routes terminal launches through `xdg-terminal-exec`.

## Features

- Bar widget shows one pill per configured runtime, each with running container count
- Expandable popout listing all containers across all runtimes
- Docker Compose view groups containers by project (per-runtime, so same-named projects on docker+podman don't collide)
- Container management: start, stop, restart, pause, unpause
- Open interactive shell or follow logs in the user's default terminal
- Auto-refresh driven by `docker events` / `podman events`
- Keyboard navigation in the popout

## Requirements

- `docker` and/or `podman` binaries reachable from `$PATH`, with the calling user permitted to talk to the daemon (rootless podman works out of the box; for docker, add your user to the `docker` group)
- [`xdg-terminal-exec`](https://github.com/Vladimir-csp/xdg-terminal-exec) for opening shells and log streams. On Arch / CachyOS: `paru -S xdg-terminal-exec` (AUR). Configure the chosen terminal in DMS Settings → Default Apps, or directly in `~/.config/xdg-terminals.list`.
- DankMaterialShell `>= 0.3.0`

## Installation

Clone into the DMS plugin directory and rescan:

```sh
git clone <this-repo> ~/.config/DankMaterialShell/plugins/containerManager
```

Then open DMS Settings → Plugins → Scan, enable **Container Manager**, and add it to your DankBar widget list.

## Configuration

Plugin settings:

- **Container Runtime Binaries**: comma-separated list of runtime binaries to monitor. `docker`, `podman`, or `docker,podman` to run both side by side.
- **Debounce Delay**: delay before refreshing the container list after a runtime event (default `300ms`).
- **Shell Path**: shell to invoke when execing into a container (default `/bin/sh` — most images don't ship bash).
- **Show Port Mappings**: toggle port chip display in the expanded container view.
- **Auto-scroll on Expand**: smoothly scroll to keep action buttons visible during expand animation.

Terminal selection is **not** a plugin setting — it follows `xdg-terminal-exec`, which reads `~/.config/xdg-terminals.list` and the system `TerminalEmulator`-category desktop entries.

## Usage

Bar pill per runtime:

- icon coloured by state — primary when containers are running, surface text when idle, red when the daemon is unreachable
- numeric count shown only when at least one container is running

Click any pill to open the unified popout. Expand a container row to access actions:

- Start / Restart, Pause / Unpause, Stop
- Shell (opens `<runtime> exec -it <id> <shell>` in the default terminal)
- Logs (opens `<runtime> logs -f <id>` in the default terminal)

Compose projects appear in a separate view (top-right toggle), with actions for the whole project: Start All, Restart All, Stop All, View Logs.

### Keyboard Navigation

When the popout is open:

| Keys | Action |
| --- | --- |
| `↓` `↑` / `Ctrl+J/K` / `Ctrl+N/P` / `Tab` `⇧Tab` | Move selection between items |
| `Enter` / `Space` | Expand/collapse, or trigger the highlighted action |
| `→` / `Ctrl+L` | Enter the action menu of the selected item |
| `←` / `Ctrl+H` | Collapse, or leave the action menu |
| `V` | Toggle between Container view and Compose view |

## Differences from upstream

Upstream tracks a single runtime via the `dockerBinary` setting. This fork:

- accepts comma-separated runtime binaries and tracks each one independently
- aggregates containers, compose projects, and the bar pill list across all runtimes
- routes Shell / Logs / `compose logs -f` through `xdg-terminal-exec` instead of a hard-coded `terminalApp`
- runs container actions inside `systemd-run --user --scope` units (when available) so failures land in the user journal instead of disappearing into the shell

## License

GPL-3.0, same as upstream.
