let query = "";
let current;

function render() {
  const issues = current.issues.filter(issue => issue.label.toLowerCase().includes(query.toLowerCase()));
  return st.box({ gap: 8, padding: 12 },
    st.input({ value: query, placeholder: "Filter GitHub issues", autofocus: true,
      onChange: value => { query = value; } }),
    st.text(current.message || (!issues.length ? "No matching issues." : ""), { style: "caption", lineLimit: 3 }),
    st.scroll({}, ...issues.slice(0, 1000).map(issue =>
      st.button(issue.label, () => st.open(issue.url), { style: "plain" })
    ))
  );
}

async function openIssues() {
  query = "";
  const request = { issues: [], message: "Loading issues…" };
  current = request;
  st.overlay.open(render, { width: 620, height: 460 });
  try {
    const result = await st.exec("gh", ["issue", "list", "--json", "number,title,state,url,labels"]);
    if (result.timedOut) throw Error("GitHub CLI timed out.");
    if (result.truncated) throw Error("GitHub CLI output was truncated.");
    if (result.code !== 0) throw Error(result.stderr.trim() || "GitHub CLI failed.");
    request.issues = JSON.parse(result.stdout).map(issue => ({
      label: `#${issue.number} ${issue.title} · ${[issue.state, ...issue.labels.map(label => label.name)].join(", ")}`,
      url: issue.url
    }));
    request.message = "";
  } catch (error) {
    request.message = String(error.message);
  }
  if (current === request) st.rerender();
}

st.on("key", event => { if (event.id === "open") openIssues(); });
st.on("overlayClosed", () => { current = undefined; });
