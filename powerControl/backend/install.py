#!/usr/bin/env python3
"""Install the AMD ALIB reference backend for the powerControl DMS plugin.

What this lays down:

    /usr/local/bin/dot-power-ctl              (CLI: status / set / reset / daemon …)
    /etc/systemd/system/dot-tdp.service       (system unit running `dot-power-ctl daemon`)
    /etc/sudoers.d/dot-power-ctl              (NOPASSWD scoped to set <int int int> / reset)
    /etc/modules-load.d/acpi_call.conf        (boot-load acpi_call so /proc/acpi/call exists)

Also `paru -S --needed acpi_call-dkms` (or pacman fall-back) so DKMS rebuilds
the kernel module on every kernel bump.

Idempotent: `install -m` overwrites only on content/mode drift, `systemctl
enable --now` is a no-op when the unit is already active. Safe to re-run.

The QML plugin (sibling powerControl/) is unaffected by this installer — it
just expects `dot-power-ctl` on $PATH. Any other implementation of the
status/set/reset/supports contract works equally well.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
PACKAGES = ["acpi_call-dkms"]

# (src, dst, mode) triples. `install` copies + chmods + chowns atomically and
# preserves the file mode regardless of what git's filemode bit happened to
# carry, which matters for /etc/sudoers.d (0440 hard requirement).
INSTALLS = [
    (HERE / "dot-power-ctl",                       "/usr/local/bin/dot-power-ctl",            "0755"),
    (HERE / "dot-tdp.service",                     "/etc/systemd/system/dot-tdp.service",     "0644"),
    (HERE / "sudoers.d" / "dot-power-ctl",         "/etc/sudoers.d/dot-power-ctl",            "0440"),
    (HERE / "modules-load.d" / "acpi_call.conf",   "/etc/modules-load.d/acpi_call.conf",      "0644"),
]


def _sudo() -> list[str]:
    return [] if os.geteuid() == 0 else ["sudo"]


def _run(*argv: str | Path) -> None:
    cmd = [str(a) for a in argv]
    print("$", " ".join(cmd))
    subprocess.run(cmd, check=True)


def _amd_host() -> bool:
    try:
        return "AuthenticAMD" in Path("/proc/cpuinfo").read_text()
    except OSError:
        return False


def _file_equivalent(src: Path, dst: str, mode: str) -> bool:
    """Check whether dst exists with the same content and exact mode as src.
    Avoids reinstall-on-no-op (and dodges the sudo prompt when unchanged)."""
    p = Path(dst)
    if not p.exists():
        return False
    try:
        if p.stat().st_mode & 0o777 != int(mode, 8):
            return False
        return p.read_bytes() == src.read_bytes()
    except PermissionError:
        # dst readable only by root → can't compare without sudo. Assume drift.
        return False


def install_packages() -> None:
    helper = "paru" if shutil.which("paru") else "pacman"
    _run(*_sudo(), helper, "-S", "--needed", "--noconfirm", *PACKAGES)


def install_files() -> None:
    for src, dst, mode in INSTALLS:
        if not src.is_file():
            sys.exit(f"missing source: {src}")
        if _file_equivalent(src, dst, mode):
            print(f"= {dst} (unchanged)")
            continue
        _run(*_sudo(), "install", "-m", mode, "-o", "root", "-g", "root", src, dst)
    _run(*_sudo(), "visudo", "-cf", "/etc/sudoers.d/dot-power-ctl")


def enable_service() -> None:
    _run(*_sudo(), "modprobe", "acpi_call")
    _run(*_sudo(), "systemctl", "daemon-reload")
    _run(*_sudo(), "systemctl", "enable", "--now", "dot-tdp.service")


def main() -> int:
    if not _amd_host():
        print(
            "WARN: non-AMD CPU. The ALIB write path is a no-op outside Ryzen "
            "mobile APUs; observation will still work but the popout's TDP "
            "controls stay hidden.",
            file=sys.stderr,
        )

    install_packages()
    install_files()
    enable_service()

    print()
    print("OK. Reload DankMaterialShell (`dms restart`) so the bar pill picks")
    print("up the now-running backend. `dot-power-ctl status` should print a")
    print("JSON snapshot.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as exc:
        sys.exit(f"FAILED: {' '.join(map(str, exc.cmd))} (rc={exc.returncode})")
