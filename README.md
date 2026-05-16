# dms-plugins

Personal collection of [DankMaterialShell](https://github.com/AvengeMedia/DankMaterialShell) plugins.

## Plugins

### [containerManager](./containerManager)

Multi-runtime container manager — monitor and control Docker **and** Podman containers from one DankBar pill (per-runtime icon + count). Fork of [LuckShiba/DmsDockerManager](https://github.com/LuckShiba/DmsDockerManager) with multi-runtime support.

## Install

Each subdirectory is a self-contained DMS plugin. Drop a symlink into your DMS plugins dir:

```sh
ln -s "$(pwd)/containerManager" ~/.config/DankMaterialShell/plugins/containerManager
```

Then enable from DMS Settings → Plugins.
