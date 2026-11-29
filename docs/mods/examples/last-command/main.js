let lastCommand = null;

st.on("commandFinished", event => {
  lastCommand = event;
});

st.render(() => st.box({ direction: "row", padding: 8, align: "center" },
  lastCommand
    ? st.text(`Exit ${lastCommand.exitCode} · ${Math.round(lastCommand.durationMs)} ms`,
        { style: "mono", color: lastCommand.exitCode === 0 ? "green" : "red" })
    : st.text("No completed command", { style: "caption", color: "secondary" })
));
