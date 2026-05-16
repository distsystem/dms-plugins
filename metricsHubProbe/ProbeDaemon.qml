/*
 * metricsHub PoC consumer — now exercises the metrics-client-kit instead of
 * speaking the bus protocol directly. Validates that the kit is a working
 * drop-in for downstream plugins.
 */
import QtQuick
import "lib/metrics-client-kit" as MK

QtObject {
    id: root

    property var pluginService: null
    property string pluginId: "metricsHubProbe"
    property string trigger: "metricsprobe"

    property var metrics: MK.MetricsClient {
        requester: root.pluginId
    }

    property string streamToken: ""

    property Timer kickoff: Timer {
        interval: 2000
        repeat: false
        running: true
        onTriggered: {
            // Layer 1 sanity through the client
            root.metrics.query({ type: "query", query: "up" }, function(ok, error, data) {
                if (!ok) {
                    console.warn("XXX-KIT: query failed: " + error);
                    return;
                }
                const n = ((data && data.data && data.data.result) || []).length;
                console.info("XXX-KIT: instant-up ok, series=" + n);
            });

            // Layer 2 subscription through the client
            root.streamToken = root.metrics.subscribe({
                query: 'up{job="podman-exporter"}',
                window: 180,
                step: "30s"
            }, function(payload) {
                const series = payload.series || [];
                const firstLen = (series[0] && series[0].values.length) || 0;
                if (payload.error) {
                    console.warn("XXX-KIT: stream error: " + payload.error);
                    return;
                }
                console.info("XXX-KIT: stream tick series=" + series.length + " points=" + firstLen);
            });
        }
    }

    property Timer stopper: Timer {
        interval: 90000
        repeat: false
        running: true
        onTriggered: {
            if (!root.streamToken) return;
            console.info("XXX-KIT: unsubscribe " + root.streamToken);
            root.metrics.unsubscribe(root.streamToken);
            root.streamToken = "";
        }
    }

    Component.onCompleted: console.info("XXX-KIT: consumer ready")
}
