/*
 * MetricsClient — thin wrapper over the metricsHub PluginService.setGlobalVar
 * bus. Vendor this file into your DMS plugin and instantiate one per plugin.
 *
 * Usage (inside your plugin's root QML):
 *
 *   import "lib/metrics-client-kit" as MK
 *
 *   MK.MetricsClient {
 *       id: metrics
 *       requester: "myPlugin"
 *   }
 *
 *   // one-shot
 *   metrics.query({ type: "query", query: "up" }, function(ok, error, data) {
 *       if (!ok) { ... }
 *   })
 *
 *   // subscription — callback fires on every refresh tick
 *   const token = metrics.subscribe({
 *       query: "rate(node_cpu_seconds_total[1m])",
 *       window: 300, step: "30s"
 *   }, function(payload) {
 *       // payload = { subId, series:[{labels,values}], error, lastUpdate }
 *   })
 *
 *   // when done
 *   metrics.unsubscribe(token)
 */
import QtQuick
import qs.Services

QtObject {
    id: client

    property string hubId: "metricsHub"
    // Set to your plugin's id. Used as reqId/subId prefix so logs and
    // collisions stay scoped to your plugin.
    property string requester: ""

    property int _counter: 0
    property var _requests: ({})  // reqId → callback
    property var _subs: ({})       // subId → callback

    function _nextId(kind) {
        _counter++;
        const tag = requester || "anon";
        return tag + ":" + kind + ":" + _counter + ":" + Math.floor(Math.random() * 1e6);
    }

    function query(payload, callback) {
        const reqId = _nextId("req");
        _requests[reqId] = callback || null;
        const body = Object.assign({ requester: requester || null }, payload);
        PluginService.setGlobalVar(hubId, "request:" + reqId, body);
        return reqId;
    }

    function subscribe(payload, callback) {
        const subId = _nextId("sub");
        _subs[subId] = callback || null;
        const body = Object.assign({ requester: requester || null }, payload);
        PluginService.setGlobalVar(hubId, "subscribe:" + subId, body);
        return subId;
    }

    function unsubscribe(subId) {
        if (!subId) return;
        delete _subs[subId];
        PluginService.setGlobalVar(hubId, "subscribe:" + subId, null);
        PluginService.setGlobalVar(hubId, "data:" + subId, null);
    }

    property Connections _busListener: Connections {
        target: PluginService
        function onGlobalVarChanged(otherId, varName) {
            if (otherId !== client.hubId) return;

            if (varName.startsWith("response:")) {
                const reqId = varName.substring(9);
                const cb = client._requests[reqId];
                if (cb === undefined) return;
                delete client._requests[reqId];
                const resp = PluginService.getGlobalVar(client.hubId, varName, null);
                if (cb && resp) cb(resp.ok, resp.error, resp.data);
                PluginService.setGlobalVar(client.hubId, varName, null);

            } else if (varName.startsWith("data:")) {
                const subId = varName.substring(5);
                const cb = client._subs[subId];
                if (cb === undefined) return;
                const data = PluginService.getGlobalVar(client.hubId, varName, null);
                if (cb && data) cb(data);
            }
        }
    }
}
