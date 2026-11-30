# SwiftTerminal mods

A mod can add a panel, a keyboard shortcut, or an overlay to each terminal window. Put
`mod.json` and `main.js` in `~/.config/swiftterminal/mods/<id>/`. The folder
name must match `id`. Use API version 1 and give the panel size in points.
Right panels use this value as width, and bottom panels use it as height.
Use `"place": "none"` to omit the panel and its `size`.

```json
{ "id": "tabs", "name": "Tabs", "api": 1, "place": "right", "size": 220 }
```

Write `main.js` as a plain JavaScript script. Use the global `st` API.
Module imports and file, network, and process APIs are unavailable. Start with
one of the [examples](examples/) and use the [type definitions](swift-terminal.d.ts).

```js
st.render(state => st.box({ direction: "column", gap: 4, padding: 8 },
  st.text("Tabs", { style: "caption" }),
  ...state.tabs.map(tab =>
    st.button(tab.title, () => st.run("tab.select", { tabId: tab.id })))
));
```

- Return a tree of `st.box`, `st.text`, and `st.button` from `st.render`.
  The read-only state includes the window ID, selected tab, tab titles, pane
  IDs, focus, current working directories, and program status. Keep mod data in JS variables.
- Use `st.on("state", fn)` or `st.on("commandFinished", fn)`. The command
  event carries `paneId`, `exitCode`, and `durationMs`.
- State changes, events, clicks, and `setTimeout` callbacks refresh the
  panel and any open overlay. Call `st.rerender()` to request another refresh.
- Use `st.run` with `tab.new`, `tab.select`, `tab.close`, `pane.split`,
  `pane.focus`, or `pane.select`. See the type definitions for the arguments. Use
  `st.toast` for a window message and `console.log` for Console.app logs.
- Save either file to reload. **Reload Mods** also restarts mods. **Settings →
  Mods** lists the loaded mods and errors, and **Load mods** turns them off.

## Program status

Programs use OSC 7501 to report `idle`, `working`, `done`, `blocked`, or `error`.
Read `state.tabs[].panes[].status` in a renderer or a `state` handler. It is
`null` when the pane has no visible records. The top-level fields describe the
root record and are all `null` if only named records exist. `records` contains
the named records, sorted by `id`. A named record with no `app` uses the nearest
ancestor's `app` when available. `progress` is an integer from 0 to 100 or `null`.
Only `blocked` records can have a `kind` (`permission`, `question`, or `auth`).

Status updates are grouped in 100 ms batches. Focusing the pane dismisses
`done` and `error`. Run `st.run("pane.select", { paneId: pane.id })` to select
the pane's tab and focus the pane. An ID outside this window has no effect.

Treat `title` and `message` as untrusted plain text and identify the pane when
displaying them. The [agents example](examples/agents/) shows a right-hand
panel that puts blocked panes first.

Local and Rex panes clear `working` and `blocked` on a shell prompt or program
exit and evict the least recently updated record at the limit. Rex panes get
statuses when the server forwards OSC 7501 in the attached stream. Servers
that omit those sequences leave the pane without status. Reattaching from a
fresh Rex snapshot clears existing status. New reports populate it again.

To clear every OSC 7501 record in a pane parsed by libghostty-vt, send
`state=clear` with the `id` key omitted. An explicit empty `id=` is an invalid
record ID, so libghostty-vt ignores `state=clear:id=`.

herdr-core panes follow the core's status events. On program exit the core
also clears `done` and `error`. When the record limit is exceeded, the core
evicts by ID order. A dismissed record stays hidden while its fields are
unchanged, even if the program sends the same `done` or `error` again.

## Shortcuts and overlays

```json
{
  "id": "palette", "name": "Palette", "api": 1, "place": "none",
  "keys": [{ "id": "open", "key": "cmd+shift+p", "title": "Open Palette" }]
}
```

- Declare up to eight optional `keys`. Each `id` must be unique within the mod and
  contain only ASCII letters, digits, or hyphens. The `title` appears in the
  **Mods** menu. The shortcut requires `cmd` and accepts `shift`, `alt`, and
  `ctrl`. Finish it with one ASCII letter or digit, or with `space`, `return`,
  `escape`, `up`, `down`, `left`, `right`, or `f1` through `f12`.
- The **Mods** menu and shortcuts send `st.on("key", event => ...)` to the key
  window. Read `event.id` to select an action. App shortcuts take priority.
  Between mods, the alphabetically first mod ID wins. **Settings → Mods**
  reports rejected bindings alongside the loaded mods.
- Call `st.overlay.open(render, { width, height, position })` with sizes in
  points. Sizes are limited to 800 × 600 and fit the available window area.
  Position defaults to `"center"` and also accepts `"top"`.
  The renderer receives the same state and returns the same elements as a panel.
  Another call by the same mod replaces its content and size.
- Read `st.overlay.isOpen` and call `st.overlay.close()` to dismiss it. Each window
  shows one overlay. Opening one from another mod, pressing Esc, clicking the
  backdrop, stopping or reloading the owning mod, and closing the window also
  dismiss it. Use `st.on("overlayClosed", fn)` for cleanup.
- The overlay takes keyboard focus. To move between buttons with Tab, enable
  **Keyboard navigation** in macOS **System Settings → Keyboard**. Use Space or
  Return to activate the focused button. Closing returns focus to the focused
  pane of the selected tab, including any changes made while the overlay was open.

See the [palette example](examples/palette/) for a tab picker on Cmd+Shift+P.

## Limits and errors

| Resource | Limit |
| --- | --- |
| JavaScript call | 100 ms. Three consecutive timeouts stop the mod until reload. |
| QuickJS memory and native stack | 32 MiB of allocations and 256 KiB of native stack per runtime. Simple JavaScript functions can nest about 240 calls on arm64 macOS. The exact depth depends on arguments and the call path. |
| Manifest panel size | Greater than 0 and at most 800 points. |
| Panel and overlay trees | 2,048 elements and 64 levels each, including the root. |
| Event handlers | 128 per event type. |
| Timers | 512 active per runtime. Delays are clamped to 1–2,147,483,647 ms. |
| Text crossing into the app | Truncated to 16 KiB of UTF-8. Exception messages are truncated to 4 KiB. |
| Pending input | The latest state snapshot and up to 128 command events, key events, and clicks combined. New actions replace the oldest action when full. |
| Pending effects | Up to 256 effects, keeping the newest. The runtime keeps the latest presentation. |

A replacement state snapshot joins the end of the queue, so pending events and clicks can run against the previous state.

Runtime errors appear in red in the panel and in **Settings → Mods**. When a
render fails, its last successful panel or overlay stays visible. An input error stays
visible even when that input's render succeeds. A later input clears the error
when its handlers and render all succeed. Reloading clears the old runtime and
restarts stopped mods. Manifest and file errors appear in Settings until the
files load successfully.
