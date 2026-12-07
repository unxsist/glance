// glance: interval=60 title="CI" timeout=40
//
// The latest GitHub Actions runs of a repository, via the `gh` CLI.
// Repository: $GLANCE_GH_REPO (owner/name), else the repository this folder
// is in. Tap the page to refresh now.

import process from "node:process";
import { ago, draw, duration, run, short, show, showError, type Command, type Tone } from "../glance.ts";

type Run = {
  displayTitle: string;
  workflowName: string;
  headBranch: string;
  status: string;
  conclusion: string;
  createdAt: string;
  updatedAt: string;
  event: string;
};

const repo = process.env.GLANCE_GH_REPO ?? "";
const fields = "displayTitle,workflowName,headBranch,status,conclusion,createdAt,updatedAt,event";

let runs: Run[];
try {
  const args = ["run", "list", "--limit", "5", "--json", fields, ...(repo ? ["--repo", repo] : [])];
  runs = JSON.parse(run("gh", args, { timeout: 30000 }));
} catch (e: any) {
  if (e?.code === "ENOENT") showError("The gh CLI is not installed. Get it from cli.github.com, then run gh auth login.");
  else if (/auth login|not logged/i.test(String(e?.stderr))) showError("gh is not signed in. Run gh auth login.");
  else showError(`gh run list failed: ${String(e?.stderr || e?.message || e).trim().split("\n")[0]}`);
  process.exit(0);
}

function label(r: Run): { text: string; tone: Tone } {
  if (r.status !== "completed") return { text: r.status === "in_progress" ? "RUNNING" : "QUEUED", tone: "warn" };
  switch (r.conclusion) {
    case "success": return { text: "PASS", tone: "ok" };
    case "failure": case "timed_out": case "startup_failure": return { text: "FAIL", tone: "danger" };
    case "cancelled": return { text: "CANCEL", tone: "dim" };
    default: return { text: (r.conclusion || "DONE").toUpperCase().slice(0, 7), tone: "dim" };
  }
}

const name = repo ? repo.split("/").pop()! : (() => {
  try { return run("gh", ["repo", "view", "--json", "name", "-q", ".name"]).trim(); } catch { return ""; }
})();

const page: Command[] = [draw.background(), draw.header("CI", short(name.toUpperCase(), 18))];

if (runs.length === 0) {
  page.push(
    draw.text("NO RUNS YET", 160, 96, { font: "titleLarge", color: "dim", align: "center" }),
    draw.text(name ? `${name} has no workflow runs.` : "No repository found.", 160, 128, { font: "labelSmall", color: "dim", align: "center" }),
  );
} else {
  const rowH = 41;
  runs.slice(0, 5).forEach((r, i) => {
    const y = 26 + i * rowH;
    const { text, tone } = label(r);
    const live = r.status !== "completed";
    const secs = (new Date(live ? Date.now() : r.updatedAt).getTime() - new Date(r.createdAt).getTime()) / 1000;
    if (i % 2 === 0) page.push(draw.rect(4, y, 312, rowH - 2, { color: "panel@0.6", radius: 3 }));
    page.push(
      draw.rect(4, y, 3, rowH - 2, { color: tone === "dim" ? "edge" : tone }),
      draw.text(short(r.workflowName, 22), 14, y + 4, { font: "labelBold", color: "text", maxWidth: 200 }),
      draw.text(`${short(r.headBranch, 16)} · ${short(r.displayTitle, 30)}`, 14, y + 24, { font: "small", color: "dim", maxWidth: 220 }),
      draw.badge(306 - text.length * 7 - 8, y + 5, text, tone),
      draw.text(`${duration(secs)} · ${ago(r.createdAt)}`, 306, y + 24, { font: "small", color: live ? "warn" : "dim", align: "right" }),
    );
  });
}
show(page);
