/**
 * SwiftTerminal mod limits
 *
 * Each JS call has 100 ms. Three consecutive timeouts stop the mod until
 * reload. Each runtime has 32 MiB of QuickJS memory and 256 KiB of native stack.
 * Simple JavaScript functions can nest about 240 calls on arm64 macOS.
 * The exact depth depends on arguments and the call path.
 *
 * A panel's manifest size must be greater than 0 and at most 800 points.
 * Panel and overlay trees each allow up to 2,048 elements and 64 levels.
 * Each event type can have 128 handlers and each runtime can have 512 active
 * timers. Timer delays are clamped to 1–2,147,483,647 ms.
 * Text crossing into the app is truncated to 16 KiB of UTF-8, or 4 KiB for
 * exception messages.
 *
 * The newest pending state is kept. Up to 128 command events, key events, and clicks are
 * queued together, dropping the oldest on overflow. Up to 256 pending effects
 * are kept, with the latest presentation kept separately.
 * A replacement state joins the end of the queue, so pending actions can use the previous state.
 *
 * Runtime errors appear in the panel and in Settings → Mods. A failed render
 * preserves the last successful panel or overlay. An input error stays visible even when
 * that input's render succeeds. A later input clears the error when its
 * handlers and render all succeed. Reloading replaces the runtime and clears
 * its old error. Manifest and file errors appear in Settings until the files
 * load successfully.
 */
declare namespace SwiftTerminal {
  type ProgramState = "idle" | "working" | "done" | "blocked" | "error";
  type ProgramStatusKind = "permission" | "question" | "auth";

  interface ProgramStatusFields {
    readonly state: ProgramState | null;
    /** Present only for blocked records. */
    readonly kind: ProgramStatusKind | null;
    /** An integer from 0 to 100, or null when unavailable. */
    readonly progress: number | null;
    readonly app: string | null;
    readonly title: string | null;
    readonly message: string | null;
  }

  interface ProgramStatusRecord extends ProgramStatusFields {
    readonly id: string;
    readonly state: ProgramState;
  }

  interface ProgramStatus extends ProgramStatusFields {
    /** Named records in ID order. Root fields are null when only these records exist. */
    readonly records: readonly ProgramStatusRecord[];
  }

  interface Pane {
    readonly id: string;
    readonly cwd: string | null;
    readonly focused: boolean;
    readonly status: ProgramStatus | null;
  }

  interface Tab {
    readonly id: string;
    readonly title: string;
    readonly selected: boolean;
    readonly panes: readonly Pane[];
  }

  interface State {
    readonly windowId: string;
    readonly selectedTabId: string | null;
    readonly tabs: readonly Tab[];
  }

  interface CommandFinished {
    readonly paneId: string;
    readonly exitCode: number;
    readonly durationMs: number;
  }

  interface KeyEvent {
    readonly id: string;
  }

  interface OverlayOptions {
    /** Positive sizes in points, clamped to 800 × 600 and to the window. */
    width: number;
    height: number;
    position?: "center" | "top";
  }

  interface Overlay {
    open(render: (state: State) => Node, options: OverlayOptions): void;
    close(): void;
    readonly isOpen: boolean;
  }

  interface BoxProps {
    direction?: "row" | "column";
    gap?: number;
    padding?: number;
    align?: "start" | "center" | "end";
  }

  interface TextProps {
    style?: "body" | "caption" | "mono";
    color?: "primary" | "secondary" | "accent" | "red" | "green";
  }

  type Node =
    | { kind: "box"; props: BoxProps; children: Node[] }
    | { kind: "text"; text: string; props: TextProps }
    | { kind: "button"; label: string; onClick: () => void };

  interface API {
    box(props?: BoxProps, ...children: Node[]): Node;
    text(text: string, props?: TextProps): Node;
    button(label: string, onClick: () => void): Node;
    render(fn: (state: State) => Node): void;
    on(event: "state", fn: (state: State) => void): void;
    on(event: "commandFinished", fn: (event: CommandFinished) => void): void;
    on(event: "key", fn: (event: KeyEvent) => void): void;
    on(event: "overlayClosed", fn: () => void): void;
    readonly overlay: Overlay;
    rerender(): void;
    run(command: "tab.new", args?: Record<string, never>): void;
    run(command: "tab.select" | "tab.close", args: { tabId: string }): void;
    run(command: "pane.split", args: { direction: "right" | "down" }): void;
    run(command: "pane.focus", args: { direction: "left" | "right" | "up" | "down" }): void;
    run(command: "pane.select", args: { paneId: string }): void;
    toast(text: string): void;
  }
}

declare const st: SwiftTerminal.API;
declare function setTimeout(fn: () => void, ms?: number): number;
declare function clearTimeout(id: number): void;

interface Console {
  log(...data: unknown[]): void;
}
declare var console: Console;
