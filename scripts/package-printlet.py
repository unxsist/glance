#!/usr/bin/env python3
"""Refresh Printlet's two public downloads and small standalone interactive demo.

Run after building the CAD, X1C projects, firmware, Wasm and simulator captures.
Only an explicit list of assets goes into the ZIPs. No personal configuration.
"""
import base64
import hashlib
import json
import mimetypes
from pathlib import Path
import re
import shutil
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CASE = ROOT / "hardware/cases/printlet"
WEB = ROOT / "docs/printlet"
SITE = ROOT / "docs/site"


def uri(path):
    kind = mimetypes.guess_type(path)[0] or "application/octet-stream"
    return f"data:{kind};base64," + base64.b64encode(path.read_bytes()).decode()


def offline_demo():
    """Standalone file. No requests, installer, ports or server needed."""
    html = (WEB / "index.html").read_text()
    html = html[:html.index('  <section id="flash"')] + "</main>\n</body></html>"
    html = re.sub(r'<section id="print".*?</section>', '', html, flags=re.S)
    html = re.sub(r'<link [^>]+>|<script [^>]+></script>|<meta property="og:[^>]+>', '', html)
    html = re.sub(r'<header.*?</header>', '''<header class="top"><div class="wrap">
      <a class="brand" href="#main"><img src="../site/img/mark.webp" alt="" width="37" height="37"><b>GLANCE</b></a>
      <a class="btn sm pri" href="#design">Design an insert</a></div></header>''', html, flags=re.S)
    html = re.sub(r'<p class="compat">.*?</p>', '''<p class="compat">This demo runs offline.
      Live tracking needs Glance on a computer. The sample reports never connect to a printer.</p>''', html)
    html = html.replace('href="#print"', 'href="#design"').replace("Get print files", "Design an insert")
    html = html.replace("3D-printable desk toy", "Interactive preview · offline")
    html = re.sub(r'((?:src|href)=")(\.\.?/[^"]+)"',
                  lambda m: m[1]+uri(WEB / m[2])+'"', html)
    # Use the same fonts, icons, controls, screen images and layout as the product page.
    css = (SITE / "css/site.css").read_text()
    css = re.sub(r'url\((\.\./[^)]+)\)', lambda m: "url("+uri(SITE / "css" / m[1])+")", css)
    css += (WEB / "printlet.css").read_text()
    html = html.replace("</head>", "<style>"+css+"</style></head>")
    data = base64.b64encode((WEB / "printlet.wasm").read_bytes()).decode()
    js = f'window.printletImage=Uint8Array.from(atob("{data}"),c=>c.charCodeAt(0));\n'
    js += (WEB / "badge.js").read_text()
    assets = {name:uri(WEB / (name + ".png")) for name in
              ("screen", "printlet-paused", "printlet-stale", "printlet-error", "printlet-done", "printlet-cat")}
    js += "const embeddedScreens=" + json.dumps(assets,sort_keys=True) + ";\n"
    js += (WEB / "simulator.js").read_text().replace('"./" + file + ".png"', 'embeddedScreens[file]')
    js += (WEB / "printlet.js").read_text().split('const boards =')[0]
    return html.replace("</body>", "<script>"+js+"</script></body>").encode()


def package(size, board, demo):
    folder = CASE / "print"
    if size == "2.8in":
        folder /= size
    project = f"printlet-{size}-x1c.3mf"
    files = {project: (CASE / "bambu" / project).read_bytes(), "Play-Printlet.html": demo}
    files["Build-Printlet.pdf"] = (WEB / "Build-Printlet.pdf").read_bytes()
    for path in folder.glob("*"):
        dest = {".3mf": "Parts", ".step": "STEP", ".stl": "STL"}.get(path.suffix)
        if dest:
            files[dest + "/" + path.name] = path.read_bytes()
    for name in (f"manifest-{board}.json", f"printlet-{board}.bin"):
        files["Firmware/" + name] = (WEB / "firmware" / name).read_bytes()
    for name in ("printlet.md", "printlet-firmware.md"):
        files["Guide/" + name] = (WEB.parent / name).read_bytes()
    for name in ("pair.webp", "exploded.webp", "standalone.png", "screen.png", "printlet-paused.png", "printlet-cat.png"):
        files["Guide/printlet/" + name] = (WEB / name).read_bytes()
    files["START-HERE.txt"] = (CASE / "START-HERE.txt").read_bytes()
    files["Licences/Hardware.txt"] = (ROOT / "hardware/LICENSE").read_bytes()
    files["Licences/Software.txt"] = (ROOT / "LICENSE").read_bytes()
    for path in (SITE / "fonts").glob("*-OFL.txt"):
        files["Licences/" + path.name] = path.read_bytes()
    files["SHA256SUMS"] = "".join(f"{hashlib.sha256(files[k]).hexdigest()}  {k}\n" for k in sorted(files)).encode()
    archive = WEB / f"printlet-{size}.zip"
    with zipfile.ZipFile(archive, "w") as z:
        for name in sorted(files):
            z.writestr(zipfile.ZipInfo(name), files[name], zipfile.ZIP_DEFLATED)
    print(archive.name, len(files), "files")


if __name__ == "__main__":
    demo = offline_demo()
    shutil.copyfile(CASE / "bambu/printlet-one-plate-x1c.3mf", WEB / "printlet-one-plate-x1c.3mf")
    for size, board in [("2.4in", "2432s024"), ("2.8in", "2432s028")]:
        package(size, board, demo)
