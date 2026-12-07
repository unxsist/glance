// glance: title="Radar"
//
// An animated radar sweep over this machine's CPU cores: each blip is a core,
// further out the busier it is. Below, the CPU history and memory. Runs
// continuously at 8 frames a second (small moving parts keep the serial
// link cheap). Tap to switch between cores and load average.

import os from "node:os";
import { animate, draw, onTouch, type Command, type Point } from "../glance.ts";

const cx = 84, cy = 128, R = 76;
let lastTimes = os.cpus().map((c) => c.times);
let usage: number[] = lastTimes.map(() => 0);
const history: number[] = [];
let showLoad = false;

function sampleCPU() {
  const now = os.cpus().map((c) => c.times);
  usage = now.map((t, i) => {
    const p = lastTimes[i] ?? t;
    const busy = t.user + t.nice + t.sys + t.irq - (p.user + p.nice + p.sys + p.irq);
    const total = busy + t.idle - p.idle;
    return total > 0 ? Math.max(0, Math.min(1, busy / total)) : 0;
  });
  lastTimes = now;
  const avg = usage.reduce((a, b) => a + b, 0) / Math.max(1, usage.length);
  history.push(avg);
  if (history.length > 40) history.shift();
}
sampleCPU();
setInterval(sampleCPU, 1000);

onTouch((t) => {
  if (t.type === "tap") showLoad = !showLoad;
});

const polar = (angle: number, r: number): Point => [
  Math.round(cx + Math.sin(angle) * r),
  Math.round(cy - Math.cos(angle) * r),
];

animate(125, (t) => {
  const sweep = (t * 1.6) % (Math.PI * 2);
  const page: Command[] = [draw.background(), draw.header("RADAR", os.hostname().toUpperCase().slice(0, 16))];

  // Scope: rings, cross hairs, the sweep with a fading trail.
  for (const r of [R, R * 0.66, R * 0.33]) page.push(draw.circle(cx, cy, Math.round(r), { fill: false, color: "edge", width: 1 }));
  page.push(draw.line([cx - R, cy], [cx + R, cy], { color: "edge@0.5" }), draw.line([cx, cy - R], [cx, cy + R], { color: "edge@0.5" }));
  for (let k = 5; k >= 1; k--) {
    page.push(draw.line([cx, cy], polar(sweep - k * 0.07, R), { color: `accent@${(0.5 - k * 0.08).toFixed(2)}` as const, width: 2 }));
  }
  page.push(draw.line([cx, cy], polar(sweep, R), { color: "accent", width: 2 }));

  // Blips: one per core (or the three load averages), brighter just after the sweep passed.
  const values = showLoad ? os.loadavg().map((l) => Math.min(1, l / os.cpus().length)) : usage;
  values.forEach((v, i) => {
    const angle = (i / values.length) * Math.PI * 2 + 0.2;
    const since = (((sweep - angle) % (Math.PI * 2)) + Math.PI * 2) % (Math.PI * 2);
    const glow = Math.max(0.25, 1 - since / 3);
    const [x, y] = polar(angle, 12 + v * (R - 18));
    const tone = v > 0.85 ? "danger" : v > 0.6 ? "warn" : "ok";
    page.push(draw.circle(x, y, 4, { color: `${tone}@${glow.toFixed(2)}` as const }));
  });
  page.push(draw.circle(cx, cy, 3, { color: "accent" }));

  // Readouts on the right.
  const avg = history[history.length - 1] ?? 0;
  const mem = 1 - os.freemem() / os.totalmem();
  const load = os.loadavg()[0];
  page.push(
    draw.stat(176, 30, showLoad ? "LOAD 1M" : "CPU", showLoad ? load.toFixed(2) : `${Math.round(avg * 100)}%`, avg > 0.85 ? "danger" : avg > 0.6 ? "warn" : "accent"),
    draw.stat(252, 30, "CORES", String(os.cpus().length), "dim"),
    draw.sparkline(176, 78, 136, 52, history, { tone: "accent", max: 1 }),
    draw.text("MEMORY", 176, 142, { font: "tiny", color: "dim" }),
    draw.text(`${(os.totalmem() / 2 ** 30 * mem).toFixed(1)} / ${(os.totalmem() / 2 ** 30).toFixed(0)} GB`, 312, 140, { font: "small", color: "text", align: "right" }),
    draw.bar(176, 156, 136, 10, mem, { tone: mem > 0.85 ? "danger" : mem > 0.7 ? "warn" : "ok" }),
    draw.text(showLoad ? "BLIPS: LOAD 1/5/15M" : "BLIPS: CORES", 176, 182, { font: "tiny", color: "dim" }),
    draw.text("TAP TO SWITCH", 176, 194, { font: "tiny", color: "dim" }),
  );
  return page;
});
