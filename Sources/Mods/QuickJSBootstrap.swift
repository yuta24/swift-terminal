extension QuickJSVM {
  static let bootstrap = """
  (() => {
    const native = globalThis.__swiftTerminal;
    delete globalThis.__swiftTerminal;
    const freeze = Object.freeze;
    const values = Object.values;
    const string = String;
    const deepFreeze = object => {
      if (object !== null && typeof object === "object") {
        const children = values(object);
        for (let i = 0; i < children.length; i++) deepFreeze(children[i]);
        freeze(object);
      }
      return object;
    };
    const st = freeze({
      render: native.render,
      on: native.on,
      rerender: native.rerender,
      run: native.run,
      toast: native.toast,
      open: native.open,
      exec: native.exec,
      overlay: freeze({
        open: native.openOverlay,
        close: native.closeOverlay,
        get isOpen() { return native.isOverlayOpen(); },
      }),
      box: (props = {}, ...children) => ({ kind: "box", props, children }),
      text: (text, props = {}) => ({ kind: "text", text: string(text), props }),
      button: (label, onClick, props = {}) => ({ kind: "button", label: string(label), onClick, props }),
      input: (props = {}) => ({ kind: "input", props }),
      scroll: (props = {}, ...children) => ({ kind: "scroll", props, children }),
      code: (text, props = {}) => ({ kind: "code", text: string(text), props }),
    });
    Object.defineProperty(globalThis, "st", { value: st });
    globalThis.console = freeze({ log: (...args) => native.log(args.map(arg => string(arg)).join(" ")) });
    globalThis.setTimeout = native.setTimeout;
    globalThis.clearTimeout = native.clearTimeout;
    return deepFreeze;
  })()
  """
}
