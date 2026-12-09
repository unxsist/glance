// Builds the engine (`glanced`) and its command-line client (`glancectl`)
// from the Swift package in ../app and puts them where the Tauri bundle
// expects its side binaries: src-tauri/binaries/<name>-<target triple>.
//
//   npm run sidecar                  release build, then copy
//   npm run sidecar -- --debug       debug build (fast to compile, slow to render)
//   npm run sidecar -- --no-build    copy what an earlier `swift build` left
//
// GLANCE_SWIFT_BUILD_PATH names the Swift build folder (default ../app/.build).
// The Swift runtime is linked into both programs on Linux and Windows, so
// they need nothing installed beside them; macOS has it built in.

import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const app = path.resolve(here, "..", "..", "app");
const binaries = path.resolve(here, "..", "src-tauri", "binaries");
const args = process.argv.slice(2);
const configuration = args.includes("--debug") ? "debug" : "release";

const triple =
  process.env.TAURI_ENV_TARGET_TRIPLE ||
  execFileSync("rustc", ["-vV"], { encoding: "utf8" })
    .split("\n")
    .find((line) => line.startsWith("host:"))
    ?.slice(5)
    .trim();
if (!triple) throw new Error("could not tell the target triple: is rustc installed?");

const buildPath = path.resolve(process.env.GLANCE_SWIFT_BUILD_PATH || path.join(app, ".build"));
if (!args.includes("--no-build")) {
  for (const product of ["glanced", "glancectl"]) {
    const command = ["build", "--package-path", app, "--build-path", buildPath, "-c", configuration, "--product", product];
    // The Swift runtime is part of macOS; a Linux or Windows desktop does not have it, so it is linked in.
    if (process.platform !== "darwin") command.push("--static-swift-stdlib");
    console.log(`swift ${command.join(" ")}`);
    execFileSync("swift", command, { stdio: "inherit" });
  }
}

const exe = process.platform === "win32" ? ".exe" : "";
// SwiftPM's own build system puts products in <build>/<configuration>; the
// newer one (the default on Windows) in <build>/out/Products/<Configuration>-<platform>-<arch>.
function builtProduct(product) {
  const classic = path.join(buildPath, configuration, product + exe);
  if (fs.existsSync(classic)) return classic;
  const products = path.join(buildPath, "out", "Products");
  const wanted = configuration === "debug" ? "Debug-" : "Release-";
  for (const dir of fs.existsSync(products) ? fs.readdirSync(products) : []) {
    const candidate = path.join(products, dir, product + exe);
    if (dir.startsWith(wanted) && fs.existsSync(candidate)) return candidate;
  }
  return classic;
}

fs.mkdirSync(binaries, { recursive: true });
for (const product of ["glanced", "glancectl"]) {
  const built = builtProduct(product);
  if (!fs.existsSync(built)) throw new Error(`${built} is missing: build it first (without --no-build)`);
  const target = path.join(binaries, `${product}-${triple}${exe}`);
  fs.copyFileSync(built, target);
  fs.chmodSync(target, 0o755);
  console.log(`${path.relative(process.cwd(), target)}  ${(fs.statSync(target).size / 1e6).toFixed(1)} MB`);
}
