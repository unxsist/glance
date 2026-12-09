// What the page asks of the program around it. In the app that is the Rust
// side (src-tauri): it finds and starts the engine, carries the socket (a
// webview may not open one to the engine itself, see engine/socket.ts),
// owns the tray and opens links. In a plain browser (`npm run dev`, the
// engine test) a small stand-in does what a page can do alone.

import { Channel, invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { type EngineAddress, type EngineSocket, type SocketFactory, browserSocket, socketURL } from "../engine/socket";

export interface EngineInfo {
  os: "macos" | "windows" | "linux" | "browser";
  /** The app's version. */
  version: string;
  /** Whether this build carries an engine it can start. */
  bundled: boolean;
  /** An engine that answers right now on this computer. */
  running: EngineAddress | null;
  /** True when this app started that engine (and will stop it on quit). */
  managed: boolean;
  /** Why the engine could not be started, in plain words. */
  problem: string | null;
  /** Where the engine this app starts writes its log. */
  log?: string | null;
}

/** What the tray shows: built by the page, drawn by the Rust side as a menu. */
export interface TraySummary {
  /** One line: "2 need you", "2 boards live", "The engine is not running". */
  headline: string;
  /** How many things wait for the user; the icon's badge. */
  waiting: number;
  needsYou: { title: string; detail: string }[];
  boards: { id: string; name: string; line: string; page: string | null; pages: { id: string; name: string }[] }[];
}

export type TrayAction = { kind: "page"; board: string; page: string } | { kind: "open"; view: string };

export interface Host {
  kind: "app" | "browser";
  info(): Promise<EngineInfo>;
  /** Starts the bundled engine when none answers; resolves once it does. */
  start(): Promise<EngineInfo>;
  /** Restarts the engine this app started; rejects for one it did not start. */
  restart(): Promise<EngineInfo>;
  socket: SocketFactory;
  openExternal(url: string): void;
  setTray(summary: TraySummary): void;
  onTrayAction(handler: (action: TrayAction) => void): void;
  /** From the tray popover: bring the main window up, at a view. */
  showMain(view: string): void;
  hidePopover(): void;
  /** From the tray popover: how tall its content is, so the window can fit it. */
  sizePopover(height: number): void;
  /** Tells `handler` when the popover is shown or hidden. */
  onPopover(handler: (visible: boolean) => void): void;
  quit(): void;
  /** Shows a file or a folder of this computer in its file manager; rejects with the reason. Only the app can. */
  reveal(path: string): Promise<void>;
  /** Asks for a folder with the system's picker; null when the user cancels. Only the app can. */
  chooseFolder(title: string, start?: string | null): Promise<string | null>;
  /** The main display as width x height RGBA, letterboxed: the mirror where the window cannot share (macOS). */
  captureDisplay(width: number, height: number): Promise<Uint8Array>;
  /** Whether Glance starts when the user logs in; null where this host cannot tell. */
  openAtLogin(): Promise<boolean | null>;
  setOpenAtLogin(on: boolean): Promise<void>;
}

type PipeEvent = { type: "open" } | { type: "text"; data: string } | { type: "close"; code: number; reason: string };

/** The engine socket through the Rust side: no Origin header, no webview network rules. */
const pipedSocket: SocketFactory = (address) => {
  const channel = new Channel<PipeEvent | ArrayBuffer>();
  let id: number | null = null;
  let closed = false;
  const queue: string[] = [];
  const socket: EngineSocket = {
    onopen: null,
    ontext: null,
    onbinary: null,
    onclose: null,
    send(text) {
      if (closed) return;
      if (id === null) queue.push(text);
      else void invoke("socket_send", { id, text }).catch(() => {});
    },
    close() {
      if (closed) return;
      closed = true;
      if (id !== null) void invoke("socket_close", { id }).catch(() => {});
    },
  };
  channel.onmessage = (message) => {
    if (closed) return;
    if (message instanceof ArrayBuffer) {
      socket.onbinary?.(message);
    } else if (ArrayBuffer.isView(message)) {
      const view = message as ArrayBufferView;
      socket.onbinary?.(view.buffer.slice(view.byteOffset, view.byteOffset + view.byteLength) as ArrayBuffer);
    } else if (message.type === "open") {
      socket.onopen?.();
    } else if (message.type === "text") {
      socket.ontext?.(message.data);
    } else if (message.type === "close") {
      closed = true;
      socket.onclose?.(message.code, message.reason);
    }
  };
  invoke<number>("socket_open", { url: socketURL(address.url), events: channel })
    .then((opened) => {
      id = opened;
      if (closed) {
        void invoke("socket_close", { id }).catch(() => {});
        return;
      }
      for (const text of queue.splice(0)) void invoke("socket_send", { id, text }).catch(() => {});
    })
    .catch((error) => {
      if (closed) return;
      closed = true;
      socket.onclose?.(0, String(error));
    });
  return socket;
};

const appHost: Host = {
  kind: "app",
  info: () => invoke<EngineInfo>("engine_info"),
  start: () => invoke<EngineInfo>("engine_start"),
  restart: () => invoke<EngineInfo>("engine_restart"),
  socket: pipedSocket,
  openExternal: (url) => void invoke("open_external", { url }).catch(() => {}),
  setTray: (summary) => void invoke("tray_update", { summary }).catch(() => {}),
  onTrayAction: (handler) => void listen<TrayAction>("tray-action", (event) => handler(event.payload)),
  showMain: (view) => void invoke("show_main", { view }).catch(() => {}),
  hidePopover: () => void invoke("hide_popover").catch(() => {}),
  sizePopover: (() => {
    let last = 0;
    return (height: number) => {
      if (height === last) return;
      last = height;
      void invoke("size_popover", { height }).catch(() => {});
    };
  })(),
  onPopover: (handler) => {
    void listen<boolean>("popover-visible", (event) => handler(event.payload));
    // The window may have been shown before this page was listening.
    void invoke<boolean>("popover_state").then((visible) => visible && handler(true));
  },
  quit: () => void invoke("quit_app").catch(() => {}),
  reveal: (path) => invoke("reveal_path", { path }),
  chooseFolder: (title, start) => invoke<string | null>("choose_folder", { title, start: start ?? null }),
  captureDisplay: (width, height) => invoke<ArrayBuffer>("capture_display", { width, height }).then((b) => new Uint8Array(b)),
  openAtLogin: () => invoke<boolean>("login_item_state").catch(() => null),
  setOpenAtLogin: (on) => invoke("login_item_set", { on }),
};

/**
 * A page in a browser: the engine is whatever serves this page (or a proxy
 * in front of it), named by `#token=...`; nothing can be started from here.
 */
const browserToken = (() => {
  const token = new URLSearchParams(location.hash.replace(/^#/, "")).get("token");
  // As the engine's own studio does: the token leaves the address bar at once.
  if (token) history.replaceState(null, "", location.pathname + location.search);
  return token;
})();

const browserHost: Host = {
  kind: "browser",
  async info() {
    const token = browserToken;
    return {
      os: "browser",
      version: "",
      bundled: false,
      running: token ? { url: location.origin, token } : null,
      managed: false,
      problem: null,
    };
  },
  start() {
    return this.info();
  },
  restart: () => Promise.reject(new Error("A browser cannot restart the engine.")),
  socket: browserSocket,
  openExternal: (url) => void window.open(url, "_blank", "noopener"),
  setTray: () => {},
  onTrayAction: () => {},
  showMain: () => {},
  hidePopover: () => {},
  sizePopover: () => {},
  onPopover: (handler) => {
    handler(true);
    // A browser has no tray. A test or a recording closes and opens the popover with this.
    (window as unknown as { __glancePopover?: (visible: boolean) => void }).__glancePopover = handler;
  },
  quit: () => {},
  reveal: () => Promise.reject(new Error("A browser cannot open folders.")),
  chooseFolder: () => Promise.resolve(null),
  captureDisplay: () => Promise.reject(new Error("A browser shares the screen itself.")),
  openAtLogin: () => Promise.resolve(null),
  setOpenAtLogin: () => Promise.reject(new Error("A browser cannot start at login.")),
};

export const host: Host = "__TAURI_INTERNALS__" in window ? appHost : browserHost;
