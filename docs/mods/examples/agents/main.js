const priority = { blocked: 0, error: 1, working: 2, done: 3, idle: 4 };
const labels = {
  blocked: ["Blocked", "red"],
  error: ["Error", "red"],
  working: ["Working", "accent"],
  done: ["Done", "green"],
  idle: ["Idle", "secondary"]
};

function paneStatus(status) {
  let main = status.state ? status : null;
  for (const record of status.records) {
    if (!main || priority[record.state] < priority[main.state]) main = record;
  }
  return main;
}

st.render(state => {
  const panes = state.tabs.flatMap(tab => tab.panes.flatMap((pane, index) => {
    const report = pane.status && paneStatus(pane.status);
    if (!report) return [];
    const source = `${tab.title} · Pane ${index + 1}`;
    return [{ id: pane.id, report, source }];
  }));
  panes.sort((a, b) => priority[a.report.state] - priority[b.report.state]);

  return st.box({ direction: "column", gap: 10, padding: 8 },
    ...(panes.length ? panes.map(({ id, report, source }) => {
      const [label, color] = labels[report.state];
      const progress = report.state === "working" && report.progress !== null ? ` ${report.progress}%` : "";
      const name = [report.app, report.title].filter(Boolean).join(" · ");
      return st.box({ direction: "column", gap: 3 },
        st.button(source, () => st.run("pane.select", { paneId: id })),
        st.text(`● ${label}${progress}${name ? ` · ${name}` : ""}`, { color }),
        ...(report.message ? [st.text(report.message, { style: "caption", color: "secondary" })] : [])
      );
    }) : [st.text("No program status", { style: "caption", color: "secondary" })])
  );
});
