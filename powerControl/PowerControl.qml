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
 * Backend contract lives in `dot-power-ctl` (system/amd-tdp/ in dot). All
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
    popoutHeight: 480

    // TDP presets surfaced as quick-set buttons. Numbers track hhd-style
    // mobile-Ryzen profiles: ECO sits well under Quiet's stapm, PERF leaves
    // headroom for asusd platform-profile to keep operating.
    readonly property var presets: [
        { label: "Eco",      stapm:  8, slow: 12, fast: 15 },
        { label: "Balanced", stapm: 15, slow: 20, fast: 25 },
        { label: "Perf",     stapm: 25, slow: 35, fast: 45 },
    ]

    // Bar pill ----------------------------------------------------------------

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
                text: PowerService.formatWatts(PowerService.battW)
                font.pixelSize: Theme.fontSizeSmall
                font.weight: Font.Medium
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
                text: PowerService.formatWatts(PowerService.battW)
                font.pixelSize: Theme.fontSizeSmall
                font.weight: Font.Medium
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
                            text: PowerService.formatWatts(PowerService.battW)
                                + " at the battery"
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
                }

                // Divider between observation and control.
                Rectangle {
                    width: parent.width - Theme.spacingM * 2
                    height: 1
                    color: Theme.outline
                    opacity: 0.4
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
                        text: "dot-power-ctl reports no ACPI ALIB path. Observation-only mode; install the system/amd-tdp module on an AMD APU host to enable controls."
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }
                }
            }
        }
    }
}
