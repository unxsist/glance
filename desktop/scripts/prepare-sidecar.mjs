// Builds the engine (`glanced`) and its command-line client (`glancectl`)
// from the Swift package in ../app and puts them where the Tauri bundle
// expects its side binaries: src-tauri/binaries/<name>-<target triple>.
//
//   npm run sidecar                  release build, then copy
//   npm run sidecar -- --debug       debug build (fast to compile, slow to render)
//   npm run sidecar -- --no-build    copy what an earlier `swift build` left
//
// GLANCE_SWIFT_BUILD_PATH names the Swift build folder (default ../app/.build).
// There is no engine for Windows yet: there this does nothing and says so,
// and the app is built without one.

import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const app = path.resolve(here, "..", "..", "app");
const binaries = path.resolve(here, "..", "src-tauri", "binaries");
const args = process.argv.slice(2);
const configuration = args.includes("--debug") ? "debug" : "release";

if (process.platform === "win32") {
  console.log("No engine for Windows yet (see desktop/README.md): the app is built without one.");
  process.exit(0);
}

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
    // The Swift runtime is part of macOS; a Linux desktop does not have it, so it is linked in.
    if (process.platform === "linux") command.push("--static-swift-stdlib");
    console.log(`swift ${command.join(" ")}`);
    execFileSync("swift", command, { stdio: "inherit" });
  }
}

fs.mkdirSync(binaries, { recursive: true });
for (const product of ["glanced", "glancectl"]) {
  const built = path.join(buildPath, configuration, product);
  if (!fs.existsSync(built)) throw new Error(`${built} is missing: build it first (without --no-build)`);
  const target = path.join(binaries, `${product}-${triple}`);
  fs.copyFileSync(built, target);
  fs.chmodSync(target, 0o755);
  console.log(`${path.relative(process.cwd(), target)}  ${(fs.statSync(target).size / 1e6).toFixed(1)} MB`);
}
