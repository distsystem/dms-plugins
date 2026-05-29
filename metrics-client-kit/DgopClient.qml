/*
 * DgopClient — local "top" path, API-compatible with MetricsClient.
 *
 * Where MetricsClient pulls time series from VictoriaMetrics (the "grafana"
 * path: history / aggregation / trends, ~30s stale), DgopClient reads the
 * machine's *live* stats straight off the DMS DgopService singleton (the
 * "top" path: ~3s fresh, no scrape/query/rate lag).
 *
 * It mirrors MetricsClient's subscribe/unsubscribe signature and reshapes
 * the instantaneous scalar into the same payload as the hub bus —
 *   { subId, series:[{ labels, values:[[ts, num]] }], error, lastUpdate }
 * — so consumers (reduceSeries, gauges, sparkline) need no change.
 *
 * A panel opts in via the spec:  { source:"dgop", metric:"cpu", field:"total" }
 *   metric → which DgopService module to addRef (cpu | memory)
 *   field  → which scalar to read off it (see _read below)
 *
 * DgopService is ref-counted and only samples while something is subscribed,
 * so addRef on subscribe / removeRef on unsubscribe is mandatory — without it
 * the properties stay at 0.
 */
import QtQuick
import qs.Services

QtObject {
    id: dgop

    property int _counter: 0
    property var _subs: ({})          // token → { spec, cb, modules }
    property bool _emitScheduled: false

    // metric → dgop module(s) to keep sampled while subscribed.
    function _modulesFor(metric) {
        switch (metric) {
            case "cpu":    return ["cpu"];
            case "memory": return ["memory"];
            default:       return [];
        }
    }

    // Read the current scalar for a spec off DgopService. NaN ⇒ unknown field.
    function _read(spec) {
        const field = spec.field || "total";
        switch (spec.metric) {
            case "cpu":
                if (field === "temperature") return DgopService.cpuTemperature;
                if (field === "frequency")   return DgopService.cpuFrequency;
                return DgopService.cpuUsage;                    // total %
            case "memory":
                if (field === "usedMB")     return DgopService.usedMemoryMB;
                if (field === "totalMB")    return DgopService.totalMemoryMB;
                if (field === "usedBytes")  return DgopService.usedMemoryMB * 1048576;
                if (field === "totalBytes") return DgopService.totalMemoryMB * 1048576;
                if (field === "swapUsedKB") return DgopService.usedSwapKB;
                return DgopService.memoryUsage;                 // used %
            default:
                return NaN;
        }
    }

    function subscribe(spec, callback) {
        const token = "dgop:" + (++_counter) + ":" + Math.floor(Math.random() * 1e6);
        const modules = _modulesFor(spec.metric);
        if (modules.length) DgopService.addRef(modules);
        _subs[token] = { spec: spec, cb: callback || null, modules: modules };
        _emitOne(token);   // push current value immediately, don't wait a tick
        return token;
    }

    function unsubscribe(token) {
        const entry = _subs[token];
        if (!entry) return;
        if (entry.modules.length) DgopService.removeRef(entry.modules);
        delete _subs[token];
    }

    function _emitOne(token) {
        const entry = _subs[token];
        if (!entry || !entry.cb) return;
        const v = _read(entry.spec);
        const ok = DgopService.dgopAvailable && isFinite(v);
        entry.cb({
            subId: token,
            series: ok ? [{ labels: {}, values: [[Date.now() / 1000, v]] }] : [],
            error: DgopService.dgopAvailable ? null : "dgop unavailable",
            lastUpdate: Date.now()
        });
    }

    function _emitAll() {
        _emitScheduled = false;
        for (const token in _subs) _emitOne(token);
    }

    // One dgop refresh updates several properties at once; coalesce the
    // resulting Changed signals into a single broadcast per event loop turn.
    function _scheduleEmit() {
        if (_emitScheduled) return;
        _emitScheduled = true;
        Qt.callLater(_emitAll);
    }

    property Connections _watch: Connections {
        target: DgopService
        // isUpdating flips false→true→false on every refresh; emit when it
        // settles back to false (data freshly parsed). Keying off this instead
        // of per-value Changed signals means a panel ticks every refresh even
        // when the scalar is unchanged between samples (e.g. memoryUsage).
        function onIsUpdatingChanged()    { if (!DgopService.isUpdating) dgop._scheduleEmit(); }
        function onDgopAvailableChanged() { dgop._scheduleEmit(); }
    }
}
