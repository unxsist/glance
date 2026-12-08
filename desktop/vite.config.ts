import { defineConfig } from "vitest/config";
import { engineProxy } from "./scripts/engine-proxy.mjs";

// The app is served to the Tauri webview; `npm run dev` in a plain browser
// also works against a running engine when GLANCE_ENGINE is its address
// (see README, "In a browser").
export default defineConfig({
  clearScreen: false,
  plugins: [engineProxy(process.env.GLANCE_ENGINE)],
  server: { port: 1420, strictPort: true, host: "127.0.0.1" },
  build: {
    target: "es2022",
    outDir: "dist",
    emptyOutDir: true,
    sourcemap: false,
    // Two pages: the window, and the tray popover in its own small window.
    rollupOptions: { input: { main: "index.html", tray: "tray.html" } },
  },
  test: { environment: "node", include: ["tests/**/*.test.ts"] },
});
