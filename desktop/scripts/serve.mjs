// Serves the built front end (dist/) on 127.0.0.1 for the scripts that look
// at it in a headless browser, optionally with an engine's socket behind it.

import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { forwardUpgrade } from "./engine-proxy.mjs";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "dist");
const types = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".css": "text/css", ".png": "image/png", ".jpg": "image/jpeg", ".ttf": "font/ttf", ".json": "application/json" };

/** Resolves with `{ url, close }`. `engine` is an engine address (http://host:port) to put behind /studio/socket. */
export function serveDist({ engine } = {}) {
  if (!fs.existsSync(path.join(root, "index.html"))) throw new Error("dist/ is missing: run `npm run build` first");
  const server = http.createServer((request, response) => {
    const name = decodeURIComponent(new URL(request.url, "http://x").pathname);
    const file = path.join(root, name === "/" ? "index.html" : name);
    if (!file.startsWith(root) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
      response.writeHead(404).end("not found");
      return;
    }
    response.writeHead(200, { "Content-Type": types[path.extname(file)] ?? "application/octet-stream", "Cache-Control": "no-store" });
    fs.createReadStream(file).pipe(response);
  });
  if (engine) server.on("upgrade", forwardUpgrade(engine));
  else server.on("upgrade", (_request, socket) => socket.destroy());
  return new Promise((resolve) => {
    server.listen(0, "127.0.0.1", () => {
      const url = `http://127.0.0.1:${server.address().port}`;
      resolve({
        url,
        close: () =>
          new Promise((done) => {
            server.close(done);
            // A browser keeps its connections open; do not wait for it to let go.
            server.closeAllConnections();
          }),
      });
      server.unref();
    });
  });
}

/** The Chromium or Chrome to drive: $CHROME, else the first one on PATH. */
export function findBrowser() {
  if (process.env.CHROME) return process.env.CHROME;
  const names = ["chromium", "chromium-browser", "google-chrome", "google-chrome-stable", "chrome"];
  for (const dir of (process.env.PATH ?? "").split(path.delimiter)) {
    for (const name of names) {
      const candidate = path.join(dir, name);
      if (fs.existsSync(candidate)) return candidate;
    }
  }
  for (const candidate of ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "C:/Program Files/Google/Chrome/Application/chrome.exe", "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe"]) {
    if (fs.existsSync(candidate)) return candidate;
  }
  throw new Error("no Chromium or Chrome found; set CHROME to its path");
}
