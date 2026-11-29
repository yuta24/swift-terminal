st.render(state => st.box({ direction: "column", gap: 4, padding: 8 },
  st.text(`Tabs: ${state.tabs.length}`, { style: "caption", color: "secondary" }),
  ...state.tabs.map(tab => st.button(
    tab.selected ? `● ${tab.title}` : tab.title,
    () => st.run("tab.select", { tabId: tab.id })
  ))
));
