// The scenes scripts/record.mjs films, one per kind of motion in MOTION.md,
// and a tour. Each starts from a sample address; the sample engine is told
// what boards and agents would say through `window.__glanceSample`.

const DESK = "240ac4d35e01";
const SHELF = "240ac4d35e02";

/** Tells the sample engine something: `say(s, "ask", "s-webhook", "cargo publish")`. */
const say = (s, what, ...args) => s.run((name, list) => window.__glanceSample[name](...list), what, args);

async function boardsPart(s) {
  // A page picked under the board: the large screen, the page's picture and the board's tile come up on it.
  await s.click(`.ptile[data-page="clock"] .pshow`, { after: 900 });
  // A page dragged to the front: the others make room, the order lands on the board.
  await s.move(`.ptile[data-page="pulse"] .pshot`, 420);
  await s.wait(150);
  await s.drag(`.ptile[data-page="cockpit"] .pshot`, 900);
  await s.wait(700);
  // The other board: the marker travels along the top, its studio comes up.
  await s.click(`.btile[data-board="${SHELF}"]`, { after: 900 });
  // It drops off the network and comes back.
  await s.move({ x: 1180, y: 700 }, 500);
  await say(s, "setStatus", SHELF, "unplugged");
  await s.wait(1300);
  await say(s, "setStatus", SHELF, "connecting");
  await s.wait(1200);
  await say(s, "setStatus", SHELF, "live");
  await s.wait(1080);
}

async function requestPart(s) {
  await s.move({ x: 1060, y: 640 }, 400);
  await say(s, "ask", "s-webhook", "cargo publish --dry-run", ["cargo publish"]);
  await s.wait(1600);
  await s.move('[data-answer="once"]', 600);
  await s.wait(500);
  await s.click('[data-answer="once"]', { rest: 120, after: 1700 });
}

async function sessionsPart(s) {
  await s.move({ x: 1060, y: 680 }, 400);
  await say(s, "begin", { id: "s-thumbs", title: "Cache the product thumbnails", kind: "codex", project: "storefront", machine: "buildbox", activity: "read: src/thumbs.ts", avatar: 3 });
  await s.wait(1400);
  await say(s, "tell", "s-thumbs", "edit: src/thumbs.ts");
  await s.wait(900);
  await say(s, "tell", "s-extract", null);
  await s.wait(1400);
  await say(s, "begin", { id: "s-docs", title: "Document the webhook retries", kind: "claude", project: "api-server", activity: "write: docs/webhooks.md", avatar: 5 });
  await s.wait(1600);
}

export const scenes = [
  {
    name: "rail",
    title: "Moving between places",
    page: "/?sample=boards#/boards",
    ready: ".bpic canvas",
    async play(s) {
      await s.wait(400);
      await s.click('[data-place="agents"]', { after: 1000 });
      await s.click('[data-place="deck"]', { after: 1000 });
      await s.click('[data-place="boards"]', { after: 1100 });
    },
  },
  {
    name: "sessions",
    title: "Sessions start, change and finish",
    page: "/?sample=quiet#/agents",
    ready: ".srow",
    async play(s) {
      await s.wait(400);
      await sessionsPart(s);
    },
  },
  {
    name: "request",
    title: "A request arrives; Allow; another; Deny",
    page: "/?sample=quiet#/agents",
    ready: ".srow",
    async play(s) {
      await s.wait(400);
      await requestPart(s);
      await say(s, "ask", "s-wishlist", "npm run e2e -- --update-snapshots", ["npm run e2e"]);
      await s.wait(1500);
      await s.click('[data-answer="reject"]', { after: 1800 });
    },
  },
  {
    name: "boards",
    title: "A page picked and one dragged to the front; another board; it drops and comes back",
    page: "/?sample=boards#/boards",
    ready: ".bpic canvas",
    async play(s) {
      await s.wait(400);
      await boardsPart(s);
    },
  },
  {
    name: "controls",
    title: "Hover, press and focus on the controls",
    page: "/?sample=boards#/boards",
    ready: ".bpic canvas",
    async play(s) {
      await s.wait(300);
      // The rail, a board along the top, a page: light under the pointer.
      await s.move('[data-place="deck"]', 500);
      await s.wait(400);
      await s.move(`.btile[data-board="${SHELF}"]`, 450);
      await s.wait(400);
      await s.move(`.ptile[data-page="pulse"] .pshot`, 450);
      await s.wait(400);
      // The switch, both ways; the slider, picked up and moved.
      await s.click('[data-action="flip"]', { after: 500 });
      await s.click('[data-action="flip"]', { after: 400 });
      await s.move(".binsp .sl .k", 500);
      await s.wait(300);
      const knob = await s.point(".binsp .sl .k");
      await s.drag({ x: knob.x - 70, y: knob.y }, 700);
      await s.wait(400);
      // A board's own colours; adding a board, and back.
      await s.click('.swatch[data-swatch="amber"]', { after: 700 });
      await s.click('.swatch[data-swatch=""]', { after: 500 });
      await s.click('[data-action="add"]', { after: 700 });
      await s.move('[data-action="add-virtual"]', 400);
      await s.wait(500);
      // The keyboard: focus is always drawn.
      await s.click(`.btile[data-board="${DESK}"]`, { after: 400 });
      s.hide();
      await s.key("Shift+Tab", 450);
      await s.key("Shift+Tab", 450);
      await s.key("Shift+Tab", 450);
      await s.key("Shift+Tab", 600);
      // The filled button: more light under the pointer, down a pixel under the finger.
      await s.click('[data-place="agents"]', { after: 800 });
      await s.move('[data-answer="once"]', 500);
      await s.wait(600);
      await s.down();
      await s.wait(220);
      await s.move('[data-answer="reject"]', 400);
      await s.up();
      await s.wait(500);
      await s.move(".lnk[data-answer=always]", 400);
      await s.wait(700);
    },
  },
  {
    name: "deck",
    title: "Deck keys picked, edited, a new one allowed",
    page: "/?sample=deck#/deck?page=2&key=3",
    ready: ".keys .key",
    async play(s) {
      await s.wait(400);
      await s.click('.key[data-slot="0"]', { after: 700 });
      await s.click('.key[data-slot="1"]', { after: 700 });
      // The label, typed: the key says it at once.
      await s.click('input[data-field="label"]', { after: 200 });
      await s.key("End", 120);
      await s.type(" all", 110);
      await s.wait(500);
      await s.click('.sw[data-tone="accent2"]', { after: 600 });
      // A new key that waits for one Allow.
      await s.click('[data-action="allow-key"]', { after: 1700 });
      // The other page of keys, and back.
      await s.click('[data-deck-page="0"]', { after: 1000 });
      await s.click('[data-deck-page="1"]', { after: 1000 });
    },
  },
  {
    name: "flash",
    title: "A board flashed: chosen, which board, asked, written, done",
    page: "/?sample=flash#/flash",
    ready: '[data-action="flash"]',
    async play(s) {
      await s.wait(400);
      await s.click('[data-port="/dev/ttyUSB1"]', { after: 900 });
      // It cannot say which board it is: the larger one.
      await s.click('[data-model="2432s028"]', { after: 1400 });
      await s.click('[data-action="flash"]', { after: 900 });
      await s.click('[data-action="flash-confirm"]', { after: 400 });
      await s.move({ x: 1080, y: 560 }, 500);
      await s.wait(13800);
    },
  },
  {
    name: "settings",
    title: "Settings: colours, the night's brightness, a switch",
    page: "/?sample=boards#/settings",
    ready: ".theme",
    async play(s) {
      await s.wait(400);
      await s.click('.theme[data-theme="amber"]', { after: 700 });
      await s.click('.theme[data-theme="matrix"]', { after: 700 });
      await s.click('.theme[data-theme="neon"]', { after: 700 });
      // The night's brightness, dragged down and up.
      await s.move({ x: 408, y: 381 }, 500);
      await s.drag({ x: 318, y: 381 }, 600);
      await s.wait(200);
      await s.drag({ x: 560, y: 381 }, 700);
      await s.wait(400);
      await s.click(`[data-board="${SHELF}"] .tg`, { after: 700 });
      await s.click(`[data-board="${SHELF}"] .tg`, { after: 600 });
      await s.click('[data-action="lan"]', { after: 900 });
      await s.click('[data-action="lan"]', { after: 700 });
    },
  },
  {
    name: "tray",
    title: "The tray popover opens; a request is answered there",
    page: "/tray.html?sample=boards",
    ready: ".trow canvas",
    width: 360,
    height: 480,
    async play(s) {
      await s.run(() => {
        document.body.style.visibility = "hidden";
        window.__glancePopover(false);
      });
      await s.wait(500);
      await s.run(() => {
        document.body.style.visibility = "visible";
        window.__glancePopover(true);
      });
      await s.wait(1300);
      await s.click('[data-answer="once"]', { after: 1800 });
      await s.click(`.trow[data-board="${DESK}"] .qp button:nth-child(4)`, { after: 900 });
      await s.click(`.trow[data-board="${DESK}"] .qp button:nth-child(1)`, { after: 900 });
    },
  },
  {
    name: "backdrop",
    title: "The backdrop and the lights at rest, sixteen times faster",
    page: "/?sample=empty#/boards",
    ready: ".pill",
    speed: 16,
    async play(s) {
      await s.wait(6000);
    },
  },
  {
    name: "tour",
    title: "A tour",
    // 752 tall: the Boards stage sizes itself by the window's height, and this
    // keeps the board's pages inside the site's cut (docs/site/tools/README.md).
    height: 752,
    page: "/?sample=quiet#/boards",
    ready: ".bpic canvas",
    async play(s) {
      await s.wait(600);
      await boardsPart(s);
      await s.click('[data-place="agents"]', { after: 900 });
      await requestPart(s);
      await sessionsPart(s);
      await s.click('[data-place="deck"]', { after: 900 });
      await s.click('[data-deck-page="1"]', { after: 800 });
      await s.click('.key[data-slot="9"]', { after: 600 });
      await s.click('input[data-field="label"]', { after: 200 });
      await s.key("End", 120);
      await s.type(" low", 110);
      await s.wait(400);
      await s.click('[data-action="allow-key"]', { after: 1600 });
      await s.click('[data-place="boards"]', { after: 1200 });
      s.hide();
      await s.wait(800);
    },
  },
];
