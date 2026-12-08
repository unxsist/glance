// Puts an engine's studio socket on the same address as the page.
//
// The engine refuses a WebSocket whose Origin is not its own address (a web
// page must not reach it). The app's Rust side sends no Origin; a page in a
// plain browser cannot do that, so for development and for the engine test
// this forwards `/studio/socket` to the engine without the Origin header.
// Only ever bound to 127.0.0.1, and the engine still asks for its token.

import net from "node:net";

/** Handles an HTTP server's `upgrade` event by piping it to the engine at `target` (http://host:port). */
export function forwardUpgrade(target) {
  const engine = new URL(target);
  return (request, socket, head) => {
    if (!request.url?.startsWith("/studio/socket")) {
      socket.destroy();
      return;
    }
    const upstream = net.connect(Number(engine.port || 80), engine.hostname, () => {
      const lines = [`GET ${request.url} HTTP/1.1`, `Host: ${engine.host}`];
      for (let i = 0; i < request.rawHeaders.length; i += 2) {
        const name = request.rawHeaders[i];
        if (/^(host|origin)$/i.test(name)) continue;
        lines.push(`${name}: ${request.rawHeaders[i + 1]}`);
      }
      upstream.write(`${lines.join("\r\n")}\r\n\r\n`);
      if (head?.length) upstream.write(head);
      upstream.pipe(socket);
      socket.pipe(upstream);
    });
    upstream.on("error", () => socket.destroy());
    socket.on("error", () => upstream.destroy());
  };
}

/** A Vite plugin: with GLANCE_ENGINE=http://127.0.0.1:47474, `npm run dev` in a browser reaches that engine. */
export function engineProxy(target) {
  return {
    name: "glance-engine-proxy",
    configureServer(server) {
      if (!target) return;
      const forward = forwardUpgrade(target);
      server.httpServer?.on("upgrade", (request, socket, head) => {
        if (request.url?.startsWith("/studio/socket")) forward(request, socket, head);
      });
    },
  };
}
