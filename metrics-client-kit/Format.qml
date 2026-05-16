/*
 * Format helpers for metric values. Use as a non-singleton QtObject:
 *
 *   import "lib/metrics-client-kit" as MK
 *   readonly property MK.Format fmt: MK.Format {}
 *   text: fmt.bytes(payload.series[0].values[last][1])
 */
import QtQuick

QtObject {
    function bytes(n) {
        if (n === null || n === undefined || !isFinite(n)) return "—";
        const units = ["B", "K", "M", "G", "T"];
        let i = 0;
        let v = Math.abs(n);
        while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
        const sign = n < 0 ? "-" : "";
        return sign + (v >= 100 ? v.toFixed(0) : v >= 10 ? v.toFixed(1) : v.toFixed(2)) + units[i];
    }

    function percent(ratio, digits) {
        if (ratio === null || ratio === undefined || !isFinite(ratio)) return "—";
        const d = (digits === undefined) ? 1 : digits;
        return (ratio * 100).toFixed(d) + "%";
    }

    function rate(persec, unit) {
        if (persec === null || persec === undefined || !isFinite(persec)) return "—";
        const u = unit || "/s";
        if (Math.abs(persec) < 1) return persec.toFixed(3) + u;
        if (Math.abs(persec) < 100) return persec.toFixed(2) + u;
        return persec.toFixed(0) + u;
    }

    function lastValue(series) {
        if (!series || !series.length || !series[0].values || !series[0].values.length) return null;
        const vals = series[0].values;
        return vals[vals.length - 1][1];
    }
}
