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
// they need nothing installed beside them; macOS has it built in. On Windows
// that runtime uses Microsoft's C++ runtime, which not every Windows has: its
// two DLLs are copied beside the programs (Microsoft allows such app-local
// copies) and tauri.windows.conf.json installs them there.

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
    // The static Foundation asks the linker for curl.lib; the Windows SDK has it as libcurl.lib,
    // which needs the zlib and Brotli beside it.
    if (process.platform === "win32") {
      for (const flag of ["/NODEFAULTLIB:curl.lib", "libcurl.lib", "zlibstatic.lib", "brotlidec.lib", "brotlicommon.lib"]) command.push("-Xlinker", flag);
    }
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

if (process.platform === "win32") {
  const arch = triple.startsWith("aarch64") ? "arm64" : "x64";
  for (const dll of ["msvcp140.dll", "vcruntime140.dll"]) {
    fs.copyFileSync(cppRuntime(dll, arch), path.join(binaries, dll));
    console.log(`${path.relative(process.cwd(), path.join(binaries, dll))}  (Microsoft C++ runtime)`);
  }
}

/** A DLL of Microsoft's C++ runtime from the redistributable files of an installed Visual Studio. */
function cppRuntime(name, arch) {
  const vswhere = path.join(process.env["ProgramFiles(x86)"] || "C:\\Program Files (x86)", "Microsoft Visual Studio", "Installer", "vswhere.exe");
  const installs = fs.existsSync(vswhere)
    ? execFileSync(vswhere, ["-products", "*", "-property", "installationPath"], { encoding: "utf8" }).split(/\r?\n/).filter(Boolean)
    : [];
  for (const install of installs) {
    const redist = path.join(install, "VC", "Redist", "MSVC");
    if (!fs.existsSync(redist)) continue;
    for (const version of fs.readdirSync(redist).sort().reverse()) {
      const folder = path.join(redist, version, arch);
      if (!fs.existsSync(folder)) continue;
      for (const crt of fs.readdirSync(folder).filter((d) => /^Microsoft\.VC\d+\.CRT$/.test(d))) {
        const file = path.join(folder, crt, name);
        if (fs.existsSync(file)) return file;
      }
    }
  }
  throw new Error(`${name} not found: install Visual Studio's C++ build tools, which carry the redistributable files`);
}
