/*
 * Service Status - unified Statuspage summary widget for DMS.
 *
 * Sources are declared in ~/.config/DankMaterialShell/plugins/serviceStatus/
 * status-sites.json. When absent, status-sites.example.json is used.
 */
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Modules.Plugins
import qs.Widgets

PluginComponent {
    id: root

    popoutWidth: 460
    popoutHeight: 560

    property int requestTimeoutMs: 8000
    property var config: ({ pollIntervalSec: 60, sources: [] })
    property var snapshots: ({})

    readonly property string configPath: pluginData.configPath || _userConfigPath()
    readonly property var sources: Array.isArray(config.sources) ? config.sources : []
    readonly property var snapshotList: sources.map(function(source) {
        const id = source.id || source.label || source.baseUrl || source.summaryUrl;
        return snapshots[id] || emptySnapshot(source);
    })
    readonly property int issueCount: snapshotList.filter(function(s) {
        return displaySeverity(s) >= 2 || (!!s.error && !s.fetchedAt);
    }).length
    readonly property int errorCount: snapshotList.filter(function(s) {
        return !!s.error;
    }).length
    readonly property var worstSnapshot: worst(snapshotList)
    readonly property int aggregateSeverity: displaySeverity(worstSnapshot)
    readonly property string barText: aggregateBarText()

    pillRightClickAction: () => openSource(worstSnapshot)

    FileView {
        id: sourceConfig
        path: root.configPath
        watchChanges: true
        onFileChanged: reload()
        onLoaded: root.applyConfig(text())
        onLoadFailed: function(err) {
            console.warn("serviceStatus: config load failed (" + err + "), using plugin example");
            exampleConfig.path = root.examplePath();
            exampleConfig.reload();
        }
    }

    FileView {
        id: exampleConfig
        path: ""
        onLoaded: root.applyConfig(text())
        onLoadFailed: err => console.warn("serviceStatus: example config load failed: " + err)
    }

    Repeater {
        model: root.sources
        delegate: Item {
            id: poller
            visible: false
            property var source: modelData

            Timer {
                id: pollTimer
                interval: root.pollIntervalMs(poller.source)
                repeat: true
                running: true
                onTriggered: root.fetchSource(poller.source)
            }

            Component.onCompleted: root.fetchSource(source)
            onSourceChanged: {
                pollTimer.interval = root.pollIntervalMs(source);
                root.fetchSource(source);
            }
        }
    }

    function _userConfigPath() {
        const xdg = Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config");
        return xdg + "/DankMaterialShell/plugins/serviceStatus/status-sites.json";
    }

    function examplePath() {
        return Qt.resolvedUrl("status-sites.example.json").toString().replace(/^file:\/\//, "");
    }

    function applyConfig(text) {
        try {
            const parsed = JSON.parse(text);
            if (!parsed || !Array.isArray(parsed.sources)) {
                console.warn("serviceStatus: invalid config, expected sources array");
                return;
            }
            config = parsed;
            console.info("serviceStatus: loaded " + parsed.sources.length + " status sources");
            refreshAll();
        } catch (error) {
            console.warn("serviceStatus: config parse error: " + error.message);
        }
    }

    function refreshAll() {
        sources.forEach(function(source) { fetchSource(source); });
    }

    function sourceId(source) {
        return source.id || source.label || source.baseUrl || source.summaryUrl || "source";
    }

    function sourceLabel(source) {
        return source.label || source.name || sourceId(source);
    }

    function sourceHome(source, page) {
        return source.homepage || (page && page.url) || source.baseUrl || source.summaryUrl || "";
    }

    function summaryUrl(source) {
        if (source.summaryUrl) return source.summaryUrl;
        const base = String(source.baseUrl || "").replace(/\/+$/, "");
        return base + "/api/v2/summary.json";
    }

    function pollIntervalMs(source) {
        const seconds = Number(source.pollIntervalSec || config.pollIntervalSec || 60);
        return Math.max(30000, Math.floor(seconds * 1000));
    }

    function fetchSource(source) {
        if (!source || (!source.baseUrl && !source.summaryUrl)) return;

        const id = sourceId(source);
        const url = summaryUrl(source);
        const xhr = new XMLHttpRequest();
        let settled = false;
        const finish = function(ok, error, data) {
            if (settled) return;
            settled = true;
            if (ok) {
                updateSnapshot(id, normalizeSummary(source, data));
            } else {
                recordError(source, error);
            }
        };

        xhr.timeout = root.requestTimeoutMs;
        xhr.ontimeout = function() { finish(false, "timeout after " + root.requestTimeoutMs + "ms", null); };
        xhr.onerror = function() { finish(false, "network error", null); };
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return;
            if (xhr.status !== 200) {
                finish(false, "HTTP " + xhr.status, null);
                return;
            }
            try {
                finish(true, null, JSON.parse(xhr.responseText));
            } catch (error) {
                finish(false, "JSON parse: " + error.message, null);
            }
        };
        xhr.open("GET", url);
        xhr.send();
    }

    function updateSnapshot(id, snapshot) {
        const next = Object.assign({}, snapshots);
        next[id] = snapshot;
        snapshots = next;
    }

    function recordError(source, error) {
        const id = sourceId(source);
        const previous = snapshots[id] || emptySnapshot(source);
        const next = Object.assign({}, previous);
        next.ok = false;
        next.error = error;
        next.lastErrorAt = Date.now();
        next.label = sourceLabel(source);
        next.homepage = sourceHome(source, previous.page);
        updateSnapshot(id, next);
    }

    function normalizeSummary(source, data) {
        const page = data.page || {};
        const components = normalizeComponents(source, data.components || []);
        const events = normalizeEvents(data);
        const status = data.status || {};
        const severity = Math.max(
            indicatorSeverity(status.indicator),
            maxSeverity(components),
            maxSeverity(events)
        );

        return {
            sourceId: sourceId(source),
            label: sourceLabel(source),
            homepage: sourceHome(source, page),
            ok: true,
            error: "",
            fetchedAt: Date.now(),
            page: {
                id: page.id || "",
                name: page.name || sourceLabel(source),
                url: page.url || source.baseUrl || "",
                updatedAt: page.updated_at || "",
                timeZone: page.time_zone || ""
            },
            overall: {
                rawIndicator: status.indicator || "",
                description: status.description || statusTextForSeverity(severity),
                severity: severity,
                badge: badgeForSeverity(severity)
            },
            components: components,
            events: events
        };
    }

    function normalizeComponents(source, rawComponents) {
        const rawFilter = source.componentFilter || [];
        const filter = rawFilter.length !== undefined ? Array.from(rawFilter) : [];
        const selected = rawComponents.filter(function(component) {
            if (!filter.length) return !component.only_show_if_degraded || component.status !== "operational";
            return filter.indexOf(component.id) >= 0 || filter.indexOf(component.name) >= 0;
        });
        return selected.map(function(component) {
            const status = component.status || "unknown";
            return {
                id: component.id || component.name || "",
                name: component.name || component.id || "Component",
                rawStatus: status,
                status: status,
                severity: componentSeverity(status),
                groupId: component.group_id || "",
                updatedAt: component.updated_at || ""
            };
        });
    }

    function normalizeEvents(data) {
        const incidents = (data.incidents || []).map(function(incident) {
            const latest = latestUpdate(incident.incident_updates || []);
            const severity = impactSeverity(incident.impact || "");
            return {
                id: incident.id || incident.name || "",
                kind: "incident",
                name: incident.name || "Incident",
                rawStatus: incident.status || "",
                impact: incident.impact || "",
                severity: severity,
                url: incident.shortlink || "",
                startedAt: incident.started_at || incident.created_at || "",
                updatedAt: incident.updated_at || "",
                resolvedAt: incident.resolved_at || "",
                scheduledFor: "",
                scheduledUntil: "",
                affectedComponents: affectedComponents(incident, latest),
                latestUpdate: latest
            };
        });
        const maintenances = (data.scheduled_maintenances || []).map(function(item) {
            const latest = latestUpdate(item.incident_updates || []);
            const active = item.status === "in_progress";
            return {
                id: item.id || item.name || "",
                kind: "maintenance",
                name: item.name || "Maintenance",
                rawStatus: item.status || "",
                impact: item.impact || "maintenance",
                severity: active ? 1 : 0,
                url: item.shortlink || "",
                startedAt: item.created_at || "",
                updatedAt: item.updated_at || "",
                resolvedAt: item.resolved_at || "",
                scheduledFor: item.scheduled_for || "",
                scheduledUntil: item.scheduled_until || "",
                affectedComponents: affectedComponents(item, latest),
                latestUpdate: latest
            };
        });
        return incidents.concat(maintenances);
    }

    function latestUpdate(updates) {
        if (!Array.isArray(updates) || updates.length === 0) return ({});
        return updates[0] || ({});
    }

    function affectedComponents(item, latest) {
        const names = [];
        (item.components || []).forEach(function(component) {
            if (component.name) names.push(component.name);
        });
        (latest.affected_components || []).forEach(function(component) {
            if (component.name && names.indexOf(component.name) < 0) names.push(component.name);
        });
        return names;
    }

    function emptySnapshot(source) {
        return {
            sourceId: sourceId(source),
            label: sourceLabel(source),
            homepage: sourceHome(source, null),
            ok: false,
            error: "",
            fetchedAt: 0,
            page: { name: sourceLabel(source), url: source.baseUrl || source.summaryUrl || "", updatedAt: "" },
            overall: { rawIndicator: "", description: "Loading", severity: 1, badge: "unknown" },
            components: [],
            events: []
        };
    }

    function maxSeverity(items) {
        if (!items || items.length === 0) return 0;
        return items.reduce(function(max, item) {
            return Math.max(max, Number(item.severity || 0));
        }, 0);
    }

    function worst(items) {
        if (!items || items.length === 0) return emptySnapshot({ id: "none", label: "Status" });
        return items.reduce(function(best, item) {
            if (displaySeverity(item) > displaySeverity(best)) return item;
            return best;
        }, items[0]);
    }

    function displaySeverity(snapshot) {
        if (!snapshot) return 1;
        if (snapshot.error && !snapshot.fetchedAt) return 1;
        return Number((snapshot.overall && snapshot.overall.severity) || 0);
    }

    function aggregateBarText() {
        if (sources.length === 0) return "No sources";
        if (snapshotList.every(function(s) { return !s.fetchedAt && !s.error; })) return "...";
        if (issueCount > 0) return String(issueCount);
        if (errorCount > 0) return "Err";
        return "OK";
    }

    function indicatorSeverity(indicator) {
        switch (indicator) {
        case "none": return 0;
        case "minor": return 2;
        case "major": return 3;
        case "critical": return 4;
        default: return 0;
        }
    }

    function impactSeverity(impact) {
        switch (impact) {
        case "none": return 0;
        case "minor": return 2;
        case "major": return 3;
        case "critical": return 4;
        default: return 1;
        }
    }

    function componentSeverity(status) {
        switch (status) {
        case "operational": return 0;
        case "under_maintenance": return 1;
        case "degraded_performance": return 2;
        case "partial_outage": return 3;
        case "major_outage": return 4;
        default: return 1;
        }
    }

    function badgeForSeverity(severity) {
        if (severity >= 4) return "major";
        if (severity >= 3) return "partial";
        if (severity >= 2) return "degraded";
        if (severity >= 1) return "maintenance";
        return "ok";
    }

    function statusTextForSeverity(severity) {
        if (severity >= 4) return "Major outage";
        if (severity >= 3) return "Partial outage";
        if (severity >= 2) return "Degraded";
        if (severity >= 1) return "Maintenance";
        return "Operational";
    }

    function readableStatus(rawStatus) {
        return String(rawStatus || "unknown").replace(/_/g, " ");
    }

    function severityColor(severity) {
        if (severity >= 4) return Theme.error;
        if (severity >= 3) return Theme.error;
        if (severity >= 2) return Theme.warning || Theme.tertiary || Theme.primary;
        if (severity >= 1) return Theme.tertiary || Theme.surfaceVariantText;
        return Theme.secondary;
    }

    function snapshotColor(snapshot) {
        if (snapshot && snapshot.error && !snapshot.fetchedAt) return Theme.surfaceVariantText;
        return severityColor(displaySeverity(snapshot));
    }

    function statusIcon(snapshot) {
        if (snapshot && snapshot.error && !snapshot.fetchedAt) return "cloud_off";
        const severity = displaySeverity(snapshot);
        if (severity >= 4) return "error";
        if (severity >= 3) return "report";
        if (severity >= 2) return "warning";
        if (severity >= 1) return "construction";
        return "check_circle";
    }

    function formatTime(iso) {
        if (!iso) return "";
        const text = String(iso);
        return text.replace("T", " ").replace(/\.\d+Z$/, "Z").substring(0, 16);
    }

    function formatAge(ms) {
        if (!ms) return "never";
        const seconds = Math.max(0, Math.floor((Date.now() - ms) / 1000));
        if (seconds < 90) return "just now";
        if (seconds < 3600) return Math.floor(seconds / 60) + "m ago";
        if (seconds < 86400) return Math.floor(seconds / 3600) + "h ago";
        return Math.floor(seconds / 86400) + "d ago";
    }

    function latestEventLine(event) {
        const update = event.latestUpdate || {};
        if (update.body) return update.body;
        if (event.scheduledFor) return "Scheduled " + formatTime(event.scheduledFor);
        return readableStatus(event.rawStatus);
    }

    function degradedComponents(snapshot) {
        return (snapshot.components || []).filter(function(component) {
            return component.severity > 0;
        });
    }

    function openSource(snapshot) {
        const url = (snapshot && snapshot.homepage) || "";
        if (url.length > 0) Quickshell.execDetached(["xdg-open", url]);
    }

    horizontalBarPill: Component {
        Row {
            spacing: Theme.spacingXS
            rightPadding: Theme.spacingS

            DankIcon {
                name: root.statusIcon(root.worstSnapshot)
                size: Theme.fontSizeMedium
                color: root.snapshotColor(root.worstSnapshot)
                anchors.verticalCenter: parent.verticalCenter
            }

            StyledText {
                text: root.barText
                font.pixelSize: Theme.fontSizeSmall
                font.weight: Font.Medium
                color: root.snapshotColor(root.worstSnapshot)
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    verticalBarPill: Component {
        Column {
            spacing: Theme.spacingXS

            DankIcon {
                name: root.statusIcon(root.worstSnapshot)
                size: Theme.fontSizeMedium
                color: root.snapshotColor(root.worstSnapshot)
                anchors.horizontalCenter: parent.horizontalCenter
            }

            StyledText {
                text: root.barText
                font.pixelSize: Theme.fontSizeSmall
                font.weight: Font.Medium
                color: root.snapshotColor(root.worstSnapshot)
                anchors.horizontalCenter: parent.horizontalCenter
            }
        }
    }

    popoutContent: Component {
        FocusScope {
            id: popout
            implicitWidth: popoutColumn.implicitWidth
            implicitHeight: popoutColumn.implicitHeight
            focus: true

            Column {
                id: popoutColumn
                width: parent.width
                spacing: Theme.spacingM
                padding: Theme.spacingM

                Row {
                    width: parent.width - Theme.spacingM * 2
                    spacing: Theme.spacingM

                    DankIcon {
                        name: root.statusIcon(root.worstSnapshot)
                        size: 28
                        color: root.snapshotColor(root.worstSnapshot)
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Column {
                        width: parent.width - 48
                        spacing: 2

                        StyledText {
                            width: parent.width
                            text: root.issueCount > 0
                                ? root.issueCount + " service" + (root.issueCount === 1 ? "" : "s") + " affected"
                                : "All tracked services operational"
                            font.pixelSize: Theme.fontSizeLarge
                            font.weight: Font.Bold
                            color: Theme.surfaceText
                            elide: Text.ElideRight
                        }

                        StyledText {
                            width: parent.width
                            text: root.sources.length + " sources tracked"
                                + (root.errorCount > 0 ? " / " + root.errorCount + " fetch errors" : "")
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceVariantText
                            elide: Text.ElideRight
                        }
                    }
                }

                DankListView {
                    id: sourceList
                    width: parent.width - Theme.spacingM * 2
                    height: root.popoutHeight - 92
                    topMargin: 0
                    bottomMargin: Theme.spacingS
                    leftMargin: 0
                    rightMargin: 0
                    spacing: Theme.spacingS
                    clip: true
                    model: root.snapshotList

                    delegate: SourceCard {
                        width: sourceList.width
                        snapshot: modelData
                    }
                }
            }
        }
    }

    component SourceCard: Rectangle {
        id: card
        property var snapshot: ({})
        readonly property var badComponents: root.degradedComponents(snapshot)
        readonly property color accent: root.snapshotColor(snapshot)

        radius: Math.min(Theme.cornerRadius, 8)
        color: Theme.withAlpha(Theme.surfaceVariant, 0.35)
        border.color: Theme.withAlpha(accent, 0.45)
        border.width: 1
        implicitHeight: content.implicitHeight + Theme.spacingM * 2

        Column {
            id: content
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spacingM
            spacing: Theme.spacingS

            Row {
                width: parent.width
                spacing: Theme.spacingS

                Rectangle {
                    width: 10
                    height: 10
                    radius: 5
                    color: card.accent
                    anchors.verticalCenter: parent.verticalCenter
                }

                Column {
                    width: parent.width - 80
                    spacing: 1

                    StyledText {
                        width: parent.width
                        text: card.snapshot.label || card.snapshot.page.name || "Service"
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.Bold
                        color: Theme.surfaceText
                        elide: Text.ElideRight
                    }

                    StyledText {
                        width: parent.width
                        text: card.snapshot.error
                            ? "Fetch error: " + card.snapshot.error
                            : (card.snapshot.overall.description || root.statusTextForSeverity(root.displaySeverity(card.snapshot)))
                        font.pixelSize: Theme.fontSizeSmall
                        color: card.snapshot.error ? Theme.error : Theme.surfaceVariantText
                        elide: Text.ElideRight
                    }
                }

                Item { width: 1; height: 1 }

                DankIcon {
                    name: "open_in_new"
                    size: Theme.fontSizeMedium
                    color: Theme.surfaceVariantText
                    anchors.verticalCenter: parent.verticalCenter

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.openSource(card.snapshot)
                    }
                }
            }

            StyledText {
                width: parent.width
                text: "Updated " + root.formatAge(card.snapshot.fetchedAt)
                    + (card.snapshot.page.updatedAt ? " / page " + root.formatTime(card.snapshot.page.updatedAt) : "")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
                elide: Text.ElideRight
            }

            Repeater {
                model: card.badComponents.slice(0, 5)
                delegate: Row {
                    width: content.width
                    spacing: Theme.spacingS

                    DankIcon {
                        name: root.statusIcon({ overall: { severity: modelData.severity } })
                        size: Theme.fontSizeSmall
                        color: root.severityColor(modelData.severity)
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    StyledText {
                        width: parent.width - 24
                        text: modelData.name + " / " + root.readableStatus(modelData.rawStatus)
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceText
                        elide: Text.ElideRight
                    }
                }
            }

            Repeater {
                model: (card.snapshot.events || []).slice(0, 3)
                delegate: EventRow {
                    width: content.width
                    event: modelData
                }
            }

            StyledText {
                visible: card.badComponents.length === 0 && !card.snapshot.error && (card.snapshot.events || []).length === 0
                width: parent.width
                text: "No active incidents or degraded components"
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
                elide: Text.ElideRight
            }
        }
    }

    component EventRow: Column {
        id: eventRow
        property var event: ({})
        spacing: 2

        Row {
            width: parent.width
            spacing: Theme.spacingS

            DankIcon {
                name: eventRow.event.kind === "maintenance" ? "construction" : "campaign"
                size: Theme.fontSizeSmall
                color: root.severityColor(eventRow.event.severity)
                anchors.verticalCenter: parent.verticalCenter
            }

            StyledText {
                width: parent.width - 24
                text: eventRow.event.name + " / " + root.readableStatus(eventRow.event.rawStatus)
                font.pixelSize: Theme.fontSizeSmall
                font.weight: Font.Medium
                color: Theme.surfaceText
                elide: Text.ElideRight
            }
        }

        StyledText {
            width: parent.width
            text: root.latestEventLine(eventRow.event)
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
        }
    }
}
