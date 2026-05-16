import QtQuick
import qs.Common
import qs.Widgets
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: DockerService.pluginId

    StyledText {
        width: parent.width
        text: "Container Manager Settings"
        font.pixelSize: Theme.fontSizeLarge
        font.weight: Font.Bold
        color: Theme.surfaceText
    }

    StyledText {
        width: parent.width
        text: "Configure how containers are monitored and managed from your bar. Terminals open via xdg-terminal-exec — set the default in DMS Settings → Default Apps."
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.surfaceVariantText
        wrapMode: Text.WordWrap
    }

    StringSetting {
        settingKey: "dockerBinary"
        label: "Container Runtime Binaries"
        description: "Comma-separated list of container runtime binaries to monitor (e.g. 'docker', 'podman', or 'docker,podman' to show both)."
        defaultValue: DockerService.defaults.dockerBinary
        placeholder: "docker,podman"
    }

    SliderSetting {
        settingKey: "debounceDelay"
        label: "Debounce Delay"
        description: "Delay before refreshing the container list after runtime events (prevents excessive updates during rapid changes)."
        defaultValue: DockerService.defaults.debounceDelay
        minimum: 100
        maximum: 2000
        unit: "ms"
        leftIcon: "schedule"
    }

    StringSetting {
        settingKey: "shellPath"
        label: "Shell Path"
        description: "Shell to invoke when executing into a container (most images only ship /bin/sh)."
        defaultValue: DockerService.defaults.shellPath
        placeholder: DockerService.defaults.shellPath
    }

    ToggleSetting {
        settingKey: "showPorts"
        label: "Show Port Mappings"
        description: "Display container port mappings when expanding containers in the widget."
        defaultValue: true
    }

    ToggleSetting {
        settingKey: "autoScrollOnExpand"
        label: "Auto-scroll on Expand"
        description: "Smoothly scroll to keep action buttons visible while a container or project expands."
        defaultValue: true
    }
}
