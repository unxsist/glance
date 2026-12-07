// glance: title="World"
//
// Local time large, plus three other cities with a 24-hour daylight strip.
// Runs continuously and redraws once a second. Tap a city to make it the
// big one. Cities: $GLANCE_CLOCK_ZONES, e.g.
//   "Amsterdam=Europe/Amsterdam,New York=America/New_York,Tokyo=Asia/Tokyo"

import process from "node:process";
import { draw, hit, onTouch, show, state, type Command } from "../glance.ts";

type Zone = { name: string; tz: string };

const local = Intl.DateTimeFormat().resolvedOptions().timeZone;
const zones: Zone[] = (process.env.GLANCE_CLOCK_ZONES ??
  `Here=${local},San Francisco=America/Los_Angeles,New York=America/New_York,Tokyo=Asia/Tokyo`)
  .split(",")
  .map((pair) => {
    const [name, tz] = pair.split("=");
    return { name: name.trim(), tz: (tz ?? name).trim() };
  })
  .filter((z) => {
    try { new Intl.DateTimeFormat("en", { timeZone: z.tz }); return true; } catch { return false; }
  })
  .slice(0, 4);

let focus = Math.min(state.load(0), zones.length - 1);

function parts(date: Date, tz: string) {
  const f = new Intl.DateTimeFormat("en-GB", {
    timeZone: tz, hour: "2-digit", minute: "2-digit", second: "2-digit", weekday: "short", day: "numeric", month: "short", hourCycle: "h23",
  });
  const p = Object.fromEntries(f.formatToParts(date).map((x) => [x.type, x.value]));
  return { h: Number(p.hour), m: Number(p.minute), s: Number(p.second), weekday: p.weekday, day: p.day, month: p.month };
}

/** Minutes east of UTC for a zone at a date. */
function offset(date: Date, tz: string): number {
  const p = parts(date, tz);
  const utc = date.getUTCHours() * 60 + date.getUTCMinutes();
  let d = p.h * 60 + p.m - utc;
  if (d > 720) d -= 1440;
  if (d < -720) d += 1440;
  return d;
}

const pad = (n: number) => String(n).padStart(2, "0");
const rowTop = (i: number) => 120 + i * 38;

function frame(): Command[] {
  const now = new Date();
  const main = zones[focus];
  const p = parts(now, main.tz);
  const page: Command[] = [draw.background(), draw.header("WORLD CLOCK", main.name.toUpperCase())];

  // The big clock.
  page.push(
    draw.text(`${pad(p.h)}:${pad(p.m)}`, 16, 22, { font: "numeral", color: "accent" }),
    draw.text(pad(p.s), 214, 60, { font: "display", color: "accent2" }),
    draw.text(`${p.weekday} ${p.day} ${p.month}`.toUpperCase(), 216, 32, { font: "labelSmall", color: "dim" }),
    draw.bar(16, 96, 288, 6, (p.h * 3600 + p.m * 60 + p.s) / 86400, { tone: "accent", segments: 48 }),
  );

  // The other cities.
  const others = zones.map((z, i) => ({ z, i })).filter(({ i }) => i !== focus);
  others.forEach(({ z }, row) => {
    const q = parts(now, z.tz);
    const y = rowTop(row);
    const diff = (offset(now, z.tz) - offset(now, main.tz)) / 60;
    const day = q.h >= 7 && q.h < 19;
    page.push(
      draw.rect(8, y, 304, 34, { color: day ? "panel" : "panel@0.5", chamfer: 4 }),
      draw.text(z.name.toUpperCase(), 18, y + 4, { font: "labelBold", color: day ? "text" : "dim", maxWidth: 140 }),
      draw.text(`${diff >= 0 ? "+" : ""}${Number.isInteger(diff) ? diff : diff.toFixed(1)}H`, 18, y + 21, { font: "tiny", color: "dim" }),
      draw.text(`${pad(q.h)}:${pad(q.m)}`, 230, y + 6, { font: "titleLarge", color: day ? "accent" : "dim", align: "right" }),
    );
    // 24-hour strip: night dim, day lit, a marker at the current hour.
    const x0 = 240, w = 64;
    page.push(draw.rect(x0, y + 14, w, 6, { color: "edge@0.6" }));
    page.push(draw.rect(x0 + Math.round((7 / 24) * w), y + 14, Math.round((12 / 24) * w), 6, { color: "warn@0.55" }));
    const mx = x0 + Math.round(((q.h * 60 + q.m) / 1440) * w);
    page.push(draw.rect(mx - 1, y + 10, 3, 14, { color: day ? "warn" : "accent" }));
  });
  return page;
}

onTouch((t) => {
  if (t.type !== "tap") return;
  const others = zones.map((_, i) => i).filter((i) => i !== focus);
  others.forEach((zoneIndex, row) => {
    if (hit(t, 8, rowTop(row), 304, 34)) {
      focus = zoneIndex;
      state.save(focus);
    }
  });
  show(frame());
});

// Once a second, on the second.
show(frame());
setTimeout(() => {
  show(frame());
  setInterval(() => show(frame()), 1000);
}, 1000 - (Date.now() % 1000));
