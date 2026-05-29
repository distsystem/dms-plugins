/*
 * miniGrafana — VictoriaMetrics dashboard widget for DMS.
 *
 * Panels are declared in ~/.config/DankMaterialShell/plugins/miniGrafana/panels.json
 * (see panels.example.json for the schema). Each panel becomes one stat /
 * sparkline / list card inside a 2-column grid grouped by section.
 *
 * Requires the `metricsHub` plugin to be enabled. Subscribes through
 * metrics-client-kit so multiple panels with identical (query, window, step)
 * tuples share one HTTP poll loop.
 */
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins
import "lib/metrics-client-kit" as MK

PluginComponent {
    id: root

    popoutWidth: 520
    popoutHeight: 540

    property MK.MetricsClient metricsClient: MK.MetricsClient {
        requester: "miniGrafana"
    }

    // Local "top" path — live machine stats off DgopService, ~3s fresh, for
    // panels that opt in with `source: "dgop"`. The VM "grafana" path stays the
    // default (history / trends / aggregation, ~30s).
    property MK.DgopClient dgopClient: MK.DgopClient {}

    property MK.Format fmt: MK.Format {}

    // Route a metric subscription by `spec.source`: "dgop" → live DgopService,
    // anything else → VM via metricsHub. The token's prefix lets
    // unsubscribeMetric tell which client owns it.
    function subscribeMetric(spec, callback) {
        if (spec.source === "dgop")
            return dgopClient.subscribe({ metric: spec.metric, field: spec.field }, callback);
        return metricsClient.subscribe(
            { query: spec.query, window: spec.window, step: spec.step }, callback);
    }
    function unsubscribeMetric(token) {
        if (String(token).startsWith("dgop:")) dgopClient.unsubscribe(token);
        else metricsClient.unsubscribe(token);
    }

    // Parsed panels.json. Empty until FileView loads.
    property var dashboard: ({ window: 300, step: "30s", sections: [] })

    // Which section tab is currently visible in the popout. Kept on root
    // (not popoutContent) so it persists across popout open/close cycles.
    property int activeTabIndex: 0

    function _userConfigPath() {
        const xdg = Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config");
        return xdg + "/DankMaterialShell/plugins/miniGrafana/panels.json";
    }

    FileView {
        id: panelsFile
        path: root._userConfigPath()
        watchChanges: true
        onFileChanged: reload()
        onLoaded: root._applyText(text())
        onLoadFailed: function(err) {
            console.warn("miniGrafana: panels.json load failed (" + err + ") — falling back to plugin default at " + _examplePath());
            _examplePanels.path = _examplePath();
            _examplePanels.reload();
        }
    }

    // Fallback: ship the example as the default if user hasn't created their own.
    function _examplePath() {
        // The example sits next to this QML file.
        return Qt.resolvedUrl("panels.example.json").toString().replace(/^file:\/\//, "");
    }
    FileView {
        id: _examplePanels
        path: ""
        onLoaded: root._applyText(text())
        onLoadFailed: err => console.warn("miniGrafana: example panels load failed:", err)
    }

    function _applyText(s) {
        try {
            const parsed = JSON.parse(s);
            if (!parsed || !Array.isArray(parsed.sections)) {
                console.warn("miniGrafana: invalid panels.json (no sections array)");
                return;
            }
            root.dashboard = parsed;
            console.info("miniGrafana: loaded " + parsed.sections.length + " sections, "
                + parsed.sections.reduce((n, s) => n + (s.panels ? s.panels.length : 0), 0) + " panels");
        } catch (e) {
            console.warn("miniGrafana: parse error: " + e.message);
        }
    }

    // ── reduceFunc ────────────────────────────────────────────────
    function reduceSeries(values, fn) {
        if (!values || values.length === 0) return NaN;
        const nums = values.map(v => parseFloat(v[1])).filter(n => isFinite(n));
        if (nums.length === 0) return NaN;
        switch (fn || "lastNotNull") {
            case "last":
            case "lastNotNull": return nums[nums.length - 1];
            case "mean":        return nums.reduce((a, b) => a + b, 0) / nums.length;
            case "max":         return Math.max.apply(null, nums);
            case "min":         return Math.min.apply(null, nums);
            default:            return nums[nums.length - 1];
        }
    }

    function formatValue(panel, n) {
        if (!isFinite(n)) return "—";
        if (panel.format === "bytesPerSec") return fmt.bytes(n) + "/s";
        if (panel.format === "bytes")       return fmt.bytes(n);
        if (panel.format === "duration")    return formatDuration(n);
        const d = (panel.decimals === undefined) ? 1 : panel.decimals;
        return n.toFixed(d) + (panel.unit || "");
    }

    // seconds → "5d 2h" / "19h 46m" / "12m"
    function formatDuration(s) {
        if (!isFinite(s) || s < 0) return "—";
        const total = Math.floor(s);
        const days  = Math.floor(total / 86400);
        const hours = Math.floor((total % 86400) / 3600);
        const mins  = Math.floor((total % 3600) / 60);
        if (days  > 0) return days  + "d " + hours + "h";
        if (hours > 0) return hours + "h " + mins  + "m";
        return mins + "m";
    }

    function colorOf(panel) {
        switch (panel.color) {
            case "secondary": return Theme.secondary;
            case "tertiary":  return Theme.tertiary || Theme.primary;
            case "error":     return Theme.error;
            case "warning":   return Theme.warning;
            default:          return Theme.primary;
        }
    }

    // Format the secondary value using the secondary* keys on the panel, so the
    // detail line under a gauge can use a different unit/format than the main.
    function formatSecondary(panel, n) {
        return formatValue({
            unit:     panel.secondaryUnit,
            format:   panel.secondaryFormat,
            decimals: panel.secondaryDecimals
        }, n);
    }

    // Execute a row action defined in panels.json:
    //   { label, icon, command:[...], terminal?, toast?, confirm? }
    //
    // Substitution: `{{label}}` / `{{value}}` in argv and toast are replaced
    // from the clicked row. `confirm: true` is honoured by the menu delegate
    // (armed-state two-click pattern), so by the time runAction is invoked
    // the user has already confirmed.
    //
    // Note: `action.command` arrives as a QVariantList (JSON.parse → QML
    // property var boundary), which fails `Array.isArray` even though it
    // iterates and has `.length`. `Array.from(...)` normalises it back to a
    // real JS Array so .map and spread work.
    function runAction(action, row) {
        if (!action || !action.command || action.command.length === undefined || action.command.length === 0) return;
        const subst = s => String(s)
            .replace(/\{\{label\}\}/g, (row && row.label) || "")
            .replace(/\{\{value\}\}/g, (row && row.value !== undefined) ? String(row.value) : "");
        const argv = Array.from(action.command).map(subst);
        const cmd = action.terminal ? ["xdg-terminal-exec", ...argv] : argv;
        console.info("miniGrafana: exec " + JSON.stringify(cmd));
        Quickshell.execDetached(cmd);
        if (action.toast) ToastService.showInfo(subst(action.toast));
    }

    // ── bar pill ─────────────────────────────────────────────────
    //
    // `dashboard.bar` is an optional array of stat-shaped specs that get
    // rendered inline on the dankbar. Each spec follows the same `query` /
    // `format` / `unit` / `decimals` / `reduceFunc` / `icon` keys as a
    // section's stat panel, so the schema is familiar.
    //
    // Empty / missing `bar` falls back to a single monitoring icon (legacy
    // behaviour) so panels.json files that don't opt in keep working.
    component BarMetric: Item {
        id: barMetric
        property var spec: ({})
        property string _subToken: ""
        property real currentValue: NaN

        implicitWidth: pillRow.implicitWidth
        implicitHeight: pillRow.implicitHeight

        Row {
            id: pillRow
            anchors.verticalCenter: parent.verticalCenter
            spacing: 2
            DankIcon {
                visible: !!barMetric.spec.icon
                name: barMetric.spec.icon || "monitoring"
                size: Theme.barIconSize(root.barThickness, -4)
                color: Theme.widgetIconColor || Theme.surfaceText
                anchors.verticalCenter: parent.verticalCenter
            }
            StyledText {
                text: isFinite(barMetric.currentValue)
                    ? root.formatValue(barMetric.spec, barMetric.currentValue)
                    : "—"
                font.pixelSize: Theme.barTextSize(root.barThickness)
                color: Theme.widgetTextColor || Theme.surfaceText
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        Component.onCompleted: _resubscribe()
        Component.onDestruction: {
            if (_subToken) root.metricsClient.unsubscribe(_subToken);
        }
        onSpecChanged: _resubscribe()

        function _resubscribe() {
            if (_subToken) { root.metricsClient.unsubscribe(_subToken); _subToken = ""; }
            if (!spec || !spec.query) return;
            const win = spec.window || root.dashboard.window || 300;
            const step = spec.step || root.dashboard.step || "30s";
            _subToken = root.metricsClient.subscribe(
                { query: spec.query, window: win, step: step },
                function(payload) {
                    if (payload.error) { barMetric.currentValue = NaN; return; }
                    const s = payload.series || [];
                    if (s.length === 0) { barMetric.currentValue = NaN; return; }
                    barMetric.currentValue = root.reduceSeries(s[0].values || [], spec.reduceFunc);
                }
            );
        }
    }

    horizontalBarPill: Row {
        spacing: Theme.spacingS
        DankIcon {
            visible: (root.dashboard.bar || []).length === 0
            anchors.verticalCenter: parent.verticalCenter
            name: "monitoring"
            size: Theme.barIconSize(root.barThickness, -4)
            color: Theme.widgetIconColor || Theme.surfaceText
        }
        Repeater {
            model: root.dashboard.bar || []
            delegate: BarMetric { spec: modelData }
        }
    }
    verticalBarPill: Column {
        spacing: Theme.spacingXS
        DankIcon {
            anchors.horizontalCenter: parent.horizontalCenter
            name: "monitoring"
            size: Theme.barIconSize(root.barThickness, -4)
            color: Theme.widgetIconColor || Theme.surfaceText
        }
    }

    // ── HostCard ─────────────────────────────────────────────────
    // Machine nameplate at the top of the popout, modelled after DMS's
    // ProcessList header: large icon · hostname · OS line · meta row.
    // Title and subtitle take a `{ query, labelField }` pair so they can
    // resolve to a *label* on the resulting series (e.g. `nodename` on
    // `node_uname_info`). Meta entries are plain BarMetric specs.
    component HostCard: Item {
        id: hostCard
        property var spec: ({})
        property string titleText: ""
        property string subtitleText: ""
        property string _titleSub: ""
        property string _subtitleSub: ""

        implicitHeight: 76
        implicitWidth: hostRow.implicitWidth

        Row {
            id: hostRow
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacingM

            Rectangle {
                width: 56; height: 56
                radius: Theme.cornerRadius
                color: Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.15)
                anchors.verticalCenter: parent.verticalCenter
                // SystemLogo auto-detects the distro logo from /etc/os-release,
                // with a NerdFont fallback for distros that ship one. Falls
                // through to a plain DankIcon if `spec.icon` is set, so users
                // can still override per-panel.
                SystemLogo {
                    anchors.fill: parent
                    anchors.margins: 8
                    visible: !hostCard.spec.icon
                }
                DankIcon {
                    anchors.centerIn: parent
                    name: hostCard.spec.icon || ""
                    size: 30
                    color: Theme.primary
                    visible: !!hostCard.spec.icon
                }
            }

            Column {
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                StyledText {
                    text: hostCard.titleText
                    font.pixelSize: Theme.fontSizeLarge
                    font.weight: Font.Bold
                    color: Theme.surfaceText
                }
                StyledText {
                    text: hostCard.subtitleText
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                    visible: text.length > 0
                }
                Row {
                    spacing: Theme.spacingM
                    Repeater {
                        model: hostCard.spec.meta || []
                        delegate: BarMetric { spec: modelData }
                    }
                }
            }
        }

        Component.onCompleted: _resolveLabels()
        onSpecChanged: _resolveLabels()

        // Resolve { query, labelField } via a one-shot instant query — these
        // values (hostname, OS) don't change while the plugin is alive, so
        // there's no point streaming them.
        function _resolveLabels() {
            _resolve(spec.title,    function(v) { hostCard.titleText    = v; });
            _resolve(spec.subtitle, function(v) { hostCard.subtitleText = v; });
        }
        function _resolve(field, sink) {
            if (!field || !field.query) { sink(""); return; }
            root.metricsClient.query({ type: "query", query: field.query }, function(ok, _err, data) {
                if (!ok) { sink(""); return; }
                const r = (data && data.data && data.data.result) || [];
                if (r.length === 0) { sink(""); return; }
                if (field.labelField) {
                    sink((r[0].metric || {})[field.labelField] || "");
                } else {
                    const n = parseFloat((r[0].value || [])[1]);
                    sink(root.formatValue(field, n));
                }
            });
        }
    }

    // ── popout ───────────────────────────────────────────────────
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

                // Header strip: left = machine nameplate (HostCard); right =
                // compact GaugeUnit rings (CPU/Memory). DMS's ProcessList
                // popout uses this same shape, so it's familiar.
                RowLayout {
                    visible: !!root.dashboard.headerCard
                        || (root.dashboard.headerGauges || []).length > 0
                    width: popoutColumn.width - Theme.spacingM * 2
                    spacing: Theme.spacingL

                    HostCard {
                        spec: root.dashboard.headerCard || ({})
                        visible: !!root.dashboard.headerCard
                    }
                    Item { Layout.fillWidth: true }
                    Row {
                        spacing: Theme.spacingS
                        Repeater {
                            model: root.dashboard.headerGauges || []
                            delegate: GaugeUnit {
                                spec: modelData
                                width: 84
                                height: 84
                            }
                        }
                    }
                }

                // Section selector — tab labels come from `section.name` and
                // an optional `section.icon`. We use DMS's DankTabBar so the
                // visuals match the rest of the shell.
                DankTabBar {
                    visible: (root.dashboard.sections || []).length > 1
                    width: popoutColumn.width - Theme.spacingM * 2
                    height: 44
                    currentIndex: root.activeTabIndex
                    spacing: Theme.spacingS
                    equalWidthTabs: true
                    enableArrowNavigation: false
                    focus: false
                    activeFocusOnTab: false
                    model: (root.dashboard.sections || []).map(function(s) {
                        return { icon: s.icon || "", text: s.name || "" };
                    })
                    onTabClicked: idx => root.activeTabIndex = idx
                }

                // Sections — only the active tab is `visible`. Hidden sections
                // keep their PanelCards alive (subscriptions stay open), so
                // switching tabs is instant and metrics never reset.
                Repeater {
                    model: root.dashboard.sections || []
                    delegate: Column {
                        visible: root.activeTabIndex === index
                        width: popoutColumn.width - Theme.spacingM * 2
                        spacing: Theme.spacingS

                        property var section: modelData
                        readonly property var fullWidthPanels:
                            (section.panels || []).filter(p => p.fullWidth)
                        readonly property var gridPanels:
                            (section.panels || []).filter(p => !p.fullWidth)

                        // Full-width row above the 2-column grid: dual-ring
                        // gauges and anything else that needs the full panel
                        // width live here.
                        Column {
                            width: parent.width
                            spacing: Theme.spacingM
                            Repeater {
                                model: parent.parent.fullWidthPanels
                                delegate: PanelCard {
                                    panel: modelData
                                    cardWidth: parent.width
                                }
                            }
                        }

                        Grid {
                            width: parent.width
                            columns: 2
                            columnSpacing: Theme.spacingM
                            rowSpacing: Theme.spacingM

                            Repeater {
                                model: parent.parent.gridPanels
                                delegate: PanelCard {
                                    panel: modelData
                                    cardWidth: (parent.width - Theme.spacingM) / 2
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // ── CircleGauge ──────────────────────────────────────────────
    // Material-style ring gauge with a glow halo, lifted from DMS's
    // ProcessListPopout.CircleGauge. `value` is 0..1.
    component CircleGauge: Item {
        id: gaugeRoot

        property real value: 0
        property string label: ""
        property string sublabel: ""
        property string detail: ""
        property color accentColor: Theme.primary
        property color detailColor: Theme.surfaceVariantText

        readonly property real thickness: Math.max(4, Math.min(width, height) / 15)
        readonly property real glowExtra: thickness * 1.4
        readonly property real arcPadding: (thickness + glowExtra) / 2
        readonly property real innerDiameter: width - (arcPadding + thickness + glowExtra) * 2
        readonly property real maxTextWidth: innerDiameter * 0.9
        readonly property real baseLabelSize: Math.round(width * 0.18)
        readonly property real labelSize: Math.round(Math.min(baseLabelSize, maxTextWidth / Math.max(1, label.length * 0.65)))
        readonly property real sublabelSize: Math.round(Math.min(width * 0.13, maxTextWidth / Math.max(1, sublabel.length * 0.7)))
        readonly property real detailSize: Math.round(Math.min(width * 0.12, maxTextWidth / Math.max(1, detail.length * 0.65)))

        property real animValue: 0
        onValueChanged: animValue = Math.min(1, Math.max(0, value))
        Behavior on animValue {
            NumberAnimation { duration: Theme.mediumDuration; easing.type: Easing.OutCubic }
        }
        Component.onCompleted: animValue = Math.min(1, Math.max(0, value))

        Canvas {
            id: glowCanvas
            anchors.fill: parent
            onPaint: {
                const ctx = getContext("2d");
                ctx.reset();
                const cx = width / 2, cy = height / 2;
                const radius = (Math.min(width, height) / 2) - gaugeRoot.arcPadding;
                const startAngle = -Math.PI * 0.5;
                const endAngle = Math.PI * 1.5;
                ctx.lineCap = "round";
                if (gaugeRoot.animValue > 0) {
                    const prog = startAngle + (endAngle - startAngle) * gaugeRoot.animValue;
                    ctx.beginPath();
                    ctx.arc(cx, cy, radius, startAngle, prog);
                    ctx.strokeStyle = Qt.rgba(gaugeRoot.accentColor.r, gaugeRoot.accentColor.g, gaugeRoot.accentColor.b, 0.2);
                    ctx.lineWidth = gaugeRoot.thickness + gaugeRoot.glowExtra;
                    ctx.stroke();
                }
            }
            Connections {
                target: gaugeRoot
                function onAnimValueChanged()   { glowCanvas.requestPaint(); }
                function onAccentColorChanged() { glowCanvas.requestPaint(); }
                function onWidthChanged()       { glowCanvas.requestPaint(); }
                function onHeightChanged()      { glowCanvas.requestPaint(); }
            }
            Component.onCompleted: requestPaint()
        }

        Canvas {
            id: arcCanvas
            anchors.fill: parent
            onPaint: {
                const ctx = getContext("2d");
                ctx.reset();
                const cx = width / 2, cy = height / 2;
                const radius = (Math.min(width, height) / 2) - gaugeRoot.arcPadding;
                const startAngle = -Math.PI * 0.5;
                const endAngle = Math.PI * 1.5;
                ctx.lineCap = "round";
                ctx.beginPath();
                ctx.arc(cx, cy, radius, startAngle, endAngle);
                ctx.strokeStyle = Qt.rgba(gaugeRoot.accentColor.r, gaugeRoot.accentColor.g, gaugeRoot.accentColor.b, 0.1);
                ctx.lineWidth = gaugeRoot.thickness;
                ctx.stroke();
                if (gaugeRoot.animValue > 0) {
                    const prog = startAngle + (endAngle - startAngle) * gaugeRoot.animValue;
                    ctx.beginPath();
                    ctx.arc(cx, cy, radius, startAngle, prog);
                    ctx.strokeStyle = gaugeRoot.accentColor;
                    ctx.lineWidth = gaugeRoot.thickness;
                    ctx.stroke();
                }
            }
            Connections {
                target: gaugeRoot
                function onAnimValueChanged()   { arcCanvas.requestPaint(); }
                function onAccentColorChanged() { arcCanvas.requestPaint(); }
                function onWidthChanged()       { arcCanvas.requestPaint(); }
                function onHeightChanged()      { arcCanvas.requestPaint(); }
            }
            Component.onCompleted: requestPaint()
        }

        Column {
            anchors.centerIn: parent
            spacing: 1
            StyledText {
                text: gaugeRoot.label
                font.pixelSize: gaugeRoot.labelSize
                font.weight: Font.Bold
                color: Theme.surfaceText
                anchors.horizontalCenter: parent.horizontalCenter
            }
            StyledText {
                text: gaugeRoot.sublabel
                font.pixelSize: gaugeRoot.sublabelSize
                font.weight: Font.Medium
                color: gaugeRoot.accentColor
                anchors.horizontalCenter: parent.horizontalCenter
            }
            StyledText {
                text: gaugeRoot.detail
                font.pixelSize: gaugeRoot.detailSize
                color: gaugeRoot.detailColor
                anchors.horizontalCenter: parent.horizontalCenter
                visible: gaugeRoot.detail.length > 0
            }
        }
    }

    // ── GaugeUnit ────────────────────────────────────────────────
    // A single ring + its own subscription, so a gauge panel can pack 2 or
    // more rings side-by-side (CPU + Memory in one card, etc.). Each unit
    // takes a spec with the same per-gauge keys (`query`, `secondaryQuery`,
    // `max`, `unit`/`format`/`decimals`, `secondary*`, `title`, `actions`).
    component GaugeUnit: Item {
        id: gaugeUnit
        property var spec: ({})
        property string _subToken: ""
        property string _secondarySubToken: ""
        property real currentValue: NaN
        property real currentSecondaryValue: NaN

        readonly property real maxVal: spec.max || 100
        readonly property bool hasAction: (spec.actions || []).length > 0

        CircleGauge {
            anchors.centerIn: parent
            width: Math.min(parent.width, parent.height)
            height: width
            accentColor: root.colorOf(gaugeUnit.spec)
            detailColor: Theme.surfaceVariantText
            value: isFinite(gaugeUnit.currentValue)
                ? (gaugeUnit.currentValue / gaugeUnit.maxVal) : 0
            label: root.formatValue(gaugeUnit.spec, gaugeUnit.currentValue)
            sublabel: gaugeUnit.spec.title || ""
            detail: gaugeUnit.spec.secondaryQuery && isFinite(gaugeUnit.currentSecondaryValue)
                ? root.formatSecondary(gaugeUnit.spec, gaugeUnit.currentSecondaryValue)
                : ""
        }

        MouseArea {
            anchors.fill: parent
            enabled: gaugeUnit.hasAction
            hoverEnabled: enabled
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: root.runAction((gaugeUnit.spec.actions || [])[0], null)
        }

        Component.onCompleted: _resubscribe()
        Component.onDestruction: _unsubscribe()
        onSpecChanged: _resubscribe()

        function _unsubscribe() {
            if (_subToken) { root.unsubscribeMetric(_subToken); _subToken = ""; }
            if (_secondarySubToken) { root.unsubscribeMetric(_secondarySubToken); _secondarySubToken = ""; }
        }
        function _resubscribe() {
            _unsubscribe();
            const isDgop = spec.source === "dgop";
            // dgop panels carry no PromQL `query`; gate on source first so they
            // aren't dropped by the VM-path guard.
            if (!isDgop && !spec.query) return;
            const win = spec.window || root.dashboard.window || 300;
            const step = spec.step || root.dashboard.step || "30s";
            _subToken = root.subscribeMetric(
                { source: spec.source, query: spec.query, metric: spec.metric, field: spec.field, window: win, step: step },
                function(payload) {
                    if (payload.error) { gaugeUnit.currentValue = NaN; return; }
                    const s = payload.series || [];
                    if (s.length === 0) { gaugeUnit.currentValue = NaN; return; }
                    gaugeUnit.currentValue = root.reduceSeries(s[0].values || [], spec.reduceFunc);
                }
            );
            if (spec.secondaryQuery || spec.secondaryMetric) {
                _secondarySubToken = root.subscribeMetric(
                    { source: spec.source, query: spec.secondaryQuery, metric: spec.secondaryMetric, field: spec.secondaryField, window: win, step: step },
                    function(payload) {
                        if (payload.error) { gaugeUnit.currentSecondaryValue = NaN; return; }
                        const s = payload.series || [];
                        if (s.length === 0) { gaugeUnit.currentSecondaryValue = NaN; return; }
                        gaugeUnit.currentSecondaryValue = root.reduceSeries(s[0].values || [], spec.secondaryReduceFunc || spec.reduceFunc);
                    }
                );
            }
        }
    }

    // ── PanelCard ────────────────────────────────────────────────
    component PanelCard: Rectangle {
        id: card
        property var panel: ({})
        property real cardWidth: 240

        // For list panels, expand height when a row's action menu is open.
        readonly property int _actionsRowHeight: ((panel.actions || []).length * 22 + 6)
        width: cardWidth
        height: panel.type === "list"
            ? (44 + (panel.limit || 5) * 24 + (expandedRow >= 0 ? _actionsRowHeight : 0))
            : 116
        radius: Theme.cornerRadius
        color: Theme.surfaceContainer
        border.color: Theme.outline || Qt.rgba(0, 0, 0, 0.1)
        border.width: 1

        // Subscription bookkeeping
        property string _subToken: ""
        property real currentValue: NaN
        property var seriesValues: []
        property var listRows: []
        property string lastError: ""
        // Optional second subscription for `gauge` panels — fills the detail
        // line under the ring with whatever `secondaryQuery` resolves to.
        property string _secondarySubToken: ""
        property real currentSecondaryValue: NaN
        // Index of the row whose action menu is currently expanded, or -1.
        property int expandedRow: -1

        Component.onCompleted: _resubscribe()
        Component.onDestruction: _unsubscribe()

        // Re-subscribe if the panel definition changes (e.g. panels.json edited at runtime).
        onPanelChanged: _resubscribe()

        function _unsubscribe() {
            if (_subToken) {
                root.metricsClient.unsubscribe(_subToken);
                _subToken = "";
            }
            if (_secondarySubToken) {
                root.metricsClient.unsubscribe(_secondarySubToken);
                _secondarySubToken = "";
            }
        }

        function _resubscribe() {
            _unsubscribe();
            // Gauge panels delegate subscription to each GaugeUnit so a panel
            // with multiple rings still works.
            if (!panel || panel.type === "gauge") return;
            if (!panel.query) return;

            if (panel.instant) {
                // List panels typically use topk() which is meaningful only as an instant query.
                root.metricsClient.query({ type: "query", query: panel.query }, function(ok, error, data) {
                    if (!ok) { card.lastError = error || "query failed"; return; }
                    card.lastError = "";
                    card._consumeInstant(data);
                });
                return;
            }

            const window = panel.window || root.dashboard.window || 300;
            const step = panel.step || root.dashboard.step || "30s";
            _subToken = root.metricsClient.subscribe(
                { query: panel.query, window: window, step: step },
                function(payload) {
                    if (payload.error) { card.lastError = payload.error; return; }
                    card.lastError = "";
                    card._consumeStream(payload);
                }
            );

            if (panel.secondaryQuery) {
                _secondarySubToken = root.metricsClient.subscribe(
                    { query: panel.secondaryQuery, window: window, step: step },
                    function(payload) {
                        if (payload.error) return;
                        const s = payload.series || [];
                        if (s.length === 0) { card.currentSecondaryValue = NaN; return; }
                        card.currentSecondaryValue = root.reduceSeries(s[0].values || [], panel.secondaryReduceFunc || panel.reduceFunc);
                    }
                );
            }
        }

        function _consumeStream(payload) {
            const s = payload.series || [];
            if (s.length === 0) {
                currentValue = NaN;
                seriesValues = [];
                return;
            }
            seriesValues = s[0].values || [];
            currentValue = root.reduceSeries(seriesValues, panel.reduceFunc);
        }

        function _consumeInstant(data) {
            const result = (data && data.data && data.data.result) || [];
            const labelField = panel.labelField || "name";
            const rows = result.map(r => {
                const v = parseFloat((r.value || [])[1]);
                return {
                    label: (r.metric && r.metric[labelField]) || JSON.stringify(r.metric),
                    value: v
                };
            }).filter(r => isFinite(r.value));
            rows.sort((a, b) => b.value - a.value);
            const lim = panel.limit || rows.length;
            listRows = rows.slice(0, lim);
        }

        // ── card contents ─────────────────────────────────────────
        Column {
            anchors.fill: parent
            anchors.margins: Theme.spacingM
            spacing: Theme.spacingXS

            StyledText {
                visible: card.panel.type !== "gauge"
                height: visible ? implicitHeight : 0
                text: card.panel.title || ""
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
                width: parent.width
                elide: Text.ElideRight
            }

            // Gauge: one or more rings side-by-side. The panel may either
            // declare `gauges: [{...},{...}]` for an explicit multi-ring
            // layout (CPU+Memory in a single card) or omit it and let the
            // panel itself act as a single gauge spec (legacy single-ring).
            Item {
                visible: card.panel.type === "gauge"
                width: parent.width
                height: parent.height - parent.spacing - (parent.children[0].height || 0) - Theme.spacingXS

                RowLayout {
                    anchors.fill: parent
                    spacing: Theme.spacingS
                    Repeater {
                        model: card.panel.gauges || [card.panel]
                        delegate: GaugeUnit {
                            spec: modelData
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                        }
                    }
                }
            }

            // Stat: big number + sparkline. When the panel declares an
            // `actions:[...]` array, clicking anywhere on the stat fires the
            // first action — stats are single-valued so a one-shot drilldown
            // is the natural interaction.
            Item {
                visible: card.panel.type !== "list" && card.panel.type !== "gauge"
                width: parent.width
                height: parent.height - parent.spacing - (parent.children[0].height || 0) - Theme.spacingXS

                readonly property bool hasAction: (card.panel.actions || []).length > 0

                StyledText {
                    text: card.lastError ? "err" : root.formatValue(card.panel, card.currentValue)
                    font.pixelSize: Theme.fontSizeLarge + 6
                    font.weight: Font.Bold
                    color: card.lastError ? Theme.error : root.colorOf(card.panel)
                    anchors.left: parent.left
                    anchors.top: parent.top
                }

                MK.Sparkline {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width * 0.55
                    height: 28
                    values: card.seriesValues
                    color: root.colorOf(card.panel)
                }

                MouseArea {
                    anchors.fill: parent
                    enabled: parent.hasAction
                    hoverEnabled: enabled
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: root.runAction((card.panel.actions || [])[0], null)
                }
            }

            // List: rows of label + value with a thin progress underline.
            // listRows is sorted desc in _consumeInstant, so listRows[0].value
            // is the max — bars normalize to it.
            //
            // When the panel declares `actions:[...]`, a row click toggles a
            // small action menu *underneath that row only* — the rest of the
            // list stays in place, so users can see what they're acting on.
            Column {
                visible: card.panel.type === "list"
                width: parent.width
                spacing: 4

                Repeater {
                    model: card.listRows
                    delegate: Column {
                        id: rowItem
                        width: parent.width
                        spacing: 2
                        readonly property int rowIndex: index
                        readonly property bool hasActions: (card.panel.actions || []).length > 0
                        readonly property bool isExpanded: card.expandedRow === index

                        Item {
                            width: parent.width
                            height: 16

                            StyledText {
                                id: valueText
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.formatValue(card.panel, modelData.value)
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceVariantText
                            }
                            StyledText {
                                anchors.left: parent.left
                                anchors.right: valueText.left
                                anchors.rightMargin: Theme.spacingS
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.label
                                font.pixelSize: Theme.fontSizeSmall
                                color: rowItem.isExpanded ? root.colorOf(card.panel) : Theme.surfaceText
                                elide: Text.ElideRight
                                wrapMode: Text.NoWrap
                                maximumLineCount: 1
                            }

                            MouseArea {
                                anchors.fill: parent
                                enabled: rowItem.hasActions
                                hoverEnabled: enabled
                                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                onClicked: card.expandedRow = rowItem.isExpanded ? -1 : rowItem.rowIndex
                            }
                        }

                        Rectangle {
                            readonly property real maxVal: card.listRows.length > 0 ? card.listRows[0].value : 1
                            width: parent.width * Math.min(1, modelData.value / Math.max(0.0001, maxVal))
                            height: 2
                            radius: 1
                            color: Qt.rgba(root.colorOf(card.panel).r, root.colorOf(card.panel).g, root.colorOf(card.panel).b, 0.55)
                        }

                        Column {
                            visible: rowItem.isExpanded
                            width: parent.width
                            spacing: 2
                            topPadding: 2

                            Repeater {
                                model: rowItem.isExpanded ? (card.panel.actions || []) : []
                                delegate: Rectangle {
                                    id: menuItem
                                    // For `confirm: true` actions, the first click sets `armed`
                                    // (icon → warning, text → "Confirm <label>", bg → error tint);
                                    // a second click within the same expansion runs it. Reopening
                                    // the menu rebuilds the delegate, which resets `armed` to false.
                                    property bool armed: false

                                    width: parent.width
                                    height: 20
                                    radius: Theme.cornerRadiusSmall || 4
                                    color: menuItem.armed
                                        ? Qt.rgba(Theme.error.r, Theme.error.g, Theme.error.b, 0.18)
                                        : (actionHover.containsMouse
                                            ? (Theme.surfaceContainerHighest || Theme.surfaceVariant)
                                            : "transparent")

                                    Row {
                                        anchors.fill: parent
                                        anchors.leftMargin: Theme.spacingS
                                        anchors.rightMargin: Theme.spacingS
                                        spacing: Theme.spacingS
                                        DankIcon {
                                            anchors.verticalCenter: parent.verticalCenter
                                            name: menuItem.armed ? "warning" : (modelData.icon || "play_arrow")
                                            size: 14
                                            color: menuItem.armed ? Theme.error : Theme.surfaceVariantText
                                        }
                                        StyledText {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: menuItem.armed
                                                ? ("Confirm " + (modelData.label || "action"))
                                                : (modelData.label || "(action)")
                                            font.pixelSize: Theme.fontSizeSmall
                                            color: menuItem.armed ? Theme.error : Theme.surfaceText
                                        }
                                    }

                                    MouseArea {
                                        id: actionHover
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            if (modelData.confirm && !menuItem.armed) {
                                                menuItem.armed = true;
                                                return;
                                            }
                                            root.runAction(modelData, card.listRows[rowItem.rowIndex]);
                                            card.expandedRow = -1;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    Component.onCompleted: {
        console.info("miniGrafana: ready, config=" + _userConfigPath());
    }
}
