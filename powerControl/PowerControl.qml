/*
 * powerControl — DankBar pill + popout for battery wattage and AMD APU TDP.
 *
 * Bar pill: signed charge/discharge wattage (positive = charging, negative =
 * discharging) with a battery-level icon. Click opens the popout.
 *
 * Popout: battery row, instantaneous package power + die temperature, then —
 * when PowerService.supports is true — a TDP control panel with one preset
 * row, three sliders bound to {stapm, slow, fast}, and Apply / Reset actions.
 *
 * Backend contract lives in `power-ctl` (powerControl/backend/). All
 * state and IPC go through the sibling `PowerService` singleton.
 */
import QtQuick
import Quickshell
import qs.Common
import qs.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    popoutWidth: 420
    popoutHeight: 540

    // TDP presets surfaced as quick-set buttons. Numbers track hhd-style
    // mobile-Ryzen profiles: ECO sits well under Quiet's stapm, PERF leaves
    // headroom for asusd platform-profile to keep operating.
    readonly property var presets: [
        { label: "Eco",      stapm:  8, slow: 12, fast: 15 },
        { label: "Balanced", stapm: 15, slow: 20, fast: 25 },
        { label: "Perf",     stapm: 25, slow: 35, fast: 45 },
    ]

    // platform_profile button labels — bilingual based on session locale.
    // Falls back to the kernel-native name for any profile we don't know.
    readonly property bool _isZhLocale: {
        const lang = (Quickshell.env("LC_ALL") || Quickshell.env("LANG") || "").toLowerCase();
        return lang.startsWith("zh");
    }
    readonly property var _profileLabels: _isZhLocale
        ? { "quiet": "省电", "low-power": "省电", "balanced": "平衡", "performance": "性能" }
        : { "quiet": "Quiet", "low-power": "Low Power", "balanced": "Balanced", "performance": "Performance" }
    function profileLabel(name) { return _profileLabels[name] || name; }

    // P-state driver mode is a kernel-level concept; the native term (Active /
    // Guided / Passive) reads clearer than any translation, so just title-case.
    function pstateLabel(name) { return name.charAt(0).toUpperCase() + name.slice(1); }

    // Bar pill ----------------------------------------------------------------

    // Pill font size mirrors the built-in CPU/RAM widgets (Theme.barTextSize)
    // so the text tracks bar thickness / font-scale changes instead of freezing
    // at a fixed size — and we leave weight at Theme.fontWeight to match them.
    readonly property real _pillFontSize: Theme.barTextSize(barThickness, barConfig?.fontScale, barConfig?.maximizeWidgetText)

    // Watts shown on the pill = source-side power, signed by charge direction:
    //   discharging (battW < 0): −|battW| — battery feeds the whole system, so
    //     the magnitude is exact total draw (display, SSD, peripherals included);
    //   charging (battW > 0): +(battW + pkgW) — lower-bound estimate of adapter
    //     output (charge rate + SoC draw); no real adapter sensor exists
    //     (AC0 is on/off only), so it undercounts non-SoC loads by a few watts;
    //   idle (battW ≈ 0): pkgW, unsigned (neither charging nor draining).
    // "" when nothing reads.
    function _pillWatts() {
        if (PowerService.battW < -0.5) {
            const out = Math.round(Math.abs(PowerService.battW));
            return out > 0 ? "−" + out + "W" : "";
        }
        const w = Math.round(PowerService.battW + PowerService.pkgW);
        if (w <= 0)
            return "";
        return (PowerService.battW > 0.5 ? "+" : "") + w + "W";
    }

    // Bar pill text: capacity then the chosen watt figure, space-joined and
    // compact — e.g. "78% 18W". Either half is dropped when unavailable; "—"
    // when neither is present.
    function _pillText() {
        const cap = PowerService.batCapacity > 0 ? PowerService.batCapacity + "%" : "";
        return [cap, root._pillWatts()].filter(s => s.length > 0).join(" ") || "—";
    }

    horizontalBarPill: Component {
        Row {
            spacing: Theme.spacingXS
            rightPadding: Theme.spacingS

            DankIcon {
                name: PowerService.chargeIcon()
                size: Theme.fontSizeMedium
                color: PowerService.chargeColor(Theme)
                anchors.verticalCenter: parent.verticalCenter
            }

            StyledText {
                text: root._pillText()
                font.pixelSize: root._pillFontSize
                color: PowerService.chargeColor(Theme)
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    verticalBarPill: Component {
        Column {
            spacing: Theme.spacingXS

            DankIcon {
                name: PowerService.chargeIcon()
                size: Theme.fontSizeMedium
                color: PowerService.chargeColor(Theme)
                anchors.horizontalCenter: parent.horizontalCenter
            }

            StyledText {
                text: PowerService.batCapacity > 0 ? (PowerService.batCapacity + "%") : ""
                visible: text !== ""
                font.pixelSize: root._pillFontSize
                color: PowerService.chargeColor(Theme)
                anchors.horizontalCenter: parent.horizontalCenter
            }

            StyledText {
                text: root._pillWatts()
                visible: text !== ""
                font.pixelSize: root._pillFontSize
                color: PowerService.chargeColor(Theme)
                anchors.horizontalCenter: parent.horizontalCenter
            }
        }
    }

    // Popout ------------------------------------------------------------------

    popoutContent: Component {
        FocusScope {
            id: popout
            implicitWidth: popoutColumn.implicitWidth
            implicitHeight: popoutColumn.implicitHeight
            focus: true

            // Editable TDP targets — initialised from the current state, then
            // owned by the sliders until Apply.
            property int stapmDraft: PowerService.currentTdp ? PowerService.currentTdp.stapm : 25
            property int slowDraft:  PowerService.currentTdp ? PowerService.currentTdp.slow  : 30
            property int fastDraft:  PowerService.currentTdp ? PowerService.currentTdp.fast  : 35

            // True when the sliders show a value the backend hasn't acked yet.
            // Uncapped (currentTdp === null) → any draft is a pending cap.
            readonly property bool hasDraftChanges:
                !PowerService.currentTdp
                || stapmDraft !== PowerService.currentTdp.stapm
                || slowDraft  !== PowerService.currentTdp.slow
                || fastDraft  !== PowerService.currentTdp.fast

            // Briefly latches true right after a successful set so the popout
            // shows a "✓ applied" tick without depending on the 2s status poll.
            property bool justApplied: false
            Timer {
                id: ackTimer
                interval: 1600
                onTriggered: popout.justApplied = false
            }

            // When the backend pushes a new TDP (post-Apply / external reset),
            // sync the drafts so the sliders track reality on next open.
            // Skip the sync while the user is mid-drag of any slider, otherwise
            // a stale poll would yank the thumb back to the applied value.
            Connections {
                target: PowerService
                function onCurrentTdpChanged() {
                    if (!PowerService.currentTdp) return;
                    if (stapmSlider.isDragging || slowSlider.isDragging || fastSlider.isDragging)
                        return;
                    popout.stapmDraft = PowerService.currentTdp.stapm;
                    popout.slowDraft  = PowerService.currentTdp.slow;
                    popout.fastDraft  = PowerService.currentTdp.fast;
                }
            }

            function _ack(ok) {
                if (!ok) return;
                popout.justApplied = true;
                ackTimer.restart();
            }
            function applyDrafts() {
                PowerService.setTdp(popout.stapmDraft, popout.slowDraft, popout.fastDraft, _ack);
            }
            function applyPreset(p) {
                popout.stapmDraft = p.stapm;
                popout.slowDraft  = p.slow;
                popout.fastDraft  = p.fast;
                PowerService.setTdp(p.stapm, p.slow, p.fast, _ack);
            }
            function resetCap() {
                PowerService.resetTdp(_ack);
            }

            Column {
                id: popoutColumn
                width: parent.width
                spacing: Theme.spacingM
                padding: Theme.spacingM

                // Battery header
                Row {
                    width: parent.width - Theme.spacingM * 2
                    spacing: Theme.spacingM

                    DankIcon {
                        name: PowerService.chargeIcon()
                        size: 32
                        color: PowerService.chargeColor(Theme)
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Column {
                        spacing: 2
                        anchors.verticalCenter: parent.verticalCenter

                        StyledText {
                            text: (PowerService.batName || "battery") + " · "
                                + PowerService.batCapacity + "%"
                                + (PowerService.batStatus ? " · " + PowerService.batStatus : "")
                            font.pixelSize: Theme.fontSizeMedium
                            font.weight: Font.Medium
                            color: Theme.surfaceText
                        }

                        StyledText {
                            text: {
                                const w = PowerService.formatWatts(PowerService.battW);
                                return PowerService.batHealth > 0
                                    ? w + " · " + PowerService.batHealth + "% health"
                                    : w + " at the battery";
                            }
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceVariantText
                        }
                    }
                }

                // Quick stats row (package / temperature)
                Row {
                    width: parent.width - Theme.spacingM * 2
                    spacing: Theme.spacingL

                    Column {
                        spacing: 2
                        StyledText {
                            text: "Package"
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceVariantText
                        }
                        StyledText {
                            text: PowerService.pkgW > 0
                                ? PowerService.pkgW.toFixed(1) + " W"
                                : "—"
                            font.pixelSize: Theme.fontSizeLarge
                            font.weight: Font.Bold
                            color: Theme.surfaceText
                        }
                    }

                    Column {
                        spacing: 2
                        StyledText {
                            text: "Tctl"
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceVariantText
                        }
                        StyledText {
                            text: PowerService.tctlC > 0
                                ? PowerService.tctlC.toFixed(0) + " °C"
                                : "—"
                            font.pixelSize: Theme.fontSizeLarge
                            font.weight: Font.Bold
                            color: PowerService.tctlC >= 85 ? Theme.error
                                 : PowerService.tctlC >= 70 ? Theme.warning || Theme.tertiary
                                 : Theme.surfaceText
                        }
                    }

                    Column {
                        spacing: 2
                        StyledText {
                            text: "Clock"
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceVariantText
                        }
                        StyledText {
                            text: PowerService.formatCpuFreq()
                            font.pixelSize: Theme.fontSizeLarge
                            font.weight: Font.Bold
                            color: Theme.surfaceText
                        }
                    }
                }

                // Divider between observation and control. Suppressed when
                // neither control section has anything to render (rare; usually
                // platform_profile is present even on non-AMD hosts).
                Rectangle {
                    width: parent.width - Theme.spacingM * 2
                    height: 1
                    color: Theme.outline
                    opacity: 0.4
                    visible: PowerService.supports || PowerService.profileChoices.length > 0
                        || PowerService.pstateChoices.length > 0
                }

                // Power profile selector — driven by kernel platform_profile via
                // power-profiles-daemon (no sudo needed). Independent of AMD/ALIB
                // support; any host with /sys/firmware/acpi/platform_profile lights
                // it up.
                Column {
                    width: parent.width - Theme.spacingM * 2
                    spacing: Theme.spacingS
                    visible: PowerService.profileChoices.length > 0

                    StyledText {
                        text: root._isZhLocale ? "电源模式" : "Power profile"
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.Medium
                        color: Theme.surfaceText
                    }

                    Row {
                        width: parent.width
                        spacing: Theme.spacingS

                        Repeater {
                            model: PowerService.profileChoices
                            delegate: Rectangle {
                                required property string modelData
                                readonly property bool active: modelData === PowerService.profileCurrent
                                width: (parent.width - Theme.spacingS * (PowerService.profileChoices.length - 1))
                                    / PowerService.profileChoices.length
                                height: 36
                                radius: Theme.cornerRadius / 2
                                color: active
                                    ? Theme.primary
                                    : (profMa.containsMouse
                                        ? Theme.withAlpha(Theme.primary, 0.18)
                                        : Theme.withAlpha(Theme.surfaceVariant, 0.55))
                                border.color: active
                                    ? Theme.primary
                                    : Theme.withAlpha(Theme.primary, 0.3)
                                border.width: 1

                                Row {
                                    anchors.centerIn: parent
                                    spacing: Theme.spacingXS

                                    DankIcon {
                                        name: "check"
                                        size: Theme.fontSizeSmall
                                        color: Theme.onPrimary || "white"
                                        visible: parent.parent.active
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                    StyledText {
                                        text: root.profileLabel(modelData)
                                        font.pixelSize: Theme.fontSizeMedium
                                        color: parent.parent.active
                                            ? (Theme.onPrimary || "white")
                                            : Theme.surfaceText
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                MouseArea {
                                    id: profMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: !parent.active
                                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                    onClicked: PowerService.setProfile(parent.modelData, popout._ack)
                                }
                            }
                        }
                    }
                }

                // CPU P-state driver mode — amd_pstate active/guided/passive.
                // Orthogonal to the power profile above: ppd never touches the
                // amd_pstate/status knob, so both selectors coexist. Runtime
                // only — the kernel cmdline default reasserts on reboot.
                Column {
                    width: parent.width - Theme.spacingM * 2
                    spacing: Theme.spacingS
                    visible: PowerService.pstateChoices.length > 0

                    StyledText {
                        text: root._isZhLocale ? "P-state 模式" : "P-state mode"
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.Medium
                        color: Theme.surfaceText
                    }

                    Row {
                        width: parent.width
                        spacing: Theme.spacingS

                        Repeater {
                            model: PowerService.pstateChoices
                            delegate: Rectangle {
                                required property string modelData
                                readonly property bool active: modelData === PowerService.pstateCurrent
                                width: (parent.width - Theme.spacingS * (PowerService.pstateChoices.length - 1))
                                    / PowerService.pstateChoices.length
                                height: 36
                                radius: Theme.cornerRadius / 2
                                color: active
                                    ? Theme.primary
                                    : (pstateMa.containsMouse
                                        ? Theme.withAlpha(Theme.primary, 0.18)
                                        : Theme.withAlpha(Theme.surfaceVariant, 0.55))
                                border.color: active
                                    ? Theme.primary
                                    : Theme.withAlpha(Theme.primary, 0.3)
                                border.width: 1

                                Row {
                                    anchors.centerIn: parent
                                    spacing: Theme.spacingXS

                                    DankIcon {
                                        name: "check"
                                        size: Theme.fontSizeSmall
                                        color: Theme.onPrimary || "white"
                                        visible: parent.parent.active
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                    StyledText {
                                        text: root.pstateLabel(modelData)
                                        font.pixelSize: Theme.fontSizeMedium
                                        color: parent.parent.active
                                            ? (Theme.onPrimary || "white")
                                            : Theme.surfaceText
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                MouseArea {
                                    id: pstateMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: !parent.active
                                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                    onClicked: PowerService.setPstate(parent.modelData, popout._ack)
                                }
                            }
                        }
                    }
                }

                // TDP control — present only when the backend says supports=true.
                Column {
                    width: parent.width - Theme.spacingM * 2
                    spacing: Theme.spacingS
                    visible: PowerService.supports

                    // Header row: left = "TDP cap" + small live-state hint
                    // (✓ applied / • unsaved / blank); right-aligned = the
                    // currently-applied triple. Right side is positioned by
                    // anchoring to the row's right edge so it tracks the
                    // popout width without manual width math.
                    Item {
                        width: parent.width
                        height: tdpHeaderRow.height

                        Row {
                            id: tdpHeaderRow
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Theme.spacingS

                            StyledText {
                                text: "TDP cap"
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.Medium
                                color: Theme.surfaceText
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            StyledText {
                                text: popout.justApplied ? "✓ applied"
                                    : popout.hasDraftChanges ? "• unsaved changes"
                                    : ""
                                font.pixelSize: Theme.fontSizeSmall
                                color: popout.justApplied ? (Theme.success || Theme.primary)
                                    : Theme.surfaceVariantText
                                anchors.verticalCenter: parent.verticalCenter
                                visible: text !== ""
                            }
                        }

                        StyledText {
                            text: PowerService.currentTdp
                                ? ("applied " + PowerService.currentTdp.stapm + "/"
                                   + PowerService.currentTdp.slow + "/"
                                   + PowerService.currentTdp.fast + " W")
                                : "uncapped"
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceVariantText
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    // Preset row
                    Row {
                        width: parent.width
                        spacing: Theme.spacingS

                        Repeater {
                            model: root.presets
                            delegate: Rectangle {
                                required property var modelData
                                width: (parent.width - Theme.spacingS * 3) / 4
                                height: 32
                                radius: Theme.cornerRadius / 2
                                color: presetMa.containsMouse
                                    ? Theme.withAlpha(Theme.primary, 0.18)
                                    : Theme.withAlpha(Theme.surfaceVariant, 0.55)
                                border.color: Theme.withAlpha(Theme.primary, 0.3)
                                border.width: 1

                                StyledText {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.surfaceText
                                }

                                MouseArea {
                                    id: presetMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: popout.applyPreset(modelData)
                                }
                            }
                        }

                        Rectangle {
                            width: (parent.width - Theme.spacingS * 3) / 4
                            height: 32
                            radius: Theme.cornerRadius / 2
                            color: resetMa.containsMouse
                                ? Theme.withAlpha(Theme.error, 0.18)
                                : Theme.withAlpha(Theme.surfaceVariant, 0.55)
                            border.color: Theme.withAlpha(Theme.error, 0.35)
                            border.width: 1

                            StyledText {
                                anchors.centerIn: parent
                                text: "Reset"
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceText
                            }

                            MouseArea {
                                id: resetMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: popout.resetCap()
                            }
                        }
                    }

                    // Sliders — drafts only; Apply commits.
                    DankSlider {
                        id: stapmSlider
                        width: parent.width
                        leftIcon: "battery_saver"
                        rightIcon: "speed"
                        unit: "W"
                        minimum: PowerService.limits.stapm.min
                        maximum: 60
                        value: popout.stapmDraft
                        onSliderValueChanged: v => popout.stapmDraft = v
                    }
                    StyledText {
                        text: "STAPM (sustained, " + popout.stapmDraft + "W)"
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }

                    DankSlider {
                        id: slowSlider
                        width: parent.width
                        leftIcon: "battery_saver"
                        rightIcon: "speed"
                        unit: "W"
                        minimum: PowerService.limits.slow.min
                        maximum: 80
                        value: popout.slowDraft
                        onSliderValueChanged: v => popout.slowDraft = v
                    }
                    StyledText {
                        text: "Slow PPT (mid-window, " + popout.slowDraft + "W)"
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }

                    DankSlider {
                        id: fastSlider
                        width: parent.width
                        leftIcon: "battery_saver"
                        rightIcon: "speed"
                        unit: "W"
                        minimum: PowerService.limits.fast.min
                        maximum: 100
                        value: popout.fastDraft
                        onSliderValueChanged: v => popout.fastDraft = v
                    }
                    StyledText {
                        text: "Fast PPT (burst, " + popout.fastDraft + "W)"
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }

                    // Apply button: bright + actionable only when drafts diverge
                    // from the applied state; muted-with-tick after a successful
                    // commit; muted-no-tick when in sync (clicks ignored).
                    Rectangle {
                        width: parent.width
                        height: 36
                        radius: Theme.cornerRadius / 2

                        readonly property bool active: popout.hasDraftChanges
                        color: active
                            ? (applyMa.containsMouse ? Theme.primary
                                                     : Theme.withAlpha(Theme.primary, 0.85))
                            : Theme.withAlpha(Theme.surfaceVariant, 0.55)
                        border.width: active ? 0 : 1
                        border.color: Theme.outline

                        StyledText {
                            anchors.centerIn: parent
                            text: popout.justApplied
                                ? ("✓ applied " + popout.stapmDraft + "/"
                                   + popout.slowDraft + "/" + popout.fastDraft + " W")
                                : popout.hasDraftChanges
                                    ? ("Apply " + popout.stapmDraft + "/"
                                       + popout.slowDraft + "/" + popout.fastDraft + " W")
                                    : "in sync"
                            font.pixelSize: Theme.fontSizeMedium
                            font.weight: Font.Medium
                            color: parent.active
                                ? (Theme.onPrimary || "white")
                                : Theme.surfaceVariantText
                        }

                        MouseArea {
                            id: applyMa
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: popout.hasDraftChanges
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: popout.applyDrafts()
                        }
                    }
                }

                // Fallback message when no AMD/ALIB backend is present.
                Column {
                    width: parent.width - Theme.spacingM * 2
                    spacing: Theme.spacingXS
                    visible: PowerService.supportsProbed && !PowerService.supports

                    StyledText {
                        text: "TDP control unavailable"
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.Medium
                        color: Theme.surfaceVariantText
                    }
                    StyledText {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: "power-ctl reports no ACPI ALIB path. Observation-only mode; install the power-ctl package (makepkg -si in powerControl/backend) on an AMD APU host to enable controls."
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }
                }
            }
        }
    }
}
