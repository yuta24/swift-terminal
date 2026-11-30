let cwd;
let session;

function render() {
  const active = session;
  return st.box({ gap: 8, padding: 12 },
    st.input({ value: active.query, placeholder: "Search with ripgrep", autofocus: true,
      onChange: value => { active.query = value; }, onSubmit: query => search(active, query) }),
    st.text(active.message, { style: "caption", color: "secondary", lineLimit: 3 }),
    st.scroll({}, ...active.matches.map(match =>
      st.button(match.label, () => {
        try { st.open(match.path); }
        catch (error) { active.message = String(error.message); }
      }, { style: "plain" })
    ))
  );
}

function readMatches(stdout, directory, truncated) {
  const matches = [];
  const lines = stdout.split("\n");
  if (truncated) lines.pop();
  for (const line of lines) {
    if (!line) continue;
    const event = JSON.parse(line);
    if (event.type !== "match") continue;
    const { path, line_number: number, lines: text } = event.data;
    if (path.text === undefined || text.text === undefined) continue;
    matches.push({
      label: `${path.text}:${number}: ${text.text.trimEnd()}`,
      path: path.text.startsWith("/") ? path.text : `${directory}/${path.text}`
    });
    if (matches.length === 1000) break;
  }
  return matches;
}

async function search(active, query) {
  active.query = query;
  active.matches = [];
  const token = ++active.token;
  const directory = cwd;
  if (!query || !directory) {
    active.message = directory ? "Enter a pattern and press Return." : "No focused pane directory.";
    return;
  }
  active.message = "Searching…";
  try {
    const result = await st.exec("rg", ["--json", "--", query], { cwd: directory });
    if (session !== active || active.token !== token) return;
    if (result.timedOut) throw Error("Search timed out.");
    if (result.code > 1 || result.code < 0) throw Error(result.stderr.trim() || "Search failed.");
    active.matches = readMatches(result.stdout, directory, result.truncated);
    active.message = result.truncated || active.matches.length === 1000 ?
      "Showing partial results. Refine the pattern to see more." : !active.matches.length ? "No matches." : "";
  } catch (error) {
    if (session !== active || active.token !== token) return;
    active.message = String(error.message);
  }
  st.rerender();
}

st.on("state", state => {
  cwd = state.tabs.find(tab => tab.selected)?.panes.find(pane => pane.focused)?.cwd;
});
st.on("key", event => {
  if (event.id !== "open") return;
  session = { query: "", matches: [], message: "Enter a pattern and press Return.", token: 0 };
  st.overlay.open(render, { width: 740, height: 520 });
});
st.on("overlayClosed", () => { session = undefined; });
