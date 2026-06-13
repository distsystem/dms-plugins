# powerControl

DankBar pill that shows live charge / discharge wattage, with a popout that
exposes AMD APU TDP control (STAPM / Slow PPT / Fast PPT) on supported hosts.

```
[ 🔋 −12.3 W ]      ← bar pill, signed wattage, battery-level icon
       ▼
┌─ Power Control ────────────┐
│  BAT0 · 79% · Discharging  │
│  −12.3 W at the battery    │
│                            │
│  Package   23.7 W          │
│  Tctl      56 °C           │
│  Clock     3.0/5.1 GHz     │
│  ──────────────────────    │
│  TDP cap   uncapped        │
│  [Eco] [Balanced] [Perf] [Reset] │
│  ●────  STAPM     15W      │
│  ──●──  Slow PPT  20W      │
│  ───●─  Fast PPT  25W      │
│       [ Apply 15/20/25 W ] │
└────────────────────────────┘
```

## Architecture

```
PowerControl.qml   PluginComponent — bar pill + popout layout
PowerService.qml   singleton — Proc.runCommand wrapper around power-ctl
```

The plugin is generic; it speaks one CLI contract:

| call                  | purpose                                              |
|-----------------------|------------------------------------------------------|
| `power-ctl status`     | JSON: pkg_w, batt_w, tctl_c, battery, tdp, limits |
| `power-ctl supports`   | exit 0 only when a TDP write path is available    |
| `power-ctl set S SL F` | persist + apply STAPM / Slow / Fast (sudo -n)     |
| `power-ctl reset`      | clear cap, restore device smax (sudo -n)          |

The bar pill polls `status` every 2 seconds. `set` / `reset` are routed
through `sudo -n` against a NOPASSWD sudoers entry installed by the backend
module. When `supports` reports false, the popout shows observation only and
hides the TDP section.

## Backend

The reference implementation ships in [`backend/`](./backend/), targeting AMD
Ryzen mobile APUs (Strix Halo, Phoenix, Hawk Point, Rembrandt…) via the
vendor ACPI ALIB method (`\_SB.ALIB cmd=0x0c`, cmd_ids `0x05/0x06/0x07` =
STAPM / Fast PPT / Slow PPT). Constants are lifted from hhd-dev/hhd's
adjustor module.

What it lays down:

| target                                  | role                                                  |
|-----------------------------------------|-------------------------------------------------------|
| `/usr/bin/power-ctl`                       | the CLI (status / set / reset / supports / daemon)    |
| `/usr/lib/systemd/system/power-tdp.service` | system unit running `power-ctl daemon` (re-applies state across wake) |
| `/etc/sudoers.d/power-ctl`                 | `%wheel NOPASSWD` scoped to `set <int>×3` / `reset` / `pstate` |
| dep `acpi_call-dkms`                       | provides `/proc/acpi/call` and boot-loads `acpi_call` via its own modules-load.d (rebuilds on kernel bumps) |

The plugin only depends on a `power-ctl` on `$PATH` that speaks the CLI
contract. Any other implementation — Intel RAPL via `/sys/class/powercap`, a
future asusd D-Bus shim, ryzenadj — plugs in without touching the QML side.

## Install

Plugin (idempotent symlink):

```sh
ln -s "$(pwd)/powerControl" ~/.config/DankMaterialShell/plugins/powerControl
```

Enable it from DMS Settings → Plugins (or edit `barConfigs[].rightWidgets`
in `~/.config/DankMaterialShell/settings.json`).

Backend (once, system-wide) — a pacman package:

```sh
cd powerControl/backend && makepkg -si
```

Installs the CLI to `/usr/bin`, drops the sudoers + modules-load rules, pulls
`acpi_call-dkms`, and enables `power-tdp.service`. Uninstall with `pacman -R
power-ctl`.
