st.on("key", event => {
  if (event.id !== "open") return;
  st.overlay.open(state => st.box({ direction: "column", gap: 4, padding: 12 },
    st.text("Tabs", { style: "caption" }),
    ...state.tabs.map(tab => st.button(tab.title, () => {
      st.run("tab.select", { tabId: tab.id });
      st.overlay.close();
    }))
  ), { width: 360, height: 280, position: "center" });
});
