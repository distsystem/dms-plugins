pragma Singleton

import QtQuick
import qs.Services

QtObject {
    id: root

    readonly property string pluginId: "metricsHubProbe"

    property int tickCount: 0

    property var ticker: Timer {
        interval: 3000
        repeat: true
        running: true
        onTriggered: {
            root.tickCount++;
            const payload = {
                seq: root.tickCount,
                stamp: new Date().toISOString(),
                note: "hello from metricsHubProbe"
            };
            PluginService.setGlobalVar(root.pluginId, "ping", payload);
            console.log(`${root.pluginId}: ping seq=${payload.seq} stamp=${payload.stamp}`);
        }
    }

    property var listener: Connections {
        target: PluginService
        function onGlobalVarChanged(pluginId, varName) {
            if (pluginId === "containerManager" && varName === "runtimes") {
                const value = PluginService.getGlobalVar("containerManager", "runtimes", null);
                console.log(`${root.pluginId}: observed containerManager.runtimes = ${JSON.stringify(value)}`);
            }
        }
    }

    Component.onCompleted: console.log(`${pluginId}: ProbeService singleton up`)
}
