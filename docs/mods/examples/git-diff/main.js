let cwd, paneId, repository;
let query = "";
let files = [];
let statusMessage = "";
let refreshing = false;
let needsRefresh = false;

function statusPaths(stdout) {
  const records = stdout.split("\0");
  const paths = [];
  // Skip the final incomplete record and the source path of a rename or copy.
  for (let i = 0; i < records.length - 1; i++) {
    const record = records[i];
    if (record.length < 4) continue;
    paths.push(record.slice(3));
    if (/[RC]/.test(record.slice(0, 2))) i++;
  }
  return paths;
}

async function refresh() {
  needsRefresh = true;
  if (refreshing) return;
  refreshing = true;
  try {
    while (needsRefresh) {
      needsRefresh = false;
      const directory = cwd;
      if (!directory) continue;
      try {
        const top = await st.exec("git", ["rev-parse", "--show-toplevel"], { cwd: directory });
        if (cwd !== directory) continue;
        if (top.timedOut) throw Error("Git root lookup timed out.");
        if (top.truncated || top.code !== 0 || !top.stdout.startsWith("/") || !top.stdout.endsWith("\n")) {
          throw Error(top.stderr.trim() || "Could not find the Git repository root.");
        }
        const root = top.stdout.slice(0, -1);
        const result = await st.exec("git", ["-C", root, "status", "--porcelain", "-z"], { cwd: root });
        if (cwd !== directory) continue;
        if (result.timedOut) throw Error("Git status timed out.");
        if (result.code !== 0) throw Error(result.stderr.trim() || "Git status failed.");
        repository = root;
        files = statusPaths(result.stdout);
        statusMessage = result.truncated ? "Git status output was truncated." : "";
      } catch (error) {
        if (cwd !== directory) continue;
        repository = undefined;
        files = [];
        statusMessage = String(error.message);
      }
      st.rerender();
    }
  } finally {
    refreshing = false;
  }
}

let diff;
function renderDiff() {
  return st.box({ gap: 8, padding: 12 },
    st.text(diff.path, { lineLimit: 1 }),
    st.text(diff.message, { style: "caption", color: diff.error ? "red" : "secondary" }),
    st.code(diff.text, { language: "diff" })
  );
}

async function openDiff(path, root) {
  const selected = { path, text: "", message: "Loading diff…", error: false };
  diff = selected;
  st.overlay.open(renderDiff, { width: 760, height: 520 });
  try {
    const result = await st.exec("git", ["-C", root, "--literal-pathspecs", "diff", "--", path], { cwd: root });
    if (result.timedOut) throw Error("Git diff timed out.");
    if (result.code !== 0) throw Error(result.stderr.trim() || "Git diff failed.");
    selected.text = result.stdout;
    selected.message = result.truncated ? "Diff output was truncated." : result.stdout ? "" : "No unstaged diff.";
  } catch (error) {
    selected.error = true;
    selected.message = String(error.message);
  }
  if (diff === selected) st.rerender();
}

st.on("state", state => {
  const pane = state.tabs.find(tab => tab.selected)?.panes.find(pane => pane.focused);
  paneId = pane?.id;
  if (cwd === pane?.cwd) return;
  cwd = pane?.cwd;
  repository = undefined;
  files = [];
  statusMessage = cwd ? "Loading Git status…" : "";
  if (cwd) refresh();
});
st.on("commandFinished", event => { if (cwd && event.paneId === paneId) refresh(); });
st.on("overlayClosed", () => { diff = undefined; });

st.render(() => {
  const root = repository;
  const filtered = files.filter(path => path.toLowerCase().includes(query.toLowerCase()));
  const message = statusMessage || (!cwd ? "No focused pane directory." : !filtered.length ? "No matching changes." :
    filtered.length > 1000 ? "Showing the first 1,000 files. Filter to see more." : "");
  return st.box({ gap: 8, padding: 10 },
    st.box({ direction: "row", gap: 8, align: "center" },
      st.input({ value: query, placeholder: "Filter files", onChange: value => { query = value; } }),
      st.button("Refresh", () => { if (cwd) refresh(); })
    ),
    st.text(message, { style: "caption", color: "secondary", lineLimit: 3 }),
    st.scroll({}, ...filtered.slice(0, 1000).map(path =>
      st.button(path, () => openDiff(path, root), { style: "plain" })
    ))
  );
});
