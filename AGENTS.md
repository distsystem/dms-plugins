# CLAUDE.md — dms-plugins

DMS / quickshell plugins. Each plugin lives in its own directory; per-plugin
`AGENTS.md` files carry architecture and design notes.

## Hot-reload granularity

DMS hot-reloads at different granularities depending on what changed. Picking
the wrong one leaves a stale instance running while the source on disk already
differs, so the change appears to do nothing.

- **Plain QML components** (`PluginComponent` roots, popout/pill delegates):
  `dms ipc call plugins reload <name>` re-evaluates them in place.
- **`pragma Singleton` services** (`PowerService`, `DgopService`, …): `plugins
  reload` does **not** re-instantiate them. The cached singleton keeps serving
  the old logic. Editing service code requires a full `dms restart`.
- **Manifest** (`plugin.json`): also requires `dms restart`.

When a service edit looks like it had no effect, the cause is almost always a
`plugins reload` against singleton code: run `dms restart` and re-check.

## Verifying rendered output

Bar pills and icon glyphs are too small to judge from a normal screenshot. Use
`grim` to capture, then crop the glyph and upscale with nearest-neighbour so the
shape is unambiguous:

```python
from PIL import Image
im = Image.open("shot.png").convert("RGB")
g = im.crop((x0, y0, x1, y1)).resize((w * 10, h * 10), Image.NEAREST)
g.save("glyph.png")
```

Material Symbols battery glyphs differ only at the top: `battery_full` /
`battery_std` are solid to the terminal, `battery_6_bar` has an empty notch
below it. At pill size the steps are subtle, so verify by zoom rather than eye.
