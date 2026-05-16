/*
 * Sparkline — small inline line chart for a metric time series.
 *
 * Values format matches Prometheus / VictoriaMetrics samples:
 *   values: [[timestamp_seconds, number], ...]
 *
 * Auto-fits min/max unless minValue/maxValue is explicitly set.
 * Renders a horizontal placeholder line when series is empty or has < 2 points.
 */
import QtQuick

Item {
    id: root

    property var values: []
    property color color: "#7aa2f7"
    property color placeholderColor: "#555"
    property real lineWidth: 1.6
    // Optional fixed range. Leave at NaN to auto-fit.
    property real minValue: NaN
    property real maxValue: NaN
    // Render a faint fill below the line.
    property bool fill: true
    property color fillColor: Qt.rgba(color.r, color.g, color.b, 0.18)

    implicitWidth: 60
    implicitHeight: 18

    Canvas {
        id: canvas
        anchors.fill: parent
        // Repaint when *any* visible attribute changes.
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        Connections {
            target: root
            function onValuesChanged() { canvas.requestPaint(); }
            function onColorChanged() { canvas.requestPaint(); }
            function onMinValueChanged() { canvas.requestPaint(); }
            function onMaxValueChanged() { canvas.requestPaint(); }
        }

        onPaint: {
            const ctx = getContext("2d");
            ctx.clearRect(0, 0, width, height);

            const pts = root.values;
            if (!pts || pts.length < 2) {
                // Placeholder dash centred vertically.
                ctx.strokeStyle = root.placeholderColor;
                ctx.lineWidth = 1;
                ctx.beginPath();
                const midY = height / 2;
                ctx.moveTo(2, midY);
                ctx.lineTo(width - 2, midY);
                ctx.stroke();
                return;
            }

            // Determine value range.
            let lo = isNaN(root.minValue) ? Infinity : root.minValue;
            let hi = isNaN(root.maxValue) ? -Infinity : root.maxValue;
            if (isNaN(root.minValue) || isNaN(root.maxValue)) {
                for (let i = 0; i < pts.length; i++) {
                    const v = pts[i][1];
                    if (!isFinite(v)) continue;
                    if (isNaN(root.minValue) && v < lo) lo = v;
                    if (isNaN(root.maxValue) && v > hi) hi = v;
                }
            }
            if (!isFinite(lo) || !isFinite(hi)) return;
            if (hi === lo) hi = lo + 1;  // avoid div-by-zero on flat series

            // Time axis from first to last sample.
            const t0 = pts[0][0];
            const t1 = pts[pts.length - 1][0];
            const tSpan = (t1 === t0) ? 1 : (t1 - t0);

            const pad = root.lineWidth + 0.5;
            const innerW = Math.max(1, width - 2 * pad);
            const innerH = Math.max(1, height - 2 * pad);

            const xOf = t => pad + ((t - t0) / tSpan) * innerW;
            const yOf = v => pad + (1 - (v - lo) / (hi - lo)) * innerH;

            // Build the path once for both fill and stroke.
            ctx.beginPath();
            for (let i = 0; i < pts.length; i++) {
                const x = xOf(pts[i][0]);
                const y = yOf(pts[i][1]);
                if (i === 0) ctx.moveTo(x, y);
                else ctx.lineTo(x, y);
            }

            if (root.fill) {
                ctx.save();
                ctx.lineTo(xOf(t1), height - pad);
                ctx.lineTo(xOf(t0), height - pad);
                ctx.closePath();
                ctx.fillStyle = root.fillColor;
                ctx.fill();
                ctx.restore();

                ctx.beginPath();
                for (let i = 0; i < pts.length; i++) {
                    const x = xOf(pts[i][0]);
                    const y = yOf(pts[i][1]);
                    if (i === 0) ctx.moveTo(x, y);
                    else ctx.lineTo(x, y);
                }
            }

            ctx.strokeStyle = root.color;
            ctx.lineWidth = root.lineWidth;
            ctx.lineJoin = "round";
            ctx.stroke();
        }
    }
}
