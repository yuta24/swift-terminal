# SwiftTerminal mods

A mod adds a panel on the right or bottom of each terminal window. Put
`mod.json` and `main.js` in `~/.config/swiftterminal/mods/<id>/`. The folder
name must match `id`. Use API version 1 and give the panel size in points.
Right panels use this value as width, and bottom panels use it as height.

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
  IDs, focus, and current working directories. Keep mod data in JS variables.
- Use `st.on("state", fn)` or `st.on("commandFinished", fn)`. The command
  event carries `paneId`, `exitCode`, and `durationMs`.
- State changes, events, clicks, and `setTimeout` callbacks refresh the
  panel. Call `st.rerender()` to request another refresh.
- Use `st.run` with `tab.new`, `tab.select`, `tab.close`, `pane.split`,
  or `pane.focus`. See the type definitions for the arguments. Use
  `st.toast` for a window message and `console.log` for Console.app logs.
- Save either file to reload. **Reload Mods** also restarts mods. **Settings →
  Mods** lists the loaded mods and errors, and **Load mods** turns them off.

## Limits and errors

| Resource | Limit |
| --- | --- |
| JavaScript call | 100 ms. Three consecutive timeouts stop the mod until reload. |
| QuickJS memory and native stack | 32 MiB of allocations and 256 KiB of native stack per runtime. Simple JavaScript functions can nest about 240 calls on arm64 macOS. The exact depth depends on arguments and the call path. |
| Manifest panel size | Greater than 0 and at most 800 points. |
| Panel tree | 2,048 elements and 64 levels, including the root. |
| Event handlers | 128 per event type. |
| Timers | 512 active per runtime. Delays are clamped to 1–2,147,483,647 ms. |
| Text crossing into the app | Truncated to 16 KiB of UTF-8. Exception messages are truncated to 4 KiB. |
| Pending input | The latest state snapshot and up to 128 command events and clicks combined. New actions replace the oldest action when full. |
| Pending effects | Up to 256 effects, keeping the newest. The panel keeps the latest presentation. |

A replacement state snapshot joins the end of the queue, so pending events and clicks can run against the previous state.

Runtime errors appear in red in the panel and in **Settings → Mods**. When a
render fails, its last successful panel stays visible. An input error stays
visible even when that input's render succeeds. A later input clears the error
when its handlers and render all succeed. Reloading clears the old runtime and
restarts stopped mods. Manifest and file errors appear in Settings until the
files load successfully.
