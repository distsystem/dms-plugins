# Service Status

Unified DankBar widget for Statuspage-style service status pages such as Claude,
GitHub, and OpenAI.

The widget polls each source's `api/v2/summary.json`, aggregates the worst
severity into one compact bar indicator, and expands into a popout with affected
components and active incidents.

## Install

```sh
ln -s "$(pwd)/serviceStatus" ~/.config/DankMaterialShell/plugins/serviceStatus
```

Enable **Service Status** from DMS Settings -> Plugins, then add it to the
DankBar widgets list. QML changes can be reloaded with:

```sh
dms ipc plugins reload serviceStatus
```

Manifest changes require `dms restart`.

## Configuration

On first launch the plugin reads `status-sites.example.json` from this plugin
directory. To customize sources, copy it to:

```sh
~/.config/DankMaterialShell/plugins/serviceStatus/status-sites.json
```

Schema:

```jsonc
{
  "pollIntervalSec": 60,
  "sources": [
    {
      "id": "claude",
      "label": "Claude",
      "baseUrl": "https://status.claude.com",
      "componentFilter": ["Claude API (api.anthropic.com)", "Claude Code"]
    }
  ]
}
```

Use `summaryUrl` instead of `baseUrl` for compatible pages whose summary endpoint
does not live at `/api/v2/summary.json`.
