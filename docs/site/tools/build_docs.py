"""Build the site's documentation and case pages from the repository's Markdown.

    uv run --with markdown-it-py==4.0.0 --with mdit-py-plugins==0.5.0 --with pillow \
        python docs/site/tools/build_docs.py [--check]

Sources and pages (paths under docs/, served under /glance/):

    docs/README.md                    -> guide/index.html          the documentation index
    docs/<name>.md                    -> guide/<name>/index.html   one page per document
    hardware/README.md                -> cases/index.html          the printable cases
    hardware/cases/<case>/README.md   -> cases/<case>/index.html   one page per case
    docs/site/vendor/THIRD_PARTY.md   -> credits/index.html        fonts and libraries

Links are rewritten so that nothing points at a Markdown file: a link to another
document goes to its page (anchors kept), source files and folders go to GitHub,
the changelog goes to GitHub Releases, pictures are served from this site (the
case renders and widget shots are copied into site/img/ as WebP). Every link and
anchor is checked; the build fails on one that resolves to nothing.

The hardware READMEs are written by the people who design the cases and carry
notes about what has been printed so far. The site presents the product, so this
script leaves those notes out (HW_RULES below) and prints every rule it applied.
A rule that no longer matches, or caveat wording that no rule covers, is
reported, so a changed README is noticed. --check exits non-zero on either.
"""
from __future__ import annotations

import html
import io
import os
import posixpath
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

from markdown_it import MarkdownIt
from mdit_py_plugins.anchors import anchors_plugin
from PIL import Image

REPO = Path(__file__).resolve().parents[3]
DOCS = REPO / "docs"
GH = "https://github.com/unxsist/glance"
RELEASES = GH + "/releases"
CASES = ["pod", "console", "terminal", "radio", "link"]
LIVE = {"terminal", "console", "radio"}  # the three cases on the home page

# Short names for the sidebar and for links whose text is a file name.
SHORT = {
    "desktop-app": "The desktop app", "runtime": "Runtime", "web-studio": "Web studio", "mac-app": "The Mac menu bar app",
    "serial": "Serial and flashing", "wireless": "Boards on Wi-Fi", "wall": "A wall of boards",
    "cockpit": "Agent cockpit", "agents": "Agents", "opencode": "OpenCode", "t3": "T3 Code",
    "agent-api": "Agent API", "screens": "Desk pages", "deck": "Deck", "printer": "Printer",
    "printlet": "Build a Printlet", "printlet-firmware": "Printlet firmware",
    "overhead": "Overhead", "widgets": "Widgets", "make": "Make a page",
    "widget-brief": "The widget brief", "hud-kit": "HUD kit", "protocol": "Wire protocol",
}
GROUP_ICON = {"Running Glance": "i-monitor", "Agents": "i-agent", "Pages": "i-sparkle", "The link": "i-usb"}

# ---------------------------------------------------------------------------------------------
# The hardware READMEs: what the site leaves out. Literal text; any run of whitespace in `old`
# matches any run of whitespace in the README (they are hard-wrapped).

@dataclass
class Rule:
    files: str      # regex on the repo path
    kind: str       # sub | drop_section | rename | drop_col | drop_items
    old: str
    new: str = ""
    why: str = ""
    hits: list = field(default_factory=list)

R = Rule
HW_RULES = [
    R(r"hardware/README", "sub", "; the few numbers no drawing gives are marked there as estimates", "",
      "\"the few numbers no drawing gives are marked there as estimates\""),
]

# Wording that marks a caveat. Anything left after the rules is reported.
CAVEAT = re.compile(r"not (yet )?(been )?(printed|tried|tested|verified|confirmed)|untested|untried|unverified|"
                    r"has not been|have not been|nobody|in CAD only|stable in CAD|room in CAD|"
                    r"\brenders?\b(?! the)|from (one|a) photo|estimate|fit test(?!\b.*Print this first)", re.I)
CAVEAT_OK = re.compile(r"renders and the listing|render\.py|renders?\s*$|\| `fit_test`|Fit test \||fit-test\.", re.I)


def flex(s: str) -> str:
    return "".join(r"\s+" if p.isspace() else re.escape(p) for p in re.split(r"(\s+)", s) if p)


def sections(md: str):
    """Split into (heading line or '', level, body) chunks, ignoring code fences."""
    out, cur, lvl, body, fence = [], "", 0, [], False
    for line in md.split("\n"):
        if line.startswith("```"):
            fence = not fence
        m = None if fence else re.match(r"^(#{1,6}) ", line)
        if m:
            out.append([cur, lvl, "\n".join(body)])
            cur, lvl, body = line, len(m.group(1)), []
        else:
            body.append(line)
    out.append([cur, lvl, "\n".join(body)])
    return out


def join(secs) -> str:
    return "\n".join((h + "\n" if h else "") + b for h, _, b in secs)


def blocks(body: str) -> list[str]:
    return re.split(r"\n\s*\n", body)


def apply_hw_rules(rel: str, md: str, log: list) -> str:
    for r in HW_RULES:
        if not re.search(r.files, rel):
            continue
        before = md
        if r.kind == "sub":
            md, n = re.subn(flex(r.old), lambda m: r.new, md)
        elif r.kind == "sub_re":
            md, n = re.subn(r.old, r.new, md)
        elif r.kind == "rename":
            md, n = re.subn(r"^(#{1,6}) " + re.escape(r.old) + r"\s*$", lambda m: f"{m.group(1)} {r.new}", md, flags=re.M)
        elif r.kind == "drop_section":
            secs, n = sections(md), 0
            keep, skip_lvl = [], None
            for s in secs:
                if skip_lvl is not None and (s[1] == 0 or s[1] > skip_lvl):
                    continue
                skip_lvl = None
                if s[0] and re.search(r.old, s[0]):
                    skip_lvl, n = s[1], n + 1
                    continue
                keep.append(s)
            md = join(keep)
        elif r.kind == "drop_para":
            n = 0
            secs = sections(md)
            for s in secs:
                bl = blocks(s[2])
                kept = [b for b in bl if not re.match(r.old, b.strip())]
                n += len(bl) - len(kept)
                s[2] = "\n\n".join(kept)
            md = join(secs)
        elif r.kind in ("drop_items", "drop_paras_in", "drop_col"):
            n = 0
            secs = sections(md)
            for s in secs:
                if not (s[0] and re.search(r"^#+ " + r.old, s[0])):
                    continue
                if r.kind == "drop_items":
                    items = re.split(r"\n(?=- )", s[2])
                    kept = [it for it in items if not (it.lstrip().startswith("- ") and re.search(r.new, it.lstrip()[2:], re.M))]
                    n += len(items) - len(kept)
                    s[2] = "\n".join(kept)
                elif r.kind == "drop_paras_in":
                    bl = blocks(s[2])
                    kept = [b for b in bl if not b.strip() or b.strip().startswith("|")]
                    n += len(bl) - len(kept)
                    s[2] = "\n\n" + "\n\n".join(b.strip("\n") for b in kept if b.strip()) + "\n"
                else:
                    lines = s[2].split("\n")
                    rows = [i for i, l in enumerate(lines) if l.startswith("|")]
                    if rows:
                        head = [c.strip() for c in lines[rows[0]].strip("|").split("|")]
                        if r.new in head:
                            col = head.index(r.new)
                            for i in rows:
                                cells = lines[i].strip().strip("|").split("|")
                                del cells[col]
                                lines[i] = "|" + "|".join(cells) + "|"
                            n = 1
                    s[2] = "\n".join(lines)
            md = join(secs)
        else:
            raise ValueError(r.kind)
        if n == 0:
            log.append(f"  RULE NOT USED {rel}: {r.kind} {r.why or r.old[:60]!r}")
        else:
            r.hits.append(rel)
            log.append(f"  - {rel}: {r.why}")
    # anything that still reads like a caveat
    fence = False
    for i, line in enumerate(md.split("\n"), 1):
        if line.startswith("```"):
            fence = not fence
        if fence or CAVEAT_OK.search(line):
            continue
        if CAVEAT.search(line):
            log.append(f"  LEFT {rel}:{i}: {line.strip()[:120]}")
    return md


# ---------------------------------------------------------------------------------------------
# Pages

@dataclass
class Page:
    src: str          # repo path of the Markdown
    out: str          # path under docs/
    kind: str         # guide-index | guide | cases-index | case | credits
    key: str = ""
    md: str = ""
    title: str = ""
    lead: str = ""
    body: str = ""
    toc: list = field(default_factory=list)
    slugs: set = field(default_factory=set)
    group: str = ""

    @property
    def url_dir(self) -> str:  # the page's folder, relative to docs/
        return posixpath.dirname(self.out)


def git(*args, text=True):
    return subprocess.run(["git", "-C", str(REPO), *args], capture_output=True, text=text, check=True).stdout


# Everything outside docs/ is read as committed (HEAD), so work in progress in another part of
# the repository (a case being redrawn, its renders) never reaches the site half-done.
HEAD_SIZE: dict[str, int] = {}
for line in git("ls-tree", "-r", "-l", "HEAD").split("\n"):
    if "\t" in line:
        meta, path = line.split("\t", 1)
        HEAD_SIZE[path] = int(meta.split()[3]) if meta.split()[3] != "-" else 0
TRACKED = set(HEAD_SIZE)


def committed(path: str) -> bytes:
    return git("show", f"HEAD:{path}", text=False)
TRACKED_DIRS = {posixpath.dirname(p) for p in TRACKED}
for d in list(TRACKED_DIRS):
    while d:
        d = posixpath.dirname(d)
        TRACKED_DIRS.add(d)


def gh_slug(text: str, seen: dict) -> str:
    s = re.sub(r"[^\w\- ]", "", text.strip().lower()).replace(" ", "-")
    n = seen.get(s, 0)
    seen[s] = n + 1
    return s if n == 0 else f"{s}-{n}"


def make_md() -> MarkdownIt:
    md = MarkdownIt("commonmark", {"html": True, "typographer": False}).enable(["table", "strikethrough"])
    seen: dict = {}
    md.use(anchors_plugin, min_level=2, max_level=4, permalink=True, permalinkSymbol="#",
           permalinkBefore=False, permalinkSpace=True, slug_func=lambda t: gh_slug(t, seen))
    md._seen = seen  # reset per page
    return md


MD = make_md()


def render(text: str) -> str:
    MD._seen.clear()
    return MD.render(text)


def first_h1(md: str) -> tuple[str, str]:
    m = re.search(r"^# (.+)\n", md, re.M)
    return (m.group(1).strip(), md[: m.start()] + md[m.end():]) if m else ("", md)


def inline(text: str) -> str:
    return MD.renderInline(text)


def build_pages(log: list) -> list[Page]:
    pages: list[Page] = []
    # documentation
    groups: dict[str, list[tuple[str, str]]] = {}
    readme = (DOCS / "README.md").read_text()
    for sec in sections(readme):
        if sec[1] == 2:
            for row in re.finditer(r"^\| \[([\w-]+)\.md\]\([\w-]+\.md\) \| (.+) \|$", sec[2], re.M):
                groups.setdefault(sec[0][3:].strip(), []).append((row.group(1), row.group(2)))
    order = [k for g in groups.values() for k, _ in g]
    for name in sorted(p.stem for p in DOCS.glob("*.md")):
        if name != "README" and name not in order:
            raise SystemExit(f"docs/{name}.md is not listed in docs/README.md")
    pages.append(Page("docs/README.md", "guide/index.html", "guide-index", md=readme))
    for g, rows in groups.items():
        for k, _ in rows:
            pages.append(Page(f"docs/{k}.md", f"guide/{k}/index.html", "guide", key=k, group=g, md=(DOCS / f"{k}.md").read_text()))
    # cases
    pages.append(Page("hardware/README.md", "cases/index.html", "cases-index",
                      md=apply_hw_rules("hardware/README.md", committed("hardware/README.md").decode(), log)))
    for c in CASES:
        rel = f"hardware/cases/{c}/README.md"
        pages.append(Page(rel, f"cases/{c}/index.html", "case", key=c, md=apply_hw_rules(rel, committed(rel).decode(), log)))
    pages.append(Page("docs/site/vendor/THIRD_PARTY.md", "credits/index.html", "credits",
                      md=(DOCS / "site/vendor/THIRD_PARTY.md").read_text()))
    for p in pages:
        p.title, rest = first_h1(p.md)
        if p.kind in ("case", "cases-index", "credits", "guide-index"):
            # the first paragraph is the lead
            bl = rest.strip("\n").split("\n\n", 1)
            p.lead, rest = bl[0], (bl[1] if len(bl) > 1 else "")
        p.md = rest
    return pages, groups


# ---------------------------------------------------------------------------------------------
# Links

PAGE_OF: dict[str, Page] = {}
ERRORS: list[str] = []
ASSETS: dict[str, str] = {}  # repo path of a picture outside docs/ -> path under docs/
IMG_EXT = (".png", ".jpg", ".jpeg", ".gif", ".webp")


def asset_for(p: str) -> str:
    if p not in ASSETS:
        if p.startswith("hardware/cases/"):
            m = re.match(r"hardware/cases/([\w-]+)/img/(.+)\.\w+$", p)
            ASSETS[p] = f"site/img/hw/{m.group(1)}/{m.group(2)}.webp"  # 2.8in/hero.jpg stays apart from hero.jpg
        else:
            ASSETS[p] = "site/img/docs/" + p.replace("/", "-").rsplit(".", 1)[0] + (".gif" if p.endswith(".gif") else ".webp")
        copy_asset(p, ASSETS[p])
    return ASSETS[p]


def rel_from(page: Page, target: str) -> str:
    r = posixpath.relpath(target or ".", page.url_dir or ".")
    if r == ".":
        return "./"
    if (target == "" or target.endswith("/")) and not r.endswith("/"):
        r += "/"
    return r


def page_url(page: Page, target: Page, frag: str = "") -> str:
    d = posixpath.dirname(target.out)
    r = rel_from(page, (d + "/") if d else "")
    if r in ("./", "."):
        r = "./"
    return r + (("#" + frag) if frag else "")


def check_frag(page: Page, target: Page, frag: str, href: str):
    if frag and frag not in target.slugs:
        ERRORS.append(f"{page.src}: anchor #{frag} not on {target.src} ({href})")


def resolve(page: Page, href: str, is_img: bool) -> str:
    raw = html.unescape(href)
    if raw.startswith("#"):
        check_frag(page, page, raw[1:], href)
        return href
    if raw.startswith(("mailto:", "data:")):
        return href
    m = re.match(r"https://github\.com/unxsist/glance/(?:blob|tree|raw)/main/([^#?]*)(#.*)?$", raw)
    if m:
        raw = "/" + m.group(1) + (m.group(2) or "")  # treat as a repo path
    elif raw.startswith(("http://", "https://")):
        gm = re.match(r"(https://github\.com/[^/]+/[^/]+)/blob/[^#]+\.md(#.*)?$", raw)
        if gm:  # someone else's Markdown on GitHub: link the project instead
            return gm.group(1)
        return href
    path, _, frag = raw.partition("#")
    if path.startswith("/"):
        p = path.lstrip("/")
    else:
        p = posixpath.normpath(posixpath.join(posixpath.dirname(page.src), path)) if path else page.src
    p = p.rstrip("/")
    is_dir = path.endswith("/") or p in TRACKED_DIRS
    if p == "README.md":
        return page_url(page, PAGE_OF["@home"])
    if p == "CHANGELOG.md":
        return RELEASES
    if p in PAGE_OF:
        t = PAGE_OF[p]
        check_frag(page, t, frag, href)
        return page_url(page, t, frag)
    if p in ("hardware", "hardware/cases"):
        return page_url(page, PAGE_OF["hardware/README.md"])
    m = re.match(r"hardware/cases/([\w-]+)(/print(/2\.8in)?)?$", p)
    if m and f"hardware/cases/{m.group(1)}/README.md" in PAGE_OF:
        to = ("downloads-28" if m.group(3) else "downloads") if m.group(2) else frag
        return page_url(page, PAGE_OF[f"hardware/cases/{m.group(1)}/README.md"], to)
    if p.endswith(".md"):
        ERRORS.append(f"{page.src}: link to Markdown with no page: {href}")
        return href
    if p.startswith("docs/") and (REPO / p).exists():
        return rel_from(page, p[5:] + ("/" if is_dir else "")) + (("#" + frag) if frag else "")
    if is_img or p.lower().endswith(IMG_EXT):
        if p in TRACKED:
            return rel_from(page, asset_for(p))
        ERRORS.append(f"{page.src}: picture not in the repository: {href}")
        return href
    if p in TRACKED:
        return f"{GH}/blob/main/{p}" + (("#" + frag) if frag else "")
    if p in TRACKED_DIRS:
        return f"{GH}/tree/main/{p}"
    ERRORS.append(f"{page.src}: link to nothing: {href}")
    return href


def rewrite_links(page: Page, s: str) -> str:
    def attr(m):
        name, val = m.group(1), m.group(2)
        return f'{name}="{html.escape(resolve(page, val, name == "src"), quote=True)}"'
    s = re.sub(r'\b(href|src)="([^"]*)"', attr, s)

    # link text that is a file name becomes the page's name
    def text(m):
        href, label = m.group(1), m.group(2)
        k = re.fullmatch(r"([\w-]+)\.md", re.sub(r"</?code>", "", label))
        if k and k.group(1) in SHORT:
            return f'<a href="{href}">{SHORT[k.group(1)]}</a>'
        if label == "project README":
            return f'<a href="{href}">project page</a>'
        if k and k.group(1) == "README":
            return f'<a href="{href}">the overview</a>'
        k = re.fullmatch(r"([\w-]+)\.md(, .+)", label)
        if k and k.group(1) in SHORT:
            return f'<a href="{href}">{SHORT[k.group(1)]}{k.group(2)}</a>'
        if re.fullmatch(r"(<code>)?CHANGELOG\.md(</code>)?", label):
            return f'<a href="{href}">the releases</a>'
        return m.group(0)
    return re.sub(r'<a href="([^"]*)">(.*?)</a>', text, s)


# ---------------------------------------------------------------------------------------------
# HTML touches

SIZE_CACHE: dict[str, tuple[int, int]] = {}


def img_size(page: Page, src: str):
    if src.startswith("http"):
        return None
    p = (DOCS / posixpath.normpath(posixpath.join(page.url_dir, html.unescape(src)))).resolve()
    if str(p) not in SIZE_CACHE:
        try:
            with Image.open(p) as im:
                SIZE_CACHE[str(p)] = im.size
        except Exception:
            ERRORS.append(f"{page.src}: cannot open picture {src}")
            SIZE_CACHE[str(p)] = None
    return SIZE_CACHE[str(p)]


def touch_images(page: Page, s: str) -> str:
    def fix(m):
        tag = m.group(0)
        src = re.search(r'src="([^"]*)"', tag).group(1)
        size = img_size(page, src)
        add = ' loading="lazy" decoding="async"'
        w = re.search(r'\bwidth="(\d+)"', tag)
        if size:
            if w and not re.search(r'\bheight="', tag):
                add += f' height="{round(int(w.group(1)) * size[1] / size[0])}"'
            elif not w:
                add += f' width="{size[0]}" height="{size[1]}"'
        return tag[:-1].rstrip("/").rstrip() + add + ">"
    return re.sub(r"<img\b[^>]*>", fix, s)


def touch_pictures(s: str) -> str:
    """Two or more paragraphs in a row that hold one picture each become a gallery."""
    one = r'<p>(?:<a [^>]*>)?<img [^>]*>(?:</a>)?</p>'
    def fix(m):
        pics = re.findall(r'<p>(.*?)</p>', m.group(0), re.S)
        return f'<div class="gallery" style="--n:{min(len(pics), 3)}">' + "".join(f"<figure>{p}</figure>" for p in pics) + "</div>\n"
    return re.sub(rf'(?:{one}\s*){{2,}}', fix, s)


def touch_tables(s: str) -> str:
    def fix(m):
        t = m.group(0)
        cells = re.findall(r"<t[dh](?:\s[^>]*)?>(.*?)</t[dh]>", t, re.S)
        filled = [c.strip() for c in cells if c.strip()]
        if filled and all(re.fullmatch(r"(<a [^>]*>)?<img [^>]*>(</a>)?", c) for c in filled):
            n = max(len(re.findall(r"<td", r)) for r in re.findall(r"<tr>.*?</tr>", t, re.S))
            return f'<div class="gallery" style="--n:{n}">' + "".join(f"<figure>{c}</figure>" for c in filled) + "</div>"
        return f'<div class="tbl">{t}</div>'
    return re.sub(r"<table>.*?</table>", fix, s, flags=re.S)


def touch_code(s: str) -> str:
    def fix(m):
        lang, code = m.group(1) or "", m.group(2)
        if lang in ("sh", "bash", "shell", "console", ""):
            code = re.sub(r"(?m)^(\s*)(#[^\n]*)$", r'\1<span class="c">\2</span>', code)
            code = re.sub(r"(?m)^(\S[^\n]*?)(\s{2,}#[^\n]*)$", r'\1<span class="c">\2</span>', code)
        label = f'<span class="lang">{lang}</span>' if lang else ""
        return f'<div class="pre">{label}<pre><code>{code}</code></pre></div>'
    return re.sub(r'<pre><code(?: class="language-([\w+-]+)")?>(.*?)</code></pre>', fix, s, flags=re.S)


def toc_of(s: str) -> list[tuple[str, str]]:
    out = []
    for m in re.finditer(r'<h2 id="([^"]+)">(.*?)</h2>', s, re.S):
        label = re.sub(r'<a class="header-anchor".*?</a>', "", m.group(2))
        out.append((m.group(1), re.sub(r"<[^>]+>", "", label).strip()))
    return out


def slugs_of(s: str) -> set[str]:
    return set(re.findall(r'\bid="([^"]+)"', s)) | set(re.findall(r'\bname="([^"]+)"', s))


def prep(page: Page):
    body = render(page.md)
    body = body.replace('class="header-anchor" href=', 'class="header-anchor" aria-hidden="true" tabindex="-1" href=')
    page.body = body
    page.slugs = slugs_of(body)
    page.toc = toc_of(body)
    if page.kind == "case":
        page.toc.append(("downloads", "Downloads"))
        page.slugs |= {"downloads", "downloads-24", "downloads-28"}


def finish(page: Page):
    s = rewrite_links(page, page.body)
    s = touch_images(page, touch_code(touch_tables(touch_pictures(s))))
    page.body = s
    if page.lead:
        page.lead = touch_images(page, rewrite_links(page, inline(page.lead)))


# ---------------------------------------------------------------------------------------------
# The case pages' downloads

def downloads(page: Page) -> str:
    c = page.key
    return "".join(download_list(page, folder, sid, name) for folder, sid, name in (
        (f"hardware/cases/{c}/print", "downloads-24", '2.4" ESP32-2432S024'),
        (f"hardware/cases/{c}/print/2.8in", "downloads-28", '2.8" ESP32-2432S028'),
    ) if any(f.startswith(folder + "/") for f in TRACKED))


def download_list(page: Page, folder: str, sid: str, board: str) -> str:
    c = page.key
    files = sorted(f for f in TRACKED if re.fullmatch(rf"{re.escape(folder)}/[^/]+", f))
    # part names from the README's parts table
    names: list[tuple[str, str]] = []
    src = committed(page.src).decode()
    for row in re.finditer(r"^\| ([^|]+) \| (`[^|]+) \|", src, re.M):
        for pat in re.findall(r"`([^`]+)`", row.group(2)):
            stem = pat.split(".", 1)[0]
            names.append((stem, row.group(1).strip()))

    def label(stem: str) -> str:
        for pat, name in names:
            if re.fullmatch(re.escape(pat).replace(r"\*", ".*"), stem):
                if pat.endswith("*") or "*" in pat:
                    return f"{name}: {stem.split('-', 1)[-1].replace('-', ' ')}"
                return name
        return stem.replace("-", " ").capitalize()

    parts: dict[str, dict] = {}
    for f in files:
        base = posixpath.basename(f)
        stem, _, rest = base.partition(".")
        d = parts.setdefault(stem, {"stl": [], "step": None, "3mf": None})
        if rest.endswith(".stl"):
            d["stl"].append((rest[:-4], f))
        elif rest == "step":
            d["step"] = f
        elif rest == "3mf":
            d["3mf"] = f
    order = {pat.split("*")[0]: i for i, (pat, _) in enumerate(names)}

    def rank(stem):
        for pat, i in sorted(order.items(), key=lambda x: -len(x[0])):
            if stem.startswith(pat):
                return (i, stem)
        return (999, stem)

    def size(f):
        b = HEAD_SIZE[f]
        return f"{b / 1e6:.1f} MB" if b >= 1e6 else f"{max(1, round(b / 1e3))} kB"

    def a(f, text, cls=""):
        return f'<a class="dl{cls}" href="{GH}/raw/main/{f}" title="{posixpath.basename(f)}, {size(f)}">{text}</a>'

    rows = []
    for stem in sorted(parts, key=rank):
        d = parts[stem]
        stl = "".join(a(f, f'<i class="sw" data-c="{col}"></i>{col}') for col, f in sorted(d["stl"]))
        other = (a(d["3mf"], "3MF", " fmt") if d["3mf"] else "") + (a(d["step"], "STEP", " fmt") if d["step"] else "")
        rows.append(f'<li><div class="nm"><b>{html.escape(label(stem))}</b><span class="mono dim">{stem}</span></div>'
                    f'<div class="fl"><span class="k">STL</span>{stl}</div><div class="fl">{other}</div></li>')
    return f'''
  <h3 id="{sid}">For the {board}</h3>
  <ul class="parts">{"".join(rows)}</ul>
  <p class="more-dl"><a class="btn sm" href="{GH}/tree/main/{folder}"><i class="ic s16 i-git"></i>These files on GitHub</a></p>'''


def downloads_section(page: Page) -> str:
    c = page.key
    script = f"hardware/cases/{c}/{c}.py"
    return f'''
<section class="downloads" aria-labelledby="downloads">
  <h2 id="downloads">Downloads</h2>
  <p>Every part, already turned the way it prints: one STL per colour, the part as a plain 3MF (one object per colour), and as STEP (every colour its own solid) to remix from. The files come straight from the repository.</p>
  {downloads(page)}
  <p class="more-dl"><a class="btn sm" href="{GH}/blob/main/{script}"><i class="ic s16 i-code"></i>The case's script</a>
  <span class="dim">CC BY-NC 4.0: share and remix with credit, do not sell the files or prints.</span></p>
</section>'''


# ---------------------------------------------------------------------------------------------
# Templates

def head(page: Page, root: str, desc: str) -> str:
    t = html.escape(page.title)
    return f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{t} · Glance</title>
<meta name="description" content="{html.escape(desc, quote=True)}">
<meta name="theme-color" content="#060a12">
<link rel="icon" href="{root}site/img/favicon.png">
<link rel="apple-touch-icon" href="{root}site/img/touch-icon.png">
<link rel="preload" href="{root}site/fonts/space-grotesk.woff2" as="font" type="font/woff2" crossorigin>
<link rel="preload" href="{root}site/fonts/inter.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="{root}site/css/site.css">
<script defer src="{root}site/js/navigation.js"></script>
<link rel="stylesheet" href="{root}site/css/docs.css">
</head>
<body>
<a class="skip" href="#main">Skip to the content</a>
<div class="bg quiet" aria-hidden="true"></div>
'''


def topbar(root: str, current: str) -> str:
    cases_current = ' aria-current="true"' if current == "cases" else ""
    docs_current = ' aria-current="true"' if current == "docs" else ""
    return f'''
<header class="top">
  <div class="wrap">
    <a class="brand" href="{root}" aria-label="Glance, home"><img src="{root}site/img/mark.webp" width="37" height="37" alt=""><b>GLANCE</b></a>
    <nav aria-label="Site">
      <a href="{root}#does">Overview</a>
      <a href="{root}#app">Desktop app</a>
      <a href="{root}cases/"{cases_current}>Cases</a>
      <a href="{root}#start">Setup</a>
      <a href="{root}guide/"{docs_current}>Docs</a>
    </nav>
    <div class="tools">
      <a class="gh" href="{GH}"><img src="{root}site/img/icons/github.svg" width="19" height="19" alt="">GitHub</a>
      <a class="btn sm flash" href="{root}flash/"><i class="ic s16 i-bolt"></i>Flash a board</a>
    </div>
  </div>
</header>
'''


def footer(root: str) -> str:
    return f'''
<footer>
  <div class="wrap">
    <div>
      <a class="brand" href="{root}" style="margin-bottom:16px"><img src="{root}site/img/mark.webp" width="37" height="37" alt=""><b>GLANCE</b></a>
      <p>A tiny touchscreen for your coding agents. Follow sessions, answer questions and approve requests from your desk.</p>
      <p>This page sets no cookies. Its fonts, scripts and 3D library are hosted here.</p>
    </div>
    <div>
      <span class="lbl">Project</span>
      <ul>
        <li><a href="{GH}">Source on GitHub</a></li>
        <li><a href="{root}guide/">Documentation</a></li>
        <li><a href="{RELEASES}">Changelog</a></li>
        <li><a href="{GH}/issues">Issues</a></li>
      </ul>
    </div>
    <div>
      <span class="lbl">Get going</span>
      <ul>
        <li><a href="{root}flash/">Flash a board</a></li>
        <li><a href="{root}#cases">Case showroom</a></li>
        <li><a href="{root}#try">Try it without a board</a></li>
        <li><a href="{root}guide/desktop-app/">Desktop app</a></li>
        <li><a href="{root}guide/mac-app/#install">Menu bar app (Mac)</a></li>
        <li><a href="{root}cases/">Printable cases</a></li>
      </ul>
    </div>
    <div>
      <span class="lbl">Licences</span>
      <ul>
        <li><a href="{GH}/blob/main/LICENSE">Code: MIT</a></li>
        <li><a href="{GH}/blob/main/hardware/LICENSE">Cases: CC BY-NC 4.0</a></li>
        <li><a href="{root}credits/">Fonts and libraries</a></li>
      </ul>
    </div>
    <div class="fine">
      <span>Glance is open source. The printable cases are free for non-commercial use.</span>
    </div>
  </div>
</footer>
<script src="{root}site/js/docs.js" defer></script>
</body>
</html>
'''


def sidebar(page: Page, pages: list[Page], groups) -> str:
    def entry(t: Page, label: str) -> str:
        cur = t is page
        ac = ' aria-current="page"' if cur else ""
        a = f'<a href="{page_url(page, t)}"{ac}>{html.escape(label)}</a>'
        sub = ""
        if cur and t.toc and len(t.toc) > 1:
            sub = "<ol>" + "".join(f'<li><a href="#{i}">{html.escape(l)}</a></li>' for i, l in t.toc) + "</ol>"
        return f"<li>{a}{sub}</li>"
    ac = ' aria-current="page"' if page.kind == "guide-index" else ""
    out = [f'<li class="top-link"><a href="{page_url(page, PAGE_OF["docs/README.md"])}"{ac}>All documents</a></li>']
    for g, rows in groups.items():
        out.append(f'<li class="grp"><span class="lbl">{html.escape(g)}</span><ul>' +
                   "".join(entry(PAGE_OF[f"docs/{k}.md"], SHORT.get(k, k)) for k, _ in rows) + "</ul></li>")
    cases = [PAGE_OF["hardware/README.md"]] + [PAGE_OF[f"hardware/cases/{c}/README.md"] for c in CASES]
    at = 1 if page.kind in ("case", "cases-index") else len(out)
    out.insert(at, '<li class="grp"><span class="lbl">Printable cases</span><ul>' +
               "".join(entry(t, "All cases" if t.kind == "cases-index" else t.title.replace("Glance ", "")) for t in cases) + "</ul></li>")
    label = page.title.replace("Glance ", "") if page.kind != "guide-index" else "All guides"
    return f'''<details class="side" open>
      <summary><span class="lbl">Documents</span><span class="here">{html.escape(SHORT.get(page.key, label))}</span></summary>
      <nav aria-label="Documents"><ul>{"".join(out)}</ul></nav>
    </details>'''


def prevnext(page: Page, seq: list[Page]) -> str:
    if page not in seq:
        return ""
    i = seq.index(page)
    a = seq[i - 1] if i > 0 else None
    b = seq[i + 1] if i + 1 < len(seq) else None
    def card(t, cls, lbl):
        if not t:
            return "<span></span>"
        name = SHORT.get(t.key, t.title.replace("Glance ", ""))
        return f'<a class="card pn {cls}" href="{page_url(page, t)}"><span class="lbl">{lbl}</span><b>{html.escape(name)}</b></a>'
    return f'<nav class="prevnext" aria-label="Next and previous">{card(a, "prev", "Previous")}{card(b, "next", "Next")}</nav>'


def write_page(page: Page, pages, groups, seq):
    root = rel_from(page, "") or "./"
    if not root.endswith("/"):
        root += "/"
    if page.kind in ("guide", "guide-index", "credits"):
        current = "docs"
    else:
        current = "cases"
    plain_lead = re.sub(r"<[^>]+>", "", page.lead) if page.lead else ""
    desc = plain_lead or f"{page.title}: Glance documentation."
    desc = html.unescape(re.sub(r"\s+", " ", desc))[:200]

    if page.kind == "case":
        hero_img = f"{root}site/img/cases/{page.key}.webp"
        role = CASE_ROLES.get(page.key, "")
        live = (f'<a class="btn" href="{root}#live-{page.key}"><i class="ic s16 i-play"></i>View in 3D</a>' if page.key in LIVE else "")
        n = CASES.index(page.key) + 1
        top = f'''
  <section class="case-hero">
    <div class="wrap">
      <div class="copy">
        <p class="eyebrow"><span class="mono">0{n}</span> Printable case · CC BY-NC 4.0</p>
        <h1>{html.escape(page.title.replace("Glance ", ""))}</h1>
        <p class="role">{role}</p>
        <div class="lead">{page.lead}</div>
        <div class="ctas"><a class="btn pri" href="#downloads"><i class="ic s16 i-deploy"></i>Downloads</a>{live}<a class="lnk" href="{root}cases/">All five cases</a></div>
      </div>
      <figure class="shot"><div class="frame"><img src="{hero_img}" width="960" height="720" alt="{html.escape(CASE_ALT.get(page.key, page.title), quote=True)}"><i class="sweep"></i></div></figure>
    </div>
  </section>'''
        article = page.body + downloads_section(page)
    elif page.kind == "guide-index":
        top = ""
        article = index_body(page, groups)
    elif page.kind == "cases-index":
        top = ""
        article = cases_body(page)
    else:
        top = ""
        group = page.group or ("Printable cases" if page.kind != "credits" else "Site")
        icon = GROUP_ICON.get(group, "i-code")
        lead = f'<div class="lead">{page.lead}</div>' if page.lead else ""
        article = (f'<header class="doc-head"><p class="eyebrow"><i class="ic s16 {icon}"></i>{html.escape(group)}</p>'
                   f'<h1>{html.escape(page.title)}</h1>{lead}</header>' + page.body)

    body = f'''{head(page, root, desc)}{topbar(root, current)}
<main id="main" class="docs-main is-{page.kind}">{top}
  <div class="wrap doc-grid">
    <aside class="doc-side">
    {sidebar(page, pages, groups)}
    </aside>
    <article class="prose">
{article}
{prevnext(page, seq)}
    </article>
  </div>
</main>
{footer(root)}'''
    out = DOCS / page.out
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(body)


CASE_ROLES = {
    "pod": "The plain one, with a dock for one or two",
    "link": "Frames that key into a row or a wall",
    "terminal": "A small video terminal for the agent cockpit",
    "console": "A control-desk wedge for the key deck",
    "radio": "A portable radio for now playing",
}
CASE_ALT = {
    "pod": "The Pod: a slim black shell with cyan and white markings, leaning back in its dock.",
    "link": "Link: three black frames keyed into a row, standing on their feet.",
    "terminal": "Terminal: an ivory head like a small video terminal, on a foot.",
    "console": "Console: a low black wedge between two wooden cheeks, with write-on fields under the keys.",
    "radio": "Radio: a teal block like a portable radio with a carrying bar and a grille.",
}


def index_body(page: Page, groups) -> str:
    cards = []
    for g, rows in groups.items():
        items = "".join(
            f'<a class="card doc-card" href="{page_url(page, PAGE_OF[f"docs/{k}.md"])}"><b>{html.escape(SHORT.get(k, k))}</b>'
            f'<span>{inline(desc)}</span></a>' for k, desc in rows)
        icon = GROUP_ICON.get(g, "i-code")
        cards.append(f'<section class="doc-group" aria-label="{html.escape(g)}"><h2 class="gh2"><i class="ic s22 {icon}"></i>{html.escape(g)}</h2><div class="doc-cards">{items}</div></section>')
    case_cards = "".join(
        f'<a class="card doc-card case-mini" href="{page_url(page, PAGE_OF[f"hardware/cases/{c}/README.md"])}"><img src="../site/img/cases/{c}.webp" width="960" height="720" alt="" loading="lazy">'
        f'<b>{html.escape(PAGE_OF[f"hardware/cases/{c}/README.md"].title.replace("Glance ", ""))}</b><span>{CASE_ROLES.get(c, "")}</span></a>' for c in CASES)
    cards.append(f'<section class="doc-group" aria-label="Printable cases"><h2 class="gh2"><i class="ic s22 i-lamp"></i>Printable cases</h2><div class="doc-cards cases5">{case_cards}</div></section>')
    # what is left of the README after its tables: the remaining sections
    rest = re.sub(r'<h2 id="(running-glance|agents|pages|the-link)">.*?</h2>\s*<div class="tbl">.*?</div>', "", page.body, flags=re.S)
    # "Pictures" is about the repository's folders, for contributors; the site leaves it out
    rest = re.sub(r'<h2 id="pictures">.*?(?=<h2 |$)', "", rest, flags=re.S)
    lead = f'<div class="lead">{page.lead}</div>'
    return (f'<header class="doc-head"><p class="eyebrow"><i class="dot"></i>Glance &nbsp;/&nbsp; Guides</p><h1>Documentation</h1>{lead}</header>'
            + "".join(cards) + rest)


def cases_body(page: Page) -> str:
    cards = "".join(
        f'<a class="card doc-card case-mini" href="{page_url(page, PAGE_OF[f"hardware/cases/{c}/README.md"])}"><img src="../site/img/cases/{c}.webp" width="960" height="720" alt="" loading="lazy">'
        f'<b>{html.escape(PAGE_OF[f"hardware/cases/{c}/README.md"].title.replace("Glance ", ""))}</b><span>{CASE_ROLES.get(c, "")}</span></a>' for c in CASES)
    # the README's own table of cases is replaced by the cards
    body = re.sub(r'<div class="tbl"><table>(?:(?!</table>).)*?/hero\.webp.*?</table></div>', "", page.body, count=1, flags=re.S)
    return (f'<header class="doc-head"><p class="eyebrow"><i class="ic s16 i-lamp"></i>Printable cases</p><h1>{html.escape(page.title)}</h1>'
            f'<div class="lead">{page.lead}</div></header><div class="doc-cards cases5 case-overview">{cards}</div>'
            '<p><a href="../printlet/">Printlet</a> turns the Pod into a tiny 3D printer. Try the touchscreen or print the one-spool version without a board.</p>' + body)


# ---------------------------------------------------------------------------------------------
# Pictures from outside docs/

COPIED: list[str] = []


def copy_asset(src: str, dst: str):
    """Pictures outside docs/ are served as WebP copies; PIL writes no metadata unless asked."""
    d = DOCS / dst
    data = committed(src)
    d.parent.mkdir(parents=True, exist_ok=True)
    if dst.endswith(".gif"):
        d.write_bytes(data)
    else:
        with Image.open(io.BytesIO(data)) as im:
            im = im.convert("RGBA" if im.mode in ("RGBA", "LA", "P") else "RGB")
            if im.width > 1400:
                im = im.resize((1400, round(im.height * 1400 / im.width)), Image.LANCZOS)
            lossless = src.endswith(".png") and im.width <= 640
            im.save(d, "WEBP", quality=82, method=6, lossless=lossless)
    COPIED.append(f"  picture {src} -> docs/{dst}")


# ---------------------------------------------------------------------------------------------

def main():
    check = "--check" in sys.argv
    log: list[str] = []
    pages, groups = build_pages(log)
    PAGE_OF["@home"] = Page("", "index.html", "home")
    for p in pages:
        PAGE_OF[p.src] = p
    for p in pages:
        prep(p)
    for p in pages:
        finish(p)
    seq = [PAGE_OF[f"docs/{k}.md"] for rows in groups.values() for k, _ in rows]
    cseq = [PAGE_OF[f"hardware/cases/{c}/README.md"] for c in CASES]
    for p in pages:
        write_page(p, pages, groups, cseq if p.kind == "case" else seq)
    log += COPIED
    print("Hardware README notes left out:")
    print("\n".join(l for l in log if l.startswith("  - ")))
    other = [l for l in log if not l.startswith("  - ")]
    if other:
        print("\n".join(other))
    print(f"{len(pages)} pages written.")
    if ERRORS:
        print("\nLINK ERRORS:\n  " + "\n  ".join(ERRORS))
    bad = ERRORS or any("NOT USED" in l or "LEFT" in l for l in log)
    if bad and (check or ERRORS):
        sys.exit(1)


if __name__ == "__main__":
    main()
