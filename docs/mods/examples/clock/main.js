function tick() {
  setTimeout(tick, 1000);
}

tick();
st.render(() => st.box({ direction: "row", padding: 8, align: "center" },
  st.text(new Date().toTimeString().slice(0, 8), { style: "mono" })
));
