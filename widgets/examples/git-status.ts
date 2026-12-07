// glance: interval=10 title="Git"
//
// Branch, changes and recent commits of a git repository.
// Repository: $GLANCE_GIT_REPO, else the repository this folder is in.

import process from "node:process";
import { basename } from "node:path";
import { ago, draw, run, short, show, showError, type Command } from "../glance.ts";

const git = (...args: string[]) => run("git", args, { cwd: repoDir }).trimEnd();

let repoDir = process.env.GLANCE_GIT_REPO ?? process.cwd();
try {
  repoDir = run("git", ["rev-parse", "--show-toplevel"], { cwd: repoDir }).trim();
} catch (e: any) {
  showError(e?.code === "ENOENT" ? "git is not installed." : `${repoDir} is not a git repository. Set GLANCE_GIT_REPO.`);
  process.exit(0);
}

// `git status --porcelain=v2 --branch` has everything in one call.
const status = git("status", "--porcelain=v2", "--branch");
let branch = "?", upstream = "", ahead = 0, behind = 0;
let staged = 0, modified = 0, untracked = 0, conflicts = 0;
for (const line of status.split("\n")) {
  if (line.startsWith("# branch.head ")) branch = line.slice(14);
  else if (line.startsWith("# branch.upstream ")) upstream = line.slice(18);
  else if (line.startsWith("# branch.ab ")) {
    const m = line.match(/\+(\d+) -(\d+)/);
    if (m) { ahead = Number(m[1]); behind = Number(m[2]); }
  } else if (line.startsWith("1 ") || line.startsWith("2 ")) {
    const xy = line.slice(2, 4);
    if (xy[0] !== ".") staged++;
    if (xy[1] !== ".") modified++;
  } else if (line.startsWith("u ")) conflicts++;
  else if (line.startsWith("? ")) untracked++;
}
let stashes = 0;
try { stashes = git("stash", "list").split("\n").filter(Boolean).length; } catch {}
const commits = git("log", "-4", "--format=%h%x09%ct%x09%an%x09%s").split("\n").filter(Boolean).map((l) => {
  const [hash, time, author, subject] = l.split("\t");
  return { hash, time: Number(time) * 1000, author, subject };
});

const clean = staged + modified + untracked + conflicts === 0;
const page: Command[] = [draw.background(), draw.header("GIT", short(basename(repoDir).toUpperCase(), 18))];

// Branch line with sync state.
page.push(
  draw.rect(8, 28, 304, 42, { color: clean ? "ok@0.08" : "warn@0.08", chamfer: 6 }),
  draw.rect(8, 28, 3, 42, { color: clean ? "ok" : "warn" }),
  draw.text(short(branch, 22), 18, 32, { font: "titleLarge", color: "text", maxWidth: 200 }),
  draw.text(upstream ? `tracks ${short(upstream, 26)}` : "no upstream", 18, 56, { font: "small", color: "dim" }),
);
const sync = behind > 0 ? `+${ahead} -${behind}` : ahead > 0 ? `+${ahead} TO PUSH` : upstream ? "IN SYNC" : "LOCAL";
page.push(draw.badge(304 - sync.length * 7 - 8, 38, sync, behind > 0 ? "warn" : ahead > 0 ? "accent" : "ok"));

// Counters.
const stats: [string, number, "ok" | "warn" | "danger" | "accent" | "dim"][] = [
  ["STAGED", staged, staged ? "ok" : "dim"],
  ["CHANGED", modified, modified ? "warn" : "dim"],
  ["NEW", untracked, untracked ? "accent" : "dim"],
  [conflicts ? "CONFLICT" : "STASH", conflicts || stashes, conflicts ? "danger" : stashes ? "accent" : "dim"],
];
stats.forEach(([label, value, tone], i) => page.push(draw.stat(14 + i * 76, 78, label, String(value), tone)));

// Recent commits.
page.push(draw.rect(8, 124, 304, 1, { color: "edge" }));
commits.forEach((c, i) => {
  const y = 130 + i * 25;
  page.push(
    draw.text(c.hash, 12, y + 2, { font: "small", color: "accent" }),
    draw.text(short(c.subject, 40), 62, y, { font: "labelSmall", color: i === 0 ? "text" : "dim", maxWidth: 210 }),
    draw.text(ago(c.time), 308, y + 2, { font: "small", color: "dim", align: "right" }),
  );
});
show(page);
