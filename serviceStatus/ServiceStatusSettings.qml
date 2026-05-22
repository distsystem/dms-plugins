import QtQuick
import Quickshell
import qs.Common
import qs.Modules.Plugins
import qs.Widgets

PluginSettings {
    id: root
    pluginId: "serviceStatus"

    StyledText {
        width: parent.width
        text: "Service Status Settings"
        font.pixelSize: Theme.fontSizeLarge
        font.weight: Font.Bold
        color: Theme.surfaceText
    }

    StyledText {
        width: parent.width
        text: "Configure the JSON file that lists Statuspage summary endpoints."
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.surfaceVariantText
        wrapMode: Text.WordWrap
    }

    StringSetting {
        settingKey: "configPath"
        label: "Status Sources File"
        description: "JSON file with sources[].baseUrl or sources[].summaryUrl."
        defaultValue: (Quickshell.env("XDG_CONFIG_HOME") || ((Quickshell.env("HOME") || "") + "/.config"))
            + "/DankMaterialShell/plugins/serviceStatus/status-sites.json"
        placeholder: "/home/you/.config/DankMaterialShell/plugins/serviceStatus/status-sites.json"
    }
}
