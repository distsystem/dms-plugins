pragma Singleton
pragma ComponentBehavior: Bound
/*
 * PowerService — observation + control wrapper around `power-ctl`.
 *
 * The plugin talks to a single CLI contract: `power-ctl status` returns a
 * JSON snapshot, `set/reset` mutate TDP, and `supports` is a one-shot
 * capability probe. All shell-outs go through DMS's debounced `Proc.runCommand`
 * so a frenzy of slider drags or popout refreshes coalesces to one fork.
 *
 * `set`, `reset`, and `pstate` are routed through `sudo -n` — the installer
 * lays down a NOPASSWD rule scoped to those argv forms, so no prompt is needed.
 */
import QtQuick
import Quickshell
import qs.Common

Item {
    id: root

    // --- Capability ---------------------------------------------------------
    property bool supports: false
    property bool supportsProbed: false

    // --- Live snapshot (populated by refresh()) -----------------------------
    property real battW: 0          // ±W; <0 = discharging
    property real pkgW: 0           // package power; 0 when RAPL is locked
    property real tctlC: 0          // CPU die (Tctl)
    property real cpuFreqAvg: 0     // MHz; mean across cpufreq policies
    property real cpuFreqMax: 0     // MHz; highest-boosting core
    property int  batCapacity: 0    // 0..100
    property string batStatus: ""   // "Charging" | "Discharging" | "Not charging" | ...
    property string batName: ""     // BAT0 / BAT1
    property real batHealth: 0      // 0..100; energy_full / energy_full_design. 0 = unknown
    property var currentTdp: null   // {stapm, slow, fast} or null when uncapped
    property var limits: ({         // device clamp from the CLI
        stapm: {min: 4, max: 120},
        slow:  {min: 4, max: 120},
        fast:  {min: 4, max: 120},
    })
    property string profileCurrent: ""        // /sys/firmware/acpi/platform_profile
    property var profileChoices: []           // platform_profile_choices (e.g. quiet/balanced/performance)
    property string pstateCurrent: ""         // amd_pstate driver mode: active/guided/passive
    property var pstateChoices: []            // fixed [active, guided, passive] on amd_pstate hosts; [] elsewhere

    // --- Polling cadence ----------------------------------------------------
    // 2s keeps the bar pill responsive without forking Python ten times a sec.
    // Popout-open consumers can bump this transiently if they want sub-second
    // updates while visible.
    property int pollIntervalMs: 2000

    Timer {
        interval: root.pollIntervalMs
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.refresh()
    }

    Component.onCompleted: root.probeSupports()

    // --- Public API ---------------------------------------------------------

    function probeSupports() {
        Proc.runCommand("powerControl.supports",
            ["power-ctl", "supports"],
            (_stdout, ec) => {
                root.supports = (ec === 0);
                root.supportsProbed = true;
            });
    }

    function refresh() {
        Proc.runCommand("powerControl.status",
            ["power-ctl", "status"],
            (stdout, ec) => {
                if (ec !== 0 || !stdout) return;
                let data;
                try { data = JSON.parse(stdout); }
                catch (e) { console.warn("powerControl: status parse:", e.message); return; }
                root.battW = (typeof data.batt_w === "number") ? data.batt_w : 0;
                root.pkgW  = (typeof data.pkg_w  === "number") ? data.pkg_w  : 0;
                root.tctlC = (typeof data.tctl_c === "number") ? data.tctl_c : 0;
                if (data.cpu_freq) {
                    root.cpuFreqAvg = (typeof data.cpu_freq.avg === "number") ? data.cpu_freq.avg : 0;
                    root.cpuFreqMax = (typeof data.cpu_freq.max === "number") ? data.cpu_freq.max : 0;
                } else {
                    root.cpuFreqAvg = 0;
                    root.cpuFreqMax = 0;
                }
                if (data.battery) {
                    root.batCapacity = data.battery.capacity || 0;
                    root.batStatus   = data.battery.status   || "";
                    root.batName     = data.battery.name     || "";
                    root.batHealth   = (typeof data.battery.health === "number") ? data.battery.health : 0;
                }
                root.currentTdp = data.tdp || null;
                if (data.limits) root.limits = data.limits;
                if (data.platform_profile) {
                    root.profileCurrent = data.platform_profile.current || "";
                    root.profileChoices = data.platform_profile.choices || [];
                } else {
                    root.profileCurrent = "";
                    root.profileChoices = [];
                }
                if (data.pstate) {
                    root.pstateCurrent = data.pstate.current || "";
                    root.pstateChoices = data.pstate.choices || [];
                } else {
                    root.pstateCurrent = "";
                    root.pstateChoices = [];
                }
            });
    }

    function setProfile(name, done) {
        Proc.runCommand("powerControl.profile",
            ["power-ctl", "profile", name],
            (stdout, ec) => {
                if (ec === 0) root.refresh();
                if (typeof done === "function") done(ec === 0, stdout);
            });
    }

    // amd_pstate driver mode — writes a root-only sysfs attr, so routed through
    // `sudo -n` (NOPASSWD rule scoped to the three modes), unlike setProfile
    // which ppd grants via polkit.
    function setPstate(mode, done) {
        const argv = ["sudo", "-n", "power-ctl", "pstate", mode];
        Proc.runCommand("powerControl.pstate", argv, (stdout, ec) => {
            if (ec === 0) root.refresh();
            if (typeof done === "function") done(ec === 0, stdout);
        });
    }

    function setTdp(stapm, slow, fast, done) {
        const argv = ["sudo", "-n", "power-ctl", "set",
                      String(stapm), String(slow), String(fast)];
        Proc.runCommand("powerControl.set", argv, (stdout, ec) => {
            if (ec === 0) root.refresh();
            if (typeof done === "function") done(ec === 0, stdout);
        });
    }

    function resetTdp(done) {
        const argv = ["sudo", "-n", "power-ctl", "reset"];
        Proc.runCommand("powerControl.reset", argv, (stdout, ec) => {
            if (ec === 0) root.refresh();
            if (typeof done === "function") done(ec === 0, stdout);
        });
    }

    // --- Formatting helpers (used by widget + popout) -----------------------

    function formatWatts(w) {
        if (!isFinite(w)) return "—";
        const abs = Math.abs(w);
        const sign = w > 0 ? "+" : (w < 0 ? "−" : "");
        return sign + abs.toFixed(1) + " W";
    }

    // Mean / max core clock as "3.0 / 5.1 GHz". "—" when no cpufreq reading.
    function formatCpuFreq() {
        if (cpuFreqAvg <= 0) return "—";
        return (cpuFreqAvg / 1000).toFixed(1) + " / " + (cpuFreqMax / 1000).toFixed(1) + " GHz";
    }

    // Capacity-to-icon ladder, tracking DMS's built-in BatteryService so the
    // pill steps through the same icons as the stock battery widget;
    // battery_alert (≤15%) is the one divergence, pairing with the error tint
    // chargeColor() applies at the same cutoff.
    function levelIcon(cap) {
        if (cap >= 95) return "battery_full";
        if (cap >= 85) return "battery_6_bar";
        if (cap >= 70) return "battery_5_bar";
        if (cap >= 55) return "battery_4_bar";
        if (cap >= 40) return "battery_3_bar";
        if (cap >= 25) return "battery_2_bar";
        if (cap > 15)  return "battery_1_bar";
        return "battery_alert";
    }

    // Charging shows the charge glyph; otherwise (discharging or idle, e.g. a
    // charge-limited "Not charging" plateau) the icon reflects capacity rather
    // than a generic full-looking battery_std.
    function chargeIcon() {
        if (battW > 0.5) return "battery_charging_full";
        return levelIcon(batCapacity);
    }

    function chargeColor(theme) {
        // theme is a Theme handle passed from the QML caller (so we don't
        // hard-import Theme here and tangle the singleton with widget theming).
        if (battW > 0.5)  return theme.primary;
        if (battW < -0.5) return (batCapacity <= 15) ? theme.error : theme.surfaceText;
        return theme.surfaceVariantText;
    }
}
