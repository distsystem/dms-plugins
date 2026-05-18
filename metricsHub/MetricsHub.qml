/*
 * Metrics Hub — VictoriaMetrics query bus for DMS plugins.
 *
 * Wire protocol over PluginService.setGlobalVar (pluginId always "metricsHub"):
 *
 * ── One-shot (Layer 1) ────────────────────────────────────────
 *   Consumer ─►  "request:<reqId>" = {
 *                    type:      "query" | "query_range",
 *                    query:     "<promql>",
 *                    start, end, step,   // query_range only
 *                    requester: "<consumer pluginId>"
 *                }
 *   Hub      ─►  "response:<reqId>" = { reqId, ok, error, data }
 *                (clears the request slot)
 *
 * ── Subscription (Layer 2) ────────────────────────────────────
 *   Consumer ─►  "subscribe:<subId>" = {
 *                    query:     "<promql>",
 *                    window:    <seconds, history depth>,
 *                    step:      "<duration, e.g. 30s>",
 *                    requester: "<consumer pluginId>"
 *                }
 *                or null to cancel.
 *   Hub      ─►  "data:<subId>" = {
 *                    subId,
 *                    series:      [{ labels: {…}, values: [[ts, num], …] }, …],
 *                    error:       null | "<message>",
 *                    lastUpdate:  <unix ms>
 *                }
 *                Pushed on every refresh tick AND once immediately on subscribe
 *                when a buffer already exists from another subscriber.
 *
 * Hub deduplicates fetchers by (query, window, step), so N subscribers to the
 * same series share one HTTP poll loop. When the last subscriber drops, the
 * fetcher and its Timer are destroyed.
 *
 * Subscribers should clear "data:<subId>" with setGlobalVar(..., null) when
 * they unsubscribe — this is the consumer's responsibility, the Hub only
 * touches keys it owns.
 */
import QtQuick
import qs.Services

Item {
    id: root
    visible: false

    property var pluginService: null
    property string pluginId: "metricsHub"
    property string trigger: "metricshub"

    property string baseUrl: "http://vmetrics.localhost:1024"
    property int requestTimeoutMs: 6000

    // Internal state — JS-only, not QML properties (no reactivity needed; we push
    // updates explicitly via setGlobalVar).
    //
    //   _fetchers:    canonKey → { query, window, step, subs:{subId:1},
    //                              series, error, timer (Timer QML obj) }
    //   _subToFetcher subId    → canonKey
    property var _fetchers: ({})
    property var _subToFetcher: ({})

    Component.onCompleted: console.info(pluginId + ": ready, base=" + baseUrl)

    property Connections busListener: Connections {
        target: PluginService
        function onGlobalVarChanged(otherId, varName) {
            if (otherId !== root.pluginId) return;
            if (varName.startsWith("request:")) {
                root._onRequest(varName.substring(8));
            } else if (varName.startsWith("subscribe:")) {
                root._onSubscribe(varName.substring(10));
            }
        }
    }

    // ── Layer 1: one-shot ──────────────────────────────────────

    function _onRequest(reqId) {
        const req = PluginService.getGlobalVar(pluginId, "request:" + reqId, null);
        if (!req) return;
        const url = _buildUrl(req);
        if (typeof url !== "string") {
            _writeResponse(reqId, false, url.error, null);
            return;
        }
        _httpGet(url, (ok, error, data) => _writeResponse(reqId, ok, error, data));
    }

    function _writeResponse(reqId, ok, error, data) {
        PluginService.setGlobalVar(pluginId, "response:" + reqId, { reqId, ok, error, data });
        PluginService.setGlobalVar(pluginId, "request:" + reqId, null);
    }

    // ── Layer 2: subscriptions ─────────────────────────────────

    function _onSubscribe(subId) {
        const req = PluginService.getGlobalVar(pluginId, "subscribe:" + subId, null);
        if (!req) {
            _removeSubscription(subId);
            return;
        }
        _addSubscription(subId, req);
    }

    function _addSubscription(subId, req) {
        if (!req.query || !req.window || !req.step) {
            console.warn(pluginId + ": bad subscribe payload from " + req.requester);
            return;
        }
        if (_subToFetcher[subId]) {
            // Same subId resubscribed — drop old binding first.
            _removeSubscription(subId);
        }
        const key = _canonKey(req.query, req.window, req.step);
        let fetcher = _fetchers[key];
        if (!fetcher) {
            fetcher = _createFetcher(req.query, req.window, req.step);
            _fetchers[key] = fetcher;
        }
        fetcher.subs[subId] = 1;
        _subToFetcher[subId] = key;
        // Push existing buffer to the new sub immediately (no wait for next tick).
        _pushData(subId, fetcher);
    }

    function _removeSubscription(subId) {
        const key = _subToFetcher[subId];
        if (!key) return;
        delete _subToFetcher[subId];
        const fetcher = _fetchers[key];
        if (!fetcher) return;
        delete fetcher.subs[subId];
        if (Object.keys(fetcher.subs).length === 0) {
            if (fetcher.timer) fetcher.timer.destroy();
            delete _fetchers[key];
        }
    }

    function _createFetcher(query, window, step) {
        const fetcher = {
            query, window, step,
            subs: ({}),
            series: [],
            error: null,
            timer: null
        };
        // Timer must be a QML object so destroy() cleans it up. We attach it to
        // root so it's parented for GC purposes.
        const timer = Qt.createQmlObject('import QtQuick; Timer { repeat: true }', root, "fetcherTimer_" + Date.now());
        timer.interval = _parseStepMs(step);
        timer.triggered.connect(() => root._fetcherTick(fetcher));
        timer.start();
        fetcher.timer = timer;
        // Kick off an immediate first fetch so subscribers don't wait one step.
        _fetcherTick(fetcher);
        return fetcher;
    }

    function _fetcherTick(fetcher) {
        const now = Math.floor(Date.now() / 1000);
        const url = _buildUrl({
            type: "query_range",
            query: fetcher.query,
            start: now - fetcher.window,
            end: now,
            step: fetcher.step
        });
        if (typeof url !== "string") {
            fetcher.error = url.error;
            _broadcast(fetcher);
            return;
        }
        _httpGet(url, (ok, error, data) => {
            if (!ok) {
                fetcher.error = error;
            } else {
                fetcher.error = null;
                fetcher.series = ((data && data.data && data.data.result) || []).map(s => ({
                    labels: s.metric || {},
                    values: (s.values || []).map(v => [parseFloat(v[0]), parseFloat(v[1])])
                }));
            }
            _broadcast(fetcher);
        });
    }

    function _broadcast(fetcher) {
        for (const subId in fetcher.subs) {
            _pushData(subId, fetcher);
        }
    }

    function _pushData(subId, fetcher) {
        PluginService.setGlobalVar(pluginId, "data:" + subId, {
            subId,
            series: fetcher.series,
            error: fetcher.error,
            lastUpdate: Date.now()
        });
    }

    // ── shared helpers ─────────────────────────────────────────

    function _buildUrl(req) {
        if (!req.query) return { error: "missing query" };
        if (req.type === "query") {
            return baseUrl + "/api/v1/query?query=" + encodeURIComponent(req.query);
        }
        if (req.type === "query_range") {
            if (!req.start || !req.end || !req.step) return { error: "query_range needs start/end/step" };
            return baseUrl + "/api/v1/query_range?query=" + encodeURIComponent(req.query)
                + "&start=" + encodeURIComponent(req.start)
                + "&end=" + encodeURIComponent(req.end)
                + "&step=" + encodeURIComponent(req.step);
        }
        return { error: "unknown type: " + req.type };
    }

    function _httpGet(url, callback) {
        const xhr = new XMLHttpRequest();
        let settled = false;
        const finish = (ok, error, data) => { if (!settled) { settled = true; callback(ok, error, data); } };

        xhr.timeout = requestTimeoutMs;
        xhr.ontimeout = () => finish(false, "timeout after " + requestTimeoutMs + "ms", null);
        xhr.onerror = () => finish(false, "network error", null);
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return;
            if (xhr.status !== 200) {
                finish(false, "HTTP " + xhr.status + ": " + xhr.responseText.substring(0, 200), null);
                return;
            }
            try {
                finish(true, null, JSON.parse(xhr.responseText));
            } catch (e) {
                finish(false, "JSON parse: " + e.message, null);
            }
        };
        xhr.open("GET", url);
        xhr.send();
    }

    function _canonKey(query, window, step) {
        return query + "|" + window + "|" + step;
    }

    function _parseStepMs(step) {
        const m = String(step).match(/^(\d+)([smhd])$/);
        if (!m) return 30000;
        const n = parseInt(m[1], 10);
        const unit = { s: 1000, m: 60000, h: 3600000, d: 86400000 }[m[2]];
        return n * (unit || 1000);
    }
}
