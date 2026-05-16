import QtQuick
import qs.Common
import qs.Widgets
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: DockerService.pluginId

    StyledText {
        width: parent.width
        text: "Docker Manager Settings"
        font.pixelSize: Theme.fontSizeLarge
        font.weight: Font.Bold
        color: Theme.surfaceText
    }

    StyledText {
        width: parent.width
        text: "Configure how Docker containers are monitored and managed from your bar."
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.surfaceVariantText
        wrapMode: Text.WordWrap
    }

    StringSetting {
        settingKey: "dockerBinary"
        label: "Container Runtime Binaries"
        description: "Comma-separated list of container runtime binaries to monitor (e.g., 'docker', 'podman', or 'docker,podman' to show both)."
        defaultValue: DockerService.defaults.dockerBinary
        placeholder: "docker,podman"
    }

    SliderSetting {
        settingKey: "debounceDelay"
        label: "Debounce Delay"
        description: "Delay before refreshing container list after Docker events (prevents excessive updates during rapid changes)."
        defaultValue: DockerService.defaults.debounceDelay
        minimum: 100
        maximum: 2000
        unit: "ms"
        leftIcon: "schedule"
    }

    StringSetting {
        settingKey: "terminalApp"
        label: "Terminal Application"
        description: "Command used to launch terminal windows for exec and logs."
        defaultValue: DockerService.defaults.terminalApp
        placeholder: DockerService.defaults.terminalApp
    }

    StringSetting {
        settingKey: "shellPath"
        label: "Shell Path"
        description: "Shell to use when executing commands in containers (note: many containers will only have /bin/sh installed.)"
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
        description: "Automatically scroll to show expanded content when expanding containers or projects (smoothly follows the expansion animation)."
        defaultValue: true
    }
}
