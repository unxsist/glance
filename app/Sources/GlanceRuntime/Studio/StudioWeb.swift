// The studio page, its script and its styles: plain files, no build step and
// nothing loaded from elsewhere (the page must work offline on a LAN). They are
// Swift strings only so the binary carries them; edit them here directly.
// Rules the page keeps: everything from the engine is shown with textContent,
// never as markup (agent text is untrusted); no inline script or style
// attributes (the Content-Security-Policy forbids them).

enum StudioWeb {
    static let html = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="color-scheme" content="dark">
<meta name="theme-color" content="#05070d">
<meta name="referrer" content="no-referrer">
<title>Glance Studio</title>
<link rel="icon" type="image/png" href="asset/emblem-48.png?tone=accent">
<link rel="stylesheet" href="app.css">
<script src="app.js" defer></script>
<link rel="stylesheet" href="extras.css">
<script src="extras.js" defer></script>
</head>
<body>
<div class="backdrop" aria-hidden="true"><div class="tint"></div><div class="grid"></div><div class="vignette"></div></div>

<div id="gate" class="gate" hidden>
  <form id="gate-form" class="sheet gate-sheet" autocomplete="off">
    <img class="gate-emblem" alt="" data-art="emblem">
    <img class="gate-wordmark" alt="GLANCE" data-art="wordmark">
    <div class="gate-title">STUDIO ACCESS</div>
    <p class="gate-text">This studio can drive your boards and answer your agents, so it needs the access token.
      The link <code>glanced</code> prints has it built in; open that, or paste the token here.</p>
    <label class="field-label" for="gate-token">ACCESS TOKEN</label>
    <input id="gate-token" class="field mono" type="password" autocomplete="off" spellcheck="false" autocapitalize="off" placeholder="64 hex digits">
    <div id="gate-error" class="gate-error" hidden></div>
    <button class="btn wide" type="submit">CONNECT</button>
    <p class="gate-hint">On the machine running Glance: <code>glanced studio</code> prints the full link.</p>
  </form>
</div>

<div id="app" class="app" hidden>
  <header class="top">
    <div class="brand">
      <img class="wordmark" alt="GLANCE" data-art="wordmark">
      <span class="brand-tag">STUDIO</span>
    </div>
    <div id="readouts" class="readouts"></div>
    <div class="top-actions">
      <div id="theme-tabs" class="tabs" role="tablist" aria-label="Theme"></div>
      <div id="link" class="link" title="Connection to the engine"><span class="led"></span><span id="link-text">LINK</span></div>
      <button id="signout" class="iconbtn" type="button" title="Forget the token on this device" aria-label="Forget token"><img alt="" data-asset="icon-lock-24"></button>
    </div>
  </header>

  <main class="layout">
    <section id="stage" class="stage" aria-label="Boards"></section>
    <aside id="rail" class="rail">
      <section class="panel" id="agents-panel">
        <h2 class="panel-title"><img alt="" data-asset="icon-agent-24">AGENTS</h2>
        <div id="agents"></div>
      </section>
      <section class="panel" id="make-panel">
        <h2 class="panel-title"><img alt="" data-asset="icon-launch-24">MAKE A PAGE</h2>
        <div id="make"></div>
      </section>
      <section class="panel" id="setup-panel">
        <h2 class="panel-title"><img alt="" data-asset="icon-settings-24"><span id="setup-title">BOARD</span></h2>
        <div id="setup"></div>
      </section>
      <section class="panel" id="widgets-panel">
        <h2 class="panel-title"><img alt="" data-asset="icon-sparkle-24">WIDGETS</h2>
        <div id="widgets"></div>
      </section>
      <section class="panel" id="system-panel">
        <h2 class="panel-title"><img alt="" data-asset="icon-usb-24">LINK AND PORTS</h2>
        <div id="system"></div>
      </section>
    </aside>
  </main>
  <footer class="hints"><span>DRAG ON A SCREEN TO SWIPE</span><span>HOLD FOR A LONG PRESS</span><span>WHEEL SCROLLS</span><span><kbd>&larr;</kbd><kbd>&rarr;</kbd> PAGES</span><span><kbd>1</kbd>-<kbd>9</kbd> JUMP</span><span><kbd>B</kbd> BOOT</span><span><kbd>A</kbd> NEEDS YOU</span></footer>
</div>

<div id="lost" class="lost" hidden><div class="toast lost-toast"><img alt="" data-asset="icon-link-24"><span>SIGNAL LOST · RECONNECTING</span></div></div>
<div id="toast" class="toast note" hidden></div>
</body>
</html>
"""#

    static let js = #"""
// Glance Studio. Talks to the engine over one WebSocket: state as JSON,
// frames as binary PNG (whole or a changed rectangle), touches and commands
// back. No dependencies, no build step. Everything the engine sends is put
// on the page as text (textContent), never as markup: session titles come
// from agents and must not be able to run script here.
'use strict';

(() => {
  const TOKEN_KEY = 'glance.studio.token';
  const SELECT_KEY = 'glance.studio.board';
  const W = 320, H = 240;

  // ── Small helpers ──
  const $ = (sel, root = document) => root.querySelector(sel);
  function h(tag, props, ...kids) {
    const el = document.createElement(tag);
    if (props) {
      for (const [k, v] of Object.entries(props)) {
        if (v == null || v === false) continue;
        if (k === 'class') el.className = v;
        else if (k === 'text') el.textContent = v;
        else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
        else if (k === 'dataset') Object.assign(el.dataset, v);
        else el.setAttribute(k, v === true ? '' : v);
      }
    }
    for (const kid of kids.flat()) {
      if (kid == null || kid === false) continue;
      el.append(kid instanceof Node ? kid : String(kid));
    }
    return el;
  }
  const store = {
    get(k) { try { return localStorage.getItem(k); } catch { return null; } },
    set(k, v) { try { localStorage.setItem(k, v); } catch { /* private mode: memory only */ } },
    del(k) { try { localStorage.removeItem(k); } catch { /* ignore */ } },
  };
  const money = (v) => '$' + (v >= 100 ? v.toFixed(0) : v.toFixed(2));
  const kb = (b) => b >= 1e6 ? (b / 1e6).toFixed(1) + ' MB' : (b / 1e3).toFixed(1) + ' KB';
  const clock = (s) => {
    if (s == null) return '';
    s = Math.max(0, Math.round(s));
    if (s < 60) return s + 's';
    if (s < 3600) return Math.floor(s / 60) + 'm' + String(s % 60).padStart(2, '0');
    return Math.floor(s / 3600) + 'h' + String(Math.floor(s / 60) % 60).padStart(2, '0');
  };

  // ── Token: from the link once, then kept on this device, never in the address bar ──
  let token = store.get(TOKEN_KEY);
  (() => {
    const m = location.hash.match(/(?:^#|&)token=([^&]+)/);
    if (m) {
      token = decodeURIComponent(m[1]);
      store.set(TOKEN_KEY, token);
    }
    if (location.hash) history.replaceState(null, '', location.pathname + location.search);
  })();

  // ── State ──
  let hello = null;
  let state = null;
  let theme = null;
  let selected = store.get(SELECT_KEY);
  const units = new Map();   // board id -> unit
  let ws = null, retry = 0, authed = false;
  let seq = 0;
  const pending = new Map();
  const stats = { frames: 0, bytes: 0, fps: 0, bps: 0, t: performance.now() };

  // ── Art: painted chrome, coloured by the engine for the current theme ──
  function artURL(name, tone, ramp) {
    const t = encodeURIComponent(theme || 'neon');
    return `${name}.png?theme=${t}&tone=${tone}${ramp ? '&ramp=' + ramp : ''}`;
  }
  function applyTheme(id) {
    if (!hello) return;
    const t = hello.themes.find((x) => x.id === id) || hello.themes[0];
    theme = t.id;
    const root = document.documentElement.style;
    for (const k of ['background', 'panel', 'edge', 'text', 'dim', 'accent', 'accent2', 'ok', 'warn', 'danger']) {
      root.setProperty('--' + (k === 'background' ? 'bg' : k), t[k]);
    }
    const art = {
      'panel': ['art/panel', 'accent'], 'panel-alert': ['art/panel-alert', 'warn'], 'sheet': ['art/sheet', 'accent'],
      'btn': ['art/button', 'accent'], 'btn-on': ['art/button-pressed', 'accent'], 'btn-warn': ['art/button', 'warn'],
      'btn-danger': ['art/button', 'danger'], 'btn-ok': ['art/button', 'ok'],
      'chip': ['art/chip', 'accent'], 'chip-warn': ['art/chip', 'warn'], 'chip-ok': ['art/chip', 'ok'],
      'chip-danger': ['art/chip', 'danger'], 'chip-dim': ['art/chip', 'dim'], 'chip-accent2': ['art/chip', 'accent2'],
      'row': ['art/row', 'edge'], 'row-hi': ['art/row', 'accent'], 'row-warn': ['art/row', 'warn'],
      'tab': ['art/tab', 'edge'], 'tab-on': ['art/tab-on', 'accent'], 'header': ['art/header', 'accent'],
      'toast': ['art/toast', 'accent'], 'track': ['art/track', 'accent'],
    };
    for (const [k, [name, tone]] of Object.entries(art)) root.setProperty('--a-' + k, `url("${artURL(name, tone)}")`);
    for (const img of document.querySelectorAll('img[data-art]')) {
      img.src = artURL('art/' + img.dataset.art, img.dataset.tone || 'accent');
    }
    for (const img of document.querySelectorAll('img[data-asset]')) {
      img.src = artURL('asset/' + img.dataset.asset, img.dataset.tone || 'accent', 'glyph');
    }
    document.body.classList.toggle('tinted', t.id !== 'neon');
    const meta = document.querySelector('meta[name=theme-color]');
    if (meta) meta.content = t.background;
    for (const tab of document.querySelectorAll('#theme-tabs .tab')) tab.classList.toggle('on', tab.dataset.theme === t.id);
  }
  function glyph(name, tone = 'accent') {
    return h('img', { alt: '', src: artURL('asset/' + name, tone, 'glyph'), dataset: { asset: name, tone } });
  }

  // ── Notes ──
  let noteTimer = 0;
  function note(text, bad) {
    const el = $('#toast');
    el.textContent = text;
    el.classList.toggle('bad', !!bad);
    el.hidden = false;
    clearTimeout(noteTimer);
    noteTimer = setTimeout(() => { el.hidden = true; }, bad ? 4200 : 2200);
  }

  // ── Connection ──
  function showGate(error) {
    $('#app').hidden = true;
    $('#lost').hidden = true;
    $('#gate').hidden = false;
    const e = $('#gate-error');
    e.hidden = !error;
    e.textContent = error || '';
    setTimeout(() => $('#gate-token').focus(), 50);
  }

  function connect() {
    if (!token) { showGate(); return; }
    const url = (location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/studio/socket';
    const sock = new WebSocket(url);
    ws = sock;
    sock.binaryType = 'arraybuffer';
    sock.onopen = () => sock.send(JSON.stringify({ op: 'auth', token }));
    sock.onmessage = (ev) => {
      if (typeof ev.data === 'string') {
        let msg;
        try { msg = JSON.parse(ev.data); } catch { return; }
        onMessage(msg);
      } else {
        onFrame(ev.data);
      }
    };
    sock.onclose = (ev) => {
      if (ws !== sock) return;
      ws = null;
      setLink(false);
      for (const [, p] of pending) p.reject(new Error('connection lost'));
      pending.clear();
      if (ev.code === 4401) {
        authed = false;
        store.del(TOKEN_KEY);
        token = null;
        showGate('THAT TOKEN WAS NOT ACCEPTED');
        return;
      }
      if (authed) $('#lost').hidden = false;
      retry = Math.min(retry + 1, 6);
      setTimeout(connect, 250 * 2 ** retry);
    };
  }

  function send(op, data = {}, wantReply = true) {
    if (!ws || ws.readyState !== 1) return Promise.reject(new Error('not connected'));
    const msg = Object.assign({ op }, data);
    if (!wantReply) { ws.send(JSON.stringify(msg)); return Promise.resolve(); }
    msg.id = ++seq;
    ws.send(JSON.stringify(msg));
    return new Promise((resolve, reject) => pending.set(msg.id, { resolve, reject }));
  }
  function command(op, data) {
    return send(op, data).then((r) => {
      if (!r.ok) throw new Error(r.error || 'failed');
      return r;
    }).catch((e) => { note(String(e.message || e).toUpperCase(), true); throw e; });
  }

  function onMessage(msg) {
    switch (msg.type) {
      case 'auth':
        if (!msg.ok) return;
        authed = true;
        retry = 0;
        hello = msg.hello;
        $('#gate').hidden = true;
        $('#lost').hidden = true;
        $('#app').hidden = false;
        setLink(true);
        buildThemeTabs();
        break;
      case 'state':
        state = msg.state;
        if (theme !== state.theme) applyTheme(state.theme);
        render();
        break;
      case 'reply': {
        const p = pending.get(msg.id);
        if (p) { pending.delete(msg.id); p.resolve(msg); } else if (!msg.ok) note(String(msg.error).toUpperCase(), true);
        break;
      }
      default:
        break;
    }
  }

  function setLink(up) {
    $('#link .led').className = 'led ' + (up ? 'live' : 'bad');
    $('#link-text').textContent = up ? 'LINK' : 'NO LINK';
  }

  setInterval(() => {
    if (ws && ws.readyState === 1 && authed) send('ping', {}, false);
    const now = performance.now();
    const dt = (now - stats.t) / 1000;
    stats.fps = stats.frames / dt;
    stats.bps = stats.bytes / dt;
    stats.frames = 0; stats.bytes = 0; stats.t = now;
    const el = $('#link-text');
    if (el && ws && authed) el.textContent = `${stats.fps.toFixed(1)} FPS · ${kb(stats.bps)}/S`;
  }, 1000);

  // ── Frames ──
  const decoder = new TextDecoder();
  function onFrame(buf) {
    const v = new DataView(buf);
    if (v.getUint8(0) !== 1) return;
    const n = v.getUint8(1);
    const id = decoder.decode(new Uint8Array(buf, 2, n));
    let o = 2 + n;
    const version = v.getUint32(o), base = v.getUint32(o + 4);
    const x = v.getUint16(o + 8), y = v.getUint16(o + 10), w = v.getUint16(o + 12), hh = v.getUint16(o + 14);
    o += 16;
    stats.frames++;
    stats.bytes += buf.byteLength;
    const u = units.get(id);
    const ack = () => send('ack', {}, false).catch(() => {});
    if (!u) { ack(); return; }
    // Decode in order per board; a crop only applies on top of the version it was made from.
    u.chain = u.chain.then(async () => {
      try {
        if (base !== 0 && base !== u.version) { send('resync', { board: id }, false).catch(() => {}); return; }
        const bmp = await createImageBitmap(new Blob([new Uint8Array(buf, o)], { type: 'image/png' }));
        u.src.drawImage(bmp, x, y, w, hh);
        bmp.close && bmp.close();
        u.version = version;
        paint(u);
      } catch (e) {
        send('resync', { board: id }, false).catch(() => {});
      } finally {
        ack();
      }
    });
  }

  function paint(u) {
    const k = u.scale;
    u.lcd.imageSmoothingEnabled = false;
    u.lcd.drawImage(u.srcCanvas, 0, 0, W * k, H * k);
    u.amb.drawImage(u.srcCanvas, 0, 0, 32, 24);
  }

  // ── Board units ──
  function makeUnit(b) {
    const srcCanvas = h('canvas', { width: W, height: H });
    const lcdCanvas = h('canvas', { class: 'lcd', width: W * 2, height: H * 2, 'aria-label': 'Screen of ' + b.name });
    const ambCanvas = h('canvas', { class: 'ambient', width: 32, height: 24 });
    const dot = h('div', { class: 'touchdot' });
    const veil = h('div', { class: 'veil', hidden: true });
    const screen = h('div', { class: 'screen' }, lcdCanvas, h('div', { class: 'glass' }), veil, dot);
    const nameBtn = h('button', { class: 'unit-name', type: 'button', title: 'Select this board' });
    const kindChip = h('span', { class: 'chip dim' });
    const led = h('span', { class: 'led' });
    const attn = h('button', { class: 'chip warn attn', type: 'button', hidden: true, title: 'Open what needs you' });
    const meta = h('span', { class: 'meta' });
    const pagebar = h('div', { class: 'pagebar', role: 'tablist' });
    const unit = {
      id: b.id, board: b, version: 0, chain: Promise.resolve(), scale: 2,
      srcCanvas, src: srcCanvas.getContext('2d'), lcdCanvas, lcd: lcdCanvas.getContext('2d'),
      amb: ambCanvas.getContext('2d'), screen, dot, veil, nameBtn, kindChip, led, attn, meta, pagebar,
      el: null, pageKey: '',
    };
    unit.src.fillStyle = '#000';
    unit.src.fillRect(0, 0, W, H);
    const boot = h('button', { class: 'btn small', type: 'button', title: 'BOOT button: next page. Hold for a second: turn the picture' }, 'BOOT');
    unit.el = h('div', { class: 'unit', dataset: { id: b.id } },
      h('div', { class: 'unit-head' }, nameBtn, kindChip, led, attn, h('span', { class: 'spacer' }), meta),
      h('div', { class: 'device' }, ambCanvas, screen, h('img', { class: 'bezel', src: 'img/bezel.png', alt: '', draggable: 'false' })),
      pagebar,
      h('div', { class: 'unit-controls' },
        h('button', { class: 'btn small', type: 'button', title: 'Previous page (swipe right)', onclick: () => swipe(unit, 'right') }, '◀ PREV'),
        boot,
        h('button', { class: 'btn small', type: 'button', title: 'Next page (swipe left)', onclick: () => swipe(unit, 'left') }, 'NEXT ▶'),
        h('button', { class: 'btn small', type: 'button', onclick: () => { select(unit.id); document.getElementById('setup-panel').scrollIntoView({ behavior: 'smooth', block: 'start' }); } }, 'SETUP')));
    nameBtn.addEventListener('click', () => select(unit.id));
    attn.addEventListener('click', () => command('attention', { board: unit.id }).catch(() => {}));
    holdButton(boot, () => command('button', { board: unit.id, long: false }).catch(() => {}),
      () => { command('button', { board: unit.id, long: true }).then(() => note('BOARD TURNED 180°')).catch(() => {}); });
    attachTouch(unit);
    unit.el.addEventListener('pointerdown', () => select(unit.id), true);
    new ResizeObserver(() => rescale(unit)).observe(screen);
    return unit;
  }

  function holdButton(btn, short, long) {
    let timer = 0, fired = false;
    btn.addEventListener('pointerdown', () => {
      fired = false;
      timer = setTimeout(() => { fired = true; long(); }, 1000);
    });
    const end = () => clearTimeout(timer);
    btn.addEventListener('pointerup', end);
    btn.addEventListener('pointerleave', end);
    btn.addEventListener('click', () => { if (!fired) short(); });
  }

  // Backing store: an integer multiple of 320x240 a little above the shown size, filled with
  // nearest-neighbour, so the browser only ever scales down a sharp picture.
  function rescale(u) {
    const r = u.screen.getBoundingClientRect();
    const k = Math.max(2, Math.min(5, Math.ceil((r.width * (window.devicePixelRatio || 1)) / W)));
    if (k === u.scale) return;
    u.scale = k;
    u.lcdCanvas.width = W * k;
    u.lcdCanvas.height = H * k;
    paint(u);
  }

  function swipe(u, direction) { command('swipe', { board: u.id, direction }).catch(() => {}); }

  // Pointer and touch on the screen become board touches, at the board's own resolution.
  function attachTouch(u) {
    const el = u.screen;
    let active = null, last = null, lastSent = 0, raf = 0, wheelAt = 0;
    const toBoard = (e) => {
      const r = el.getBoundingClientRect();
      return {
        x: Math.max(0, Math.min(W - 1, Math.round(((e.clientX - r.left) / r.width) * W))),
        y: Math.max(0, Math.min(H - 1, Math.round(((e.clientY - r.top) / r.height) * H))),
        px: e.clientX - r.left, py: e.clientY - r.top,
      };
    };
    const moveDot = (p) => { u.dot.style.left = p.px + 'px'; u.dot.style.top = p.py + 'px'; };
    const touch = (phase, p) => send('touch', { board: u.id, phase, x: p.x, y: p.y }, false).catch(() => {});
    const flush = () => {
      raf = 0;
      if (!active || !last || (last.x === active.sentX && last.y === active.sentY)) return;
      active.sentX = last.x; active.sentY = last.y; lastSent = performance.now();
      touch('move', last);
    };
    el.addEventListener('pointerdown', (e) => {
      if (e.pointerType === 'mouse' && e.button !== 0) return;
      if (active) return;
      e.preventDefault();
      el.setPointerCapture(e.pointerId);
      const p = toBoard(e);
      active = { id: e.pointerId, sentX: p.x, sentY: p.y, startX: p.x, startY: p.y };
      last = p;
      moveDot(p);
      u.dot.style.setProperty('--hold', (hello ? hello.gestures.longPress : 0.55) + 's');
      u.dot.classList.remove('hold');
      void u.dot.offsetWidth;
      u.dot.classList.add('down', 'hold');
      touch('down', p);
    });
    el.addEventListener('pointermove', (e) => {
      if (!active || e.pointerId !== active.id) return;
      const p = toBoard(e);
      last = p;
      moveDot(p);
      if (Math.abs(p.x - active.startX) > 6 || Math.abs(p.y - active.startY) > 6) u.dot.classList.remove('hold');
      // At most one move per animation frame, and none when the board pixel did not change.
      if (performance.now() - lastSent > 16) flush();
      else if (!raf) raf = requestAnimationFrame(flush);
    });
    const finish = (e) => {
      if (!active || e.pointerId !== active.id) return;
      const p = e.type === 'pointercancel' ? last : toBoard(e);
      if (raf) { cancelAnimationFrame(raf); raf = 0; }
      if (p.x !== active.sentX || p.y !== active.sentY) touch('move', p);
      touch('up', p);
      active = null;
      u.dot.classList.remove('down', 'hold');
    };
    el.addEventListener('pointerup', finish);
    el.addEventListener('pointercancel', finish);
    el.addEventListener('contextmenu', (e) => e.preventDefault());
    el.addEventListener('wheel', (e) => {
      e.preventDefault();
      const now = performance.now();
      if (now - wheelAt < 350 || Math.abs(e.deltaY) < 4) return;
      wheelAt = now;
      swipe(u, e.deltaY > 0 ? 'up' : 'down');
    }, { passive: false });
  }

  function select(id) {
    if (selected === id) return;
    selected = id;
    store.set(SELECT_KEY, id);
    for (const u of units.values()) u.el.classList.toggle('selected', u.id === id);
    renderSetup(true);
  }

  // ── Rendering state ──
  function render() {
    if (!state || !hello) return;
    renderReadouts();
    renderBoards();
    renderAgents();
    renderSetup(false);
    renderWidgets();
    renderSystem();
  }

  function stat(k, v, cls, onclick) {
    return h('div', { class: 'stat ' + (cls || '') + (onclick ? ' clickable' : ''), onclick }, h('span', { class: 'v', text: v }), h('span', { class: 'k', text: k }));
  }

  function renderReadouts() {
    const c = state.cockpit;
    const need = c.attention + c.agentQuestions;
    const el = $('#readouts');
    el.replaceChildren(
      stat('RUNNING', String(c.running), 'ok'),
      stat('NEED YOU', String(need), need ? 'warn hot' : '', need ? () => openAttention() : null),
      stat('SESSIONS', String(c.sessions)),
      stat('BURN / H', money(c.costPerHour), 'accent2'),
      stat('BOARDS', String(state.boards.filter((b) => b.identified).length)));
  }

  function openAttention() {
    const u = units.get(selected) || units.values().next().value;
    if (u) command('attention', { board: u.id }).catch(() => {});
  }

  function renderBoards() {
    const stage = $('#stage');
    const boards = state.boards.filter((b) => b.identified);
    const ids = new Set(boards.map((b) => b.id));
    for (const [id, u] of units) {
      if (!ids.has(id)) { u.el.remove(); units.delete(id); }
    }
    if (!selected || !ids.has(selected)) {
      selected = boards.length ? boards[0].id : null;
    }
    let fresh = false;
    for (const b of boards) {
      let u = units.get(b.id);
      if (!u) {
        u = makeUnit(b);
        units.set(b.id, u);
        fresh = true;
        send('resync', { board: b.id }, false).catch(() => {});
      }
      u.board = b;
      updateUnit(u);
    }
    // Order: as the engine lists them, then the "add" slot.
    const order = boards.map((b) => units.get(b.id).el);
    let add = $('#add-unit');
    if (!add) {
      add = h('button', { id: 'add-unit', class: 'add-unit', type: 'button', onclick: addBoard },
        h('img', { src: 'img/bezel.png', alt: '' }),
        h('span', null, '+ ADD VIRTUAL BOARD', h('small', { text: 'a software board that behaves like the real one' })));
    }
    // A wall: its boards first, in their rows and columns, turned-over boards turned.
    const wall = state.wall, place = new Map((wall ? wall.boards : []).map((w) => [w.id, w]));
    order.sort((a, b) => (place.has(a.dataset.id) ? 0 : 1) - (place.has(b.dataset.id) ? 0 : 1));
    stage.style.gridTemplateColumns = wall ? `repeat(${wall.columns}, minmax(0, 1fr))` : '';
    for (const u of units.values()) {
      const w = place.get(u.id), flip = !!(w && w.flipped);
      u.el.style.gridColumn = w ? String(w.column + 1) : ''; u.el.style.gridRow = w ? String(w.row + 1) : '';
      u.el.querySelector('.bezel').style.transform = flip ? 'rotate(180deg)' : '';
      u.screen.style.left = flip ? '15.256%' : ''; u.screen.style.top = flip ? '7.909%' : '';
    }
    order.push(add);
    const current = Array.from(stage.children);
    if (current.length !== order.length || current.some((el, i) => el !== order[i])) stage.replaceChildren(...order);
    if (fresh) for (const u of units.values()) u.el.classList.toggle('selected', u.id === selected);
  }

  function addBoard() {
    command('addBoard', {}).then((r) => { if (r.board) { note('VIRTUAL BOARD ADDED'); setTimeout(() => select(r.board), 300); } }).catch(() => {});
  }

  function updateUnit(u) {
    const b = u.board;
    u.nameBtn.textContent = b.name.toUpperCase();
    u.kindChip.textContent = b.kind === 'virtual' ? 'VIRTUAL' : 'USB';
    u.kindChip.title = b.path || 'Runs inside the engine';
    u.led.className = 'led ' + (b.status === 'live' ? 'live' : b.status === 'failed' ? 'bad' : 'warn');
    u.led.title = b.statusLabel;
    u.attn.hidden = !b.attention;
    u.attn.textContent = b.attention ? `${b.attention} NEED${b.attention === 1 ? 'S' : ''} YOU` : '';
    u.attn.classList.toggle('hot', !!b.attention);
    u.meta.textContent = b.kind === 'virtual' ? `${b.themeName.toUpperCase()} · ${Math.round(b.brightness * 100)}%` : `${b.path} · ${b.link.fps} FPS · ${kb(b.link.bps)}/S`;
    // Backlight as the panel would show it; off is nearly black, not invisible.
    const level = b.backlight / 255;
    u.lcdCanvas.style.filter = level <= 0 ? 'brightness(0.06)' : `brightness(${(0.25 + 0.75 * level).toFixed(3)})`;
    const veil = b.status === 'live' ? '' : b.status === 'unplugged' ? 'NO SIGNAL\nUNPLUGGED' : b.status === 'flashing' ? b.statusLabel : b.status === 'failed' ? 'PORT ERROR' : 'LINKING';
    u.veil.hidden = !veil;
    u.veil.textContent = veil;
    u.el.classList.toggle('selected', u.id === selected);
    const key = JSON.stringify([b.pages.map((p) => p.id), b.page]);
    if (key !== u.pageKey) {
      u.pageKey = key;
      u.pagebar.replaceChildren(...b.pages.map((p, i) => h('button', {
        class: 'tab' + (p.id === b.page ? ' on' : ''), type: 'button', role: 'tab', 'aria-selected': String(p.id === b.page),
        title: p.summary || p.name, text: shortName(p, i),
        onclick: () => command('page', { board: u.id, page: p.id }).catch(() => {}),
      })));
      const on = u.pagebar.querySelector('.on');
      if (on) on.scrollIntoView({ block: 'nearest', inline: 'nearest' });
    }
  }

  function shortName(p) {
    const n = p.name.replace(/^Agent /, '').toUpperCase();
    return n.length > 14 ? n.slice(0, 13) + '…' : n;
  }

  // ── Agents ──
  const statusTone = { needsYou: 'warn', running: '', retrying: 'warn', failed: 'danger', done: 'ok', idle: 'dim' };
  const avatarTones = ['accent', 'accent2', 'ok', 'accent', 'accent2', 'warn', 'ok', 'accent2'];

  function renderAgents() {
    const c = state.cockpit;
    const panel = $('#agents-panel');
    const need = c.attention + c.agentQuestions;
    panel.classList.toggle('alert', need > 0);
    const kids = [];
    if (need) {
      kids.push(h('button', { class: 'btn warn wide needs', type: 'button', onclick: openAttention },
        glyph('icon-needs-you-24', 'warn'), h('span', { class: 'clip', text: `${need} WAITING ON YOU · OPEN ON ${selectedName()}` })));
    }
    if (!c.list.length) kids.push(h('div', { class: 'empty', text: c.hosts.length ? 'No sessions yet. Start an agent in OpenCode and it shows up here.' : 'No OpenCode hosts. glanced run --cockpit live watches the local server.' }));
    for (const s of c.list.slice(0, 12)) {
      const tone = statusTone[s.status] ?? '';
      const avatarTone = avatarTones[(s.avatar - 1) % 8];
      const lines = [
        h('div', { class: 't', text: s.title }),
        h('div', { class: 's', text: [s.project, s.hostName || s.host, s.agent].filter(Boolean).join(' · ') }),
      ];
      if (s.waiting.length) {
        for (const w of s.waiting.slice(0, 2)) lines.push(h('div', { class: 'w', text: `${w.kind === 'permission' ? 'WANTS TO' : 'ASKS'} ${w.title}${w.detail ? ': ' + w.detail : ''}` }));
      } else if (s.activity) {
        lines.push(h('div', { class: 'a', text: s.activity }));
      }
      kids.push(h('div', {
        class: 'row session clickable' + (s.status === 'needsYou' ? ' warn' : ''), title: 'Open this session on ' + selectedName(),
        onclick: () => { const u = units.get(selected); if (u) command('session', { board: u.id, host: s.host, session: s.id }).catch(() => {}); },
      },
      h('img', { class: 'avatar', alt: '', src: artURL(`asset/avatar-${s.avatar}-96`, avatarTone) }),
      h('div', { class: 'body' }, lines),
      h('div', { class: 'end' },
        h('span', { class: 'chip ' + tone, text: s.statusLabel + (s.run != null && (s.status === 'running' || s.status === 'needsYou') ? ' ' + clock(s.run) : '') }),
        h('span', { class: 'cost', text: money(s.cost) }))));
    }
    if (c.list.length > 12) kids.push(h('div', { class: 'empty', text: `+ ${c.list.length - 12} more on the cockpit page` }));
    if (c.hosts.length) {
      kids.push(h('div', { class: 'hosts' }, c.hosts.map((x) => h('span', { title: x.detail || x.url || '' },
        h('span', { class: 'led ' + (x.live ? 'live' : x.connection === 'CONNECTING' ? 'warn' : 'bad') }), `${x.name.toUpperCase()} ${x.connection}`))));
    }
    $('#agents').replaceChildren(...kids);
  }

  function selectedName() {
    const u = units.get(selected);
    return u ? u.board.name.toUpperCase() : 'BOARD';
  }

  // ── Board setup ──
  let setupFor = null, dragging = false, confirmRemove = 0;

  function renderSetup(force) {
    const box = $('#setup');
    const u = units.get(selected);
    $('#setup-title').textContent = u ? `${u.board.name.toUpperCase()} SETUP` : 'BOARD SETUP';
    if (!u) { box.replaceChildren(h('div', { class: 'empty', text: 'No boards. Add a virtual one, or plug one in.' })); setupFor = null; return; }
    const b = u.board;
    if (force || setupFor !== b.id || !box.firstChild) buildSetup(box, u);
    const s = box._refs;
    if (document.activeElement !== s.name) s.name.value = b.name;
    const themeValue = b.theme || 'global';
    for (const t of s.themes) t.classList.toggle('on', t.dataset.v === themeValue);
    if (!s.sliding) { s.range.value = Math.round(b.brightness * 100); s.out.value = Math.round(b.brightness * 100) + '%'; }
    s.flip.classList.toggle('on', b.flipped);
    s.auto.classList.toggle('on', b.autoDim);
    s.night.classList.toggle('on', b.nightDim);
    s.led.classList.toggle('on', !!b.attentionLED);
    s.away.classList.toggle('on', !!b.awayDim);
    if (!dragging) renderPages(s, b);
    s.info.replaceChildren(...[
      ['ID', b.id], ['KIND', b.kind === 'virtual' ? 'virtual (inside the engine)' : 'USB ' + (b.path || '')],
      ['STATUS', b.statusLabel + (b.error ? ' · ' + b.error : '')],
      ['BOARD', b.firmware && b.kind !== 'virtual' ? `${b.firmware.model}${b.firmware.screen ? ' · ' + b.firmware.screen : ''}` : '-'],
      ['FIRMWARE', b.firmware ? `${b.firmware.version} · ${b.firmware.panel} · touch ${b.firmware.touch}` : '-'],
      ['LINK', `${b.link.fps} fps · ${kb(b.link.bps)}/s · ${b.link.frames} frames · ${b.link.timeouts} timeouts`],
      ['BACKLIGHT', `${b.backlight}/255${b.light != null ? ' · light ' + b.light : ''}`],
    ].flatMap(([k, v]) => [h('span', { text: k }), h('b', { text: v })]));
    s.remove.hidden = b.kind !== 'virtual';
  }

  function buildSetup(box, u) {
    setupFor = u.id;
    const id = u.id;
    const name = h('input', { class: 'field', type: 'text', maxlength: '40', spellcheck: 'false', 'aria-label': 'Board name' });
    const commit = () => { if (name.value.trim() && name.value !== units.get(id)?.board.name) command('rename', { board: id, name: name.value }).catch(() => {}); };
    name.addEventListener('change', commit);
    name.addEventListener('keydown', (e) => { if (e.key === 'Enter') name.blur(); });
    const themes = ['global', ...hello.themes.map((t) => t.id)].map((v) => h('button', {
      class: 'tab', type: 'button', dataset: { v }, text: v.toUpperCase(),
      onclick: () => command('theme', { board: id, theme: v === 'global' ? null : v }).catch(() => {}),
    }));
    const range = h('input', { type: 'range', min: '0', max: '100', step: '1', 'aria-label': 'Brightness' });
    const out = h('output');
    const refs = { name, themes, range, out, sliding: false };
    let sendTimer = 0;
    // The value is taken when it is set, and the slider ignores state until the engine has it,
    // so a state update in between cannot snap it back.
    range.addEventListener('input', () => {
      refs.sliding = true;
      const value = range.value / 100;
      out.value = range.value + '%';
      clearTimeout(sendTimer);
      sendTimer = setTimeout(() => {
        command('brightness', { board: id, value }).catch(() => {}).finally(() => { if (sendTimer === mine) refs.sliding = false; });
      }, 40);
      const mine = sendTimer;
    });
    const toggle = (label, op, key) => h('button', {
      class: 'btn small', type: 'button', text: label,
      onclick: () => command(op, { board: id, on: !units.get(id).board[key] }).catch(() => {}),
    });
    refs.flip = toggle('FLIP 180°', 'flipped', 'flipped');
    refs.auto = toggle('AUTO-DIM', 'autoDim', 'autoDim');
    refs.night = toggle('NIGHT-DIM', 'nightDim', 'nightDim');
    refs.led = toggle('NEEDS-YOU LED', 'attentionLED', 'attentionLED');
    refs.away = toggle('AWAY-DIM', 'awayDim', 'awayDim');
    refs.list = h('ol', { class: 'pagelist' });
    refs.add = h('div', { class: 'addlist' });
    refs.info = h('div', { class: 'kv' });
    refs.remove = h('button', { class: 'btn small danger', type: 'button', text: 'REMOVE BOARD' });
    refs.remove.addEventListener('click', () => {
      if (Date.now() - confirmRemove > 3000) {
        confirmRemove = Date.now();
        refs.remove.textContent = 'PRESS AGAIN TO REMOVE';
        setTimeout(() => { refs.remove.textContent = 'REMOVE BOARD'; }, 3000);
        return;
      }
      confirmRemove = 0;
      command('removeBoard', { board: id }).then(() => note('BOARD REMOVED')).catch(() => {});
    });
    box.replaceChildren(
      h('label', { class: 'field-label', text: 'NAME' }), name,
      h('div', { class: 'field-label', text: 'THEME' }), h('div', { class: 'tabs' }, themes),
      h('div', { class: 'field-label', text: 'BRIGHTNESS' }), h('div', { class: 'slider' }, range, out),
      h('div', { class: 'field-label', text: 'PANEL' }), h('div', { class: 'toggles' }, refs.flip, refs.auto, refs.night, refs.led, refs.away),
      h('div', { class: 'field-label', text: 'PAGES · DRAG TO REORDER' }), refs.list,
      h('div', { class: 'field-label', text: 'ADD A PAGE' }), refs.add,
      h('div', { class: 'actions' },
        h('button', { class: 'btn small', type: 'button', text: 'DEFAULT PAGES', onclick: () => command('resetPages', { board: id }).catch(() => {}) }),
        refs.remove),
      h('div', { class: 'field-label', text: 'DIAGNOSTICS' }), refs.info);
    box._refs = refs;
  }

  function renderPages(s, b) {
    const id = b.id;
    const ids = b.pages.map((p) => p.id);
    const sourceTone = { catalog: 'dim', agent: 'accent2', widget: 'ok' };
    s.list.replaceChildren(...b.pages.map((p) => {
      const grip = h('span', { class: 'grip', title: 'Drag to reorder', text: '⋮⋮' });
      const li = h('li', { class: 'row' + (p.id === b.page ? ' current' : ''), dataset: { id: p.id } },
        grip,
        h('div', { class: 'pn' }, p.name, h('small', { text: p.id })),
        h('span', { class: 'chip ' + (sourceTone[p.source] || 'dim'), text: p.source.toUpperCase() }),
        h('button', {
          class: 'x', type: 'button', title: 'Remove from this board', 'aria-label': 'Remove ' + p.name, text: '×',
          onclick: () => { if (ids.length > 1) command('pages', { board: id, pages: ids.filter((x) => x !== p.id) }).catch(() => {}); },
        }));
      dragHandle(grip, li, s.list, id);
      return li;
    }));
    const missing = state.pages.filter((p) => !ids.includes(p.id));
    s.add.replaceChildren(...(missing.length ? missing.map((p) => h('button', {
      class: 'chip ' + (sourceTone[p.source] === 'dim' ? '' : sourceTone[p.source]), type: 'button', title: p.summary, text: '+ ' + p.name.toUpperCase(),
      onclick: () => command('pages', { board: id, pages: [...ids, p.id] }).catch(() => {}),
    })) : [h('div', { class: 'empty', text: 'Every page is on this board.' })]));
  }

  // Reorder by dragging the grip: works with a mouse and with a finger.
  function dragHandle(grip, li, list, boardID) {
    grip.addEventListener('pointerdown', (e) => {
      e.preventDefault();
      grip.setPointerCapture(e.pointerId);
      dragging = true;
      li.classList.add('dragging');
      const grab = e.clientY - li.getBoundingClientRect().top;
      const move = (ev) => {
        li.style.transform = '';
        let before = null;
        for (const s of list.children) {
          if (s === li) continue;
          const r = s.getBoundingClientRect();
          if (ev.clientY < r.top + r.height / 2) { before = s; break; }
        }
        if (li.nextSibling !== before) list.insertBefore(li, before);
        li.style.transform = `translateY(${ev.clientY - grab - li.getBoundingClientRect().top}px)`;
      };
      const up = () => {
        grip.removeEventListener('pointermove', move);
        grip.removeEventListener('pointerup', up);
        grip.removeEventListener('pointercancel', up);
        li.style.transform = '';
        li.classList.remove('dragging');
        dragging = false;
        const order = Array.from(list.children).map((x) => x.dataset.id);
        const was = units.get(boardID)?.board.pages.map((p) => p.id) || [];
        if (order.join() !== was.join()) {
          command('pages', { board: boardID, pages: order }).then(() => note('PAGES REORDERED')).catch(() => renderSetup(true));
        }
      };
      grip.addEventListener('pointermove', move);
      grip.addEventListener('pointerup', up);
      grip.addEventListener('pointercancel', up);
    });
  }

  // ── Widgets and system ──
  function renderWidgets() {
    const list = state.widgets;
    const tone = { running: 'ok', waiting: '', starting: 'dim', failed: 'danger' };
    const failing = list.some((w) => w.state === 'failed');
    $('#widgets-panel').classList.toggle('alert', failing);
    if (!list.length) {
      $('#widgets').replaceChildren(h('div', { class: 'empty', text: 'No widget scripts. Put scripts in the widget folder (glanced run --widgets DIR) and each becomes a page.' }));
      return;
    }
    $('#widgets').replaceChildren(...list.flatMap((w) => {
      const when = w.state === 'waiting' && w.in != null ? `next run in ${clock(w.in)}` : w.state === 'failed' && w.in != null ? `retry in ${clock(w.in)}` : '';
      const out = [h('div', { class: 'row widget' },
        glyph('icon-sparkle-24', tone[w.state] || 'accent'),
        h('div', null, h('div', { class: 't', text: w.title }), h('div', { class: 's', text: [w.path, `${w.runs} runs`, `${w.frames} frames`, when].filter(Boolean).join(' · ') })),
        h('span', { class: 'chip ' + (tone[w.state] ?? ''), text: w.state.toUpperCase() }))];
      if (w.state === 'failed' || w.stderr.length) {
        const text = [w.message, ...w.stderr].filter(Boolean).join('\n');
        if (text) out.push(h('div', { class: 'stderr', text }));
      }
      return out;
    }));
  }

  function renderSystem() {
    const c = state.control;
    const kids = [h('div', { class: 'kv' }, ...[
      ['API', c.running ? c.url : 'off' + (c.error ? ' · ' + c.error : '')],
      ['LAN', c.lan ? 'on: reachable from your network, token required' : 'off: this machine only (glanced --lan)'],
      ['ADDRESSES', c.addresses.join('  ') || '-'],
      ['STREAM', `${stats.fps.toFixed(1)} frames/s · ${kb(stats.bps)}/s to this browser`],
      ['SERIAL', state.serial ? `${state.ports.length} port${state.ports.length === 1 ? '' : 's'} seen` : 'not scanned (demo or --no-serial)'],
    ].flatMap(([k, v]) => [h('span', { text: k }), h('b', { text: v })]))];
    if (state.ports.length) {
      kids.push(h('div', { class: 'field-label', text: 'SERIAL PORTS' }));
      for (const p of state.ports) {
        kids.push(h('div', { class: 'port' }, h('span', { text: p.path }),
          h('span', null, h('span', { class: 'chip ' + (p.likely ? 'ok' : 'dim'), text: p.likely ? 'LIKELY BOARD' : (p.usb || p.bridge || '').toUpperCase() }))));
      }
    }
    $('#system').replaceChildren(...kids);
  }

  // ── Header theme tabs, keyboard, gate ──
  function buildThemeTabs() {
    $('#theme-tabs').replaceChildren(...hello.themes.map((t) => h('button', {
      class: 'tab' + (t.id === theme ? ' on' : ''), type: 'button', role: 'tab', dataset: { theme: t.id }, text: t.name.toUpperCase(),
      onclick: () => command('globalTheme', { theme: t.id }).catch(() => {}),
    })));
  }

  document.addEventListener('keydown', (e) => {
    if (!authed || e.metaKey || e.ctrlKey || e.altKey) return;
    if (e.target instanceof HTMLInputElement || e.target instanceof HTMLTextAreaElement) return;
    const u = units.get(selected);
    if (!u) return;
    const k = e.key;
    if (k === 'ArrowLeft') swipe(u, 'right');
    else if (k === 'ArrowRight') swipe(u, 'left');
    else if (k === 'ArrowUp') swipe(u, 'down');
    else if (k === 'ArrowDown') swipe(u, 'up');
    else if (k === 'b' || k === 'B') command('button', { board: u.id, long: false }).catch(() => {});
    else if (k === 'a' || k === 'A') openAttention();
    else if (/^[1-9]$/.test(k)) {
      const p = u.board.pages[Number(k) - 1];
      if (p) command('page', { board: u.id, page: p.id }).catch(() => {});
    } else return;
    e.preventDefault();
  });

  $('#gate-form').addEventListener('submit', (e) => {
    e.preventDefault();
    let v = $('#gate-token').value.trim();
    const m = v.match(/token=([^&\s]+)/);
    if (m) v = decodeURIComponent(m[1]);
    if (!v) return;
    token = v;
    store.set(TOKEN_KEY, token);
    $('#gate-token').value = '';
    $('#gate-error').hidden = true;
    connect();
  });

  $('#signout').addEventListener('click', () => {
    store.del(TOKEN_KEY);
    token = null;
    authed = false;
    if (ws) { const s = ws; ws = null; s.close(); }
    showGate('TOKEN FORGOTTEN ON THIS DEVICE');
  });

  // Gate art before any theme is known.
  theme = 'neon';
  for (const img of document.querySelectorAll('img[data-art]')) img.src = artURL('art/' + img.dataset.art, 'accent');
  for (const img of document.querySelectorAll('img[data-asset]')) img.src = artURL('asset/' + img.dataset.asset, 'accent', 'glyph');
  document.documentElement.style.setProperty('--a-sheet', `url("${artURL('art/sheet', 'accent')}")`);
  document.documentElement.style.setProperty('--a-btn', `url("${artURL('art/button', 'accent')}")`);
  document.documentElement.style.setProperty('--a-btn-on', `url("${artURL('art/button-pressed', 'accent')}")`);
  document.documentElement.style.setProperty('--a-row', `url("${artURL('art/row', 'edge')}")`);
  document.documentElement.style.setProperty('--a-row-hi', `url("${artURL('art/row', 'accent')}")`);
  theme = null;
  connect();
})();
"""#

    static let css = #"""
/* Glance Studio. The chrome is the project's painted art (9-sliced through
   border-image, coloured per theme by the engine); colours are the board
   themes. Art URLs are set as custom properties by app.js. */

@font-face { font-family: "Orbitron"; src: url("font/Orbitron.ttf") format("truetype"); font-weight: 400 900; font-display: swap; }
@font-face { font-family: "Chakra Petch"; src: url("font/ChakraPetch-Medium.ttf") format("truetype"); font-weight: 500; font-display: swap; }
@font-face { font-family: "Chakra Petch"; src: url("font/ChakraPetch-Bold.ttf") format("truetype"); font-weight: 700; font-display: swap; }
@font-face { font-family: "Share Tech Mono"; src: url("font/ShareTechMono-Regular.ttf") format("truetype"); font-display: swap; }

:root {
  --bg: #05070d; --panel: #0c1220; --edge: #1e3a5c; --text: #d8f3ff; --dim: #5f7f99;
  --accent: #00e5ff; --accent2: #ff2bd6; --ok: #39ff88; --warn: #ffc400; --danger: #ff3355;
  --display: "Orbitron", "Chakra Petch", sans-serif;
  --label: "Chakra Petch", "Orbitron", sans-serif;
  --mono: "Share Tech Mono", ui-monospace, monospace;
  --rail: 420px;
  color-scheme: dark;
}

* { box-sizing: border-box; }
html, body { margin: 0; min-height: 100%; }
body {
  background: var(--bg);
  color: var(--text);
  font: 500 15px/1.35 var(--label);
  -webkit-font-smoothing: antialiased;
  -webkit-tap-highlight-color: transparent;
  overflow-x: hidden;
}
[hidden] { display: none !important; }
button, input { font: inherit; color: inherit; }
code, kbd, .mono { font-family: var(--mono); }
img { display: block; }

/* ── Backdrop: the hero shot's desk lights, blurred; a grid floor; a vignette ── */
.backdrop { position: fixed; inset: 0; z-index: -1; pointer-events: none; background: var(--bg) url("img/backdrop.jpg") center / cover no-repeat; }
.backdrop .tint { position: absolute; inset: 0; background: var(--accent); mix-blend-mode: color; opacity: 0; transition: opacity .6s; }
body.tinted .backdrop .tint { opacity: .85; }
.backdrop .grid {
  position: absolute; inset: 0; opacity: .5;
  background:
    linear-gradient(to right, color-mix(in srgb, var(--accent) 7%, transparent) 1px, transparent 1px) 0 0 / 48px 48px,
    linear-gradient(to bottom, color-mix(in srgb, var(--accent) 7%, transparent) 1px, transparent 1px) 0 0 / 48px 48px;
  mask-image: linear-gradient(to bottom, transparent 30%, #000 100%);
  -webkit-mask-image: linear-gradient(to bottom, transparent 30%, #000 100%);
}
.backdrop .vignette { position: absolute; inset: 0; background: radial-gradient(ellipse at 40% 35%, transparent 30%, rgba(0,0,0,.72) 100%); }

/* ── Painted chrome ── */
.panel {
  border-style: solid; border-width: 18px;
  border-image: var(--a-panel) 40 fill / 18px stretch;
  padding: 2px 4px 6px;
  min-width: 0;
}
.panel.alert { border-image-source: var(--a-panel-alert); }
.panel-title {
  display: flex; align-items: center; gap: 8px; margin: -6px 0 10px;
  font: 700 13px/1 var(--display); letter-spacing: .16em; color: var(--accent);
  text-shadow: 0 0 12px color-mix(in srgb, var(--accent) 55%, transparent);
}
.panel-title img { width: 20px; height: 20px; }
.sheet { border-style: solid; border-width: 28px; border-image: var(--a-sheet) 40 fill / 28px stretch; }
.btn {
  display: inline-flex; align-items: center; justify-content: center; gap: 6px;
  min-height: 44px; padding: 0 6px; cursor: pointer; user-select: none;
  border-style: solid; border-width: 13px 15px; background: none;
  border-image: var(--a-btn) 30 fill / 13px 15px stretch;
  font: 700 13px/1 var(--display); letter-spacing: .12em; color: var(--accent);
  text-shadow: 0 0 10px color-mix(in srgb, var(--accent) 60%, transparent);
  white-space: nowrap;
}
.btn:hover { filter: brightness(1.18); }
.btn:active, .btn.on { border-image-source: var(--a-btn-on); color: #fff; }
.btn.warn { border-image-source: var(--a-btn-warn); color: var(--warn); text-shadow: 0 0 10px color-mix(in srgb, var(--warn) 60%, transparent); }
.btn.danger { border-image-source: var(--a-btn-danger); color: var(--danger); text-shadow: 0 0 10px color-mix(in srgb, var(--danger) 60%, transparent); }
.btn.ok { border-image-source: var(--a-btn-ok); color: var(--ok); }
.btn.small { min-height: 34px; border-width: 9px 11px; border-image-width: 9px 11px; font-size: 11px; padding: 0 3px; }
.btn.wide { width: 100%; }
.btn:disabled { opacity: .35; cursor: default; filter: grayscale(.6); }
.btn:focus-visible, .tab:focus-visible, .iconbtn:focus-visible { outline: 1px dashed var(--accent); outline-offset: 3px; }
.chip {
  display: inline-flex; align-items: center; gap: 4px; height: 20px; padding: 0 2px;
  border-style: solid; border-width: 4px 5px; border-image: var(--a-chip) 8 fill / 4px 5px stretch;
  font: 700 10px/1 var(--display); letter-spacing: .1em; color: var(--bg); white-space: nowrap;
}
/* The chip is a lit tag, as on the boards: dark text on the light. */
.chip.warn { border-image-source: var(--a-chip-warn); }
.chip.ok { border-image-source: var(--a-chip-ok); }
.chip.danger { border-image-source: var(--a-chip-danger); }
.chip.dim { border-image-source: var(--a-chip-dim); }
.chip.accent2 { border-image-source: var(--a-chip-accent2); }
.tabs { display: flex; gap: 2px; }
.tab {
  min-height: 34px; padding: 0 4px; cursor: pointer; background: none;
  border-style: solid; border-width: 8px 9px; border-image: var(--a-tab) 20 fill / 8px 9px stretch;
  font: 700 11px/1 var(--display); letter-spacing: .12em; color: var(--dim); white-space: nowrap;
}
.tab:hover { color: var(--text); }
.tab.on { border-image-source: var(--a-tab-on); color: var(--accent); text-shadow: 0 0 10px color-mix(in srgb, var(--accent) 60%, transparent); }
.row {
  display: grid; grid-template-columns: auto minmax(0, 1fr) auto; align-items: center; gap: 10px;
  min-height: 56px; padding: 0 2px; margin-bottom: 6px;
  border-style: solid; border-width: 10px 11px; border-image: var(--a-row) 22 fill / 10px 11px stretch;
}
.row.warn { border-image-source: var(--a-row-warn); }
.row.clickable { cursor: pointer; }
.row.clickable:hover { filter: brightness(1.2); }
.toast {
  display: flex; align-items: center; gap: 12px; min-height: 44px;
  border-style: solid; border-width: 12px 18px 12px 36px; border-image: var(--a-toast) 36 72 fill / 12px 18px 12px 36px stretch;
  font: 700 12px/1.2 var(--display); letter-spacing: .12em; color: var(--accent);
}
.toast img { width: 20px; height: 20px; margin-left: -26px; }
.iconbtn { width: 44px; height: 44px; display: grid; place-items: center; background: none; border: 0; cursor: pointer; opacity: .8; }
.iconbtn:hover { opacity: 1; filter: drop-shadow(0 0 6px var(--accent)); }
.iconbtn img { width: 24px; height: 24px; }

/* ── Header ── */
.app { min-height: 100vh; display: flex; flex-direction: column; }
.top {
  position: sticky; top: 0; z-index: 5;
  display: flex; align-items: center; gap: 18px; flex-wrap: wrap;
  padding: 0 8px; min-height: 64px; margin: 8px 10px 0;
  border-style: solid; border-width: 11px 14px; border-image: var(--a-header) 22 28 fill / 11px 14px stretch;
  backdrop-filter: blur(10px); -webkit-backdrop-filter: blur(10px);
}
.brand { display: flex; align-items: center; gap: 10px; }
.wordmark { height: 30px; width: auto; filter: drop-shadow(0 0 10px color-mix(in srgb, var(--accent) 45%, transparent)); }
.brand-tag { font: 700 12px/1 var(--display); letter-spacing: .5em; color: var(--accent2); text-shadow: 0 0 10px var(--accent2); padding-top: 3px; }
.readouts { display: flex; gap: 22px; flex: 1; justify-content: center; flex-wrap: wrap; }
.stat { display: flex; flex-direction: column; align-items: flex-start; min-width: 58px; }
.stat .k { font: 700 9px/1 var(--display); letter-spacing: .18em; color: var(--dim); }
.stat .v { font: 700 22px/1.1 var(--display); color: var(--accent); text-shadow: 0 0 14px color-mix(in srgb, var(--accent) 60%, transparent); }
.stat.warn .v { color: var(--warn); text-shadow: 0 0 16px var(--warn); }
.stat.warn.hot .v { animation: pulse 1.1s ease-in-out infinite; }
.stat.ok .v { color: var(--ok); }
.stat.accent2 .v { color: var(--accent2); text-shadow: 0 0 14px color-mix(in srgb, var(--accent2) 60%, transparent); }
.stat.clickable { cursor: pointer; }
@keyframes pulse { 50% { opacity: .45; } }
.top-actions { display: flex; align-items: center; gap: 12px; }
.link { display: flex; align-items: center; gap: 6px; font: 700 10px/1 var(--display); letter-spacing: .16em; color: var(--dim); min-width: 92px; }
.led { width: 9px; height: 9px; border-radius: 50%; background: var(--dim); box-shadow: 0 0 0 1px rgba(0,0,0,.6) inset; flex: none; }
.led.live { background: var(--ok); box-shadow: 0 0 8px var(--ok); }
.led.warn { background: var(--warn); box-shadow: 0 0 8px var(--warn); animation: pulse 1s infinite; }
.led.bad { background: var(--danger); box-shadow: 0 0 8px var(--danger); }

/* ── Layout ── */
.layout { flex: 1; display: grid; grid-template-columns: minmax(0, 1fr) var(--rail); gap: 22px; padding: 22px; align-items: start; }
.rail { display: flex; flex-direction: column; gap: 14px; min-width: 0; position: sticky; top: 92px; max-height: calc(100vh - 110px); overflow-y: auto; scrollbar-width: thin; scrollbar-color: var(--edge) transparent; padding-right: 2px; }
.stage { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 460px), 1fr)); gap: 34px 30px; align-items: start; justify-items: center; padding-top: 6px; min-width: 0; }
.hints { display: flex; flex-wrap: wrap; gap: 6px 22px; justify-content: center; padding: 10px 22px 18px; font: 700 9px/1 var(--display); letter-spacing: .16em; color: var(--dim); }
kbd { display: inline-block; min-width: 16px; padding: 2px 4px; margin: 0 1px; border: 1px solid var(--edge); border-radius: 3px; color: var(--text); font-size: 10px; text-align: center; }

/* ── Board units: the stars ── */
.unit { width: 100%; max-width: 640px; display: flex; flex-direction: column; gap: 10px; position: relative; }
.unit-head { display: flex; align-items: center; gap: 8px; min-height: 34px; padding: 0 4px; }
.unit-name {
  border-style: solid; border-width: 8px 12px; border-image: var(--a-tab) 20 fill / 8px 12px stretch;
  font: 700 14px/1 var(--display); letter-spacing: .14em; color: var(--text); padding: 2px 2px; cursor: pointer; background: none;
  max-width: 50%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
}
.unit.selected .unit-name { border-image-source: var(--a-tab-on); color: var(--accent); text-shadow: 0 0 10px var(--accent); }
.unit-head .spacer { flex: 1; }
.unit-head .meta { font: 12px/1 var(--mono); color: var(--dim); white-space: nowrap; }
.device { position: relative; width: 100%; aspect-ratio: 957 / 569; -webkit-box-reflect: below 6px linear-gradient(transparent 82%, rgba(255,255,255,.13)); }
.device .ambient { position: absolute; left: 4%; top: 6%; width: 92%; height: 88%; filter: blur(46px) saturate(1.6); opacity: .55; transform: scale(1.18); pointer-events: none; z-index: 0; }
.unit.selected .device .ambient { opacity: .8; }
.screen {
  position: absolute; z-index: 1; left: 17.868%; top: 7.733%; width: 66.876%; height: 84.359%;
  background: #000; overflow: hidden; touch-action: none; user-select: none; -webkit-user-select: none; cursor: crosshair;
}
.screen canvas { position: absolute; inset: 0; width: 100%; height: 100%; transition: filter .25s; }
.screen .glass { position: absolute; inset: 0; pointer-events: none; background: linear-gradient(152deg, rgba(255,255,255,.075) 0%, rgba(255,255,255,.02) 34%, transparent 35%); }
.screen .veil {
  position: absolute; inset: 0; display: grid; place-items: center; pointer-events: none;
  font: 700 14px/1.3 var(--display); letter-spacing: .3em; color: var(--dim); text-align: center;
  background: repeating-linear-gradient(0deg, rgba(0,0,0,.55) 0 2px, rgba(0,0,0,.35) 2px 4px);
}
.device .bezel { position: absolute; inset: 0; width: 100%; height: 100%; z-index: 2; pointer-events: none; filter: drop-shadow(0 18px 26px rgba(0,0,0,.65)); }
.unit.selected .device .bezel { filter: drop-shadow(0 18px 26px rgba(0,0,0,.65)) drop-shadow(0 0 1px color-mix(in srgb, var(--accent) 80%, transparent)); }
.touchdot {
  position: absolute; width: 34px; height: 34px; margin: -17px 0 0 -17px; border-radius: 50%; pointer-events: none; z-index: 3;
  border: 2px solid var(--accent); box-shadow: 0 0 14px var(--accent), inset 0 0 10px color-mix(in srgb, var(--accent) 60%, transparent);
  opacity: 0; transform: scale(.6);
}
.touchdot.down { opacity: .9; transform: scale(1); transition: transform .08s, opacity .08s; }
.touchdot.down.hold { animation: hold var(--hold, .55s) linear forwards; }
@keyframes hold { to { transform: scale(1.7); border-color: var(--accent2); box-shadow: 0 0 22px var(--accent2); } }
.attn { cursor: pointer; }
.attn.hot { animation: pulse 1.1s ease-in-out infinite; }

.pagebar { display: flex; gap: 2px; overflow-x: auto; scrollbar-width: none; padding: 2px 4px; margin-top: 14px; }
.pagebar::-webkit-scrollbar { display: none; }
.pagebar .tab { flex: none; }
.unit-controls { display: grid; grid-template-columns: 1fr 1.4fr 1fr 1.4fr; gap: 8px; padding: 0 4px; }

.add-unit {
  width: 100%; max-width: 340px; aspect-ratio: 957 / 569; position: relative; cursor: pointer; background: none; border: 0; padding: 0;
  display: grid; place-items: center; align-self: center;
}
.add-unit img { position: absolute; inset: 0; width: 100%; height: 100%; opacity: .16; filter: grayscale(1) brightness(1.4); transition: opacity .2s; }
.add-unit:hover img { opacity: .3; }
.add-unit span { position: relative; font: 700 15px/1.4 var(--display); letter-spacing: .3em; color: var(--accent); text-shadow: 0 0 12px var(--accent); }
.add-unit small { display: block; font: 12px var(--mono); letter-spacing: 0; color: var(--dim); text-shadow: none; }

/* ── Agents ── */
.agent-stats { display: grid; grid-template-columns: repeat(4, 1fr); gap: 6px; margin-bottom: 12px; }
.agent-stats .stat { align-items: center; }
.needs { margin-bottom: 10px; max-width: 100%; min-width: 0; }
.needs .clip { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.session .avatar { width: 40px; height: 40px; border-radius: 50%; }
.session .t { font: 700 14px/1.2 var(--label); color: var(--text); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.session .s { font: 12px/1.3 var(--mono); color: var(--dim); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.session .a { font: 12px/1.3 var(--mono); color: color-mix(in srgb, var(--text) 75%, var(--dim)); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.session .w { font: 12px/1.3 var(--mono); color: var(--warn); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.session .end { display: flex; flex-direction: column; align-items: flex-end; gap: 6px; }
.session .cost { font: 700 13px/1 var(--display); color: var(--text); }
.hosts { display: flex; flex-wrap: wrap; gap: 6px 14px; margin-top: 8px; font: 12px/1 var(--mono); color: var(--dim); }
.hosts span { display: inline-flex; align-items: center; gap: 6px; }
.empty { font: 13px/1.5 var(--mono); color: var(--dim); padding: 6px 2px 10px; }

/* ── Setup ── */
.field-label { display: block; font: 700 10px/1 var(--display); letter-spacing: .18em; color: var(--dim); margin: 14px 0 6px; }
.field {
  width: 100%; min-height: 40px; padding: 4px 6px; color: var(--text); background: transparent; outline: none;
  border-style: solid; border-width: 8px 10px; border-image: var(--a-row) 22 fill / 8px 10px stretch;
}
.field:focus { border-image-source: var(--a-row-hi); }
.toggles { display: grid; grid-template-columns: repeat(3, 1fr); gap: 6px; }
.slider { display: grid; grid-template-columns: minmax(0, 1fr) 48px; gap: 10px; align-items: center; }
.slider output { font: 700 13px/1 var(--display); color: var(--accent); text-align: right; }
input[type=range] { -webkit-appearance: none; appearance: none; width: 100%; height: 28px; background: transparent; cursor: pointer; }
input[type=range]::-webkit-slider-runnable-track { height: 14px; border-style: solid; border-width: 6px; border-image: var(--a-track) 16 fill / 6px stretch; }
input[type=range]::-moz-range-track { height: 14px; border-style: solid; border-width: 6px; border-image: var(--a-track) 16 fill / 6px stretch; }
input[type=range]::-webkit-slider-thumb { -webkit-appearance: none; width: 14px; height: 26px; margin-top: -12px; background: var(--accent); box-shadow: 0 0 12px var(--accent); clip-path: polygon(30% 0, 70% 0, 100% 20%, 100% 80%, 70% 100%, 30% 100%, 0 80%, 0 20%); }
input[type=range]::-moz-range-thumb { width: 14px; height: 26px; border: 0; border-radius: 2px; background: var(--accent); box-shadow: 0 0 12px var(--accent); }
.pagelist { list-style: none; margin: 0; padding: 0; }
.pagelist li { grid-template-columns: auto minmax(0, 1fr) auto auto; min-height: 44px; margin-bottom: 4px; touch-action: none; }
.pagelist li.dragging { opacity: .85; filter: brightness(1.35); position: relative; z-index: 2; }
.pagelist li.current .pn { color: var(--accent); }
.grip { cursor: grab; font: 16px/1 var(--mono); color: var(--dim); padding: 4px 2px; letter-spacing: -2px; user-select: none; touch-action: none; }
.pn { font: 700 13px/1.2 var(--label); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.pn small { display: block; font: 11px/1.3 var(--mono); color: var(--dim); overflow: hidden; text-overflow: ellipsis; }
.x { background: none; border: 0; color: var(--dim); cursor: pointer; font: 18px/1 var(--mono); width: 32px; height: 32px; }
.x:hover { color: var(--danger); }
.addlist { display: flex; flex-wrap: wrap; gap: 4px; }
.addlist .chip { cursor: pointer; height: 30px; font-size: 10px; background: none; }
.addlist .chip:hover { filter: brightness(1.3); }
.kv { display: grid; grid-template-columns: auto minmax(0, 1fr); gap: 4px 12px; font: 12px/1.35 var(--mono); color: var(--dim); margin-top: 4px; }
.kv b { font-weight: normal; color: var(--text); overflow-wrap: anywhere; }
.actions { display: flex; gap: 8px; margin-top: 14px; flex-wrap: wrap; }
.actions .btn { flex: 1; }

/* ── Widgets and system ── */
.widget .t { font: 700 14px/1.2 var(--label); }
.widget .s { font: 11px/1.3 var(--mono); color: var(--dim); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.stderr { margin: -2px 0 8px; padding: 6px 10px; font: 11px/1.4 var(--mono); color: var(--danger); white-space: pre-wrap; overflow-wrap: anywhere; border-left: 2px solid var(--danger); background: color-mix(in srgb, var(--danger) 7%, transparent); }
.port { font: 12px/1.4 var(--mono); display: flex; justify-content: space-between; gap: 10px; padding: 4px 0; border-bottom: 1px solid color-mix(in srgb, var(--edge) 50%, transparent); }
.port span:first-child { color: var(--text); overflow-wrap: anywhere; }

/* ── Gate, toasts ── */
.gate { position: fixed; inset: 0; display: grid; place-items: center; padding: 16px; }
.gate-sheet { width: min(480px, 100%); display: flex; flex-direction: column; align-items: stretch; padding: 4px 6px; }
.gate-emblem { width: 84px; height: 84px; align-self: center; filter: drop-shadow(0 0 16px var(--accent)); margin-top: -4px; }
.gate-wordmark { width: 220px; align-self: center; margin: 6px 0 2px; }
.gate-title { text-align: center; font: 700 12px/1 var(--display); letter-spacing: .5em; color: var(--accent2); margin-bottom: 12px; }
.gate-text, .gate-hint { font: 13px/1.5 var(--mono); color: var(--dim); margin: 6px 0; }
.gate-text code, .gate-hint code { color: var(--text); }
.gate .btn { margin-top: 16px; }
.gate-error { margin-top: 10px; font: 700 11px/1.3 var(--display); letter-spacing: .14em; color: var(--danger); }
.lost { position: fixed; inset: 0; z-index: 20; display: grid; place-items: center; background: rgba(0,0,0,.5); backdrop-filter: grayscale(.8); -webkit-backdrop-filter: grayscale(.8); }
.lost-toast { color: var(--warn); animation: pulse 1.4s infinite; padding-right: 4px; }
.note { position: fixed; z-index: 30; left: 50%; bottom: 26px; transform: translateX(-50%); max-width: calc(100vw - 32px); }
.note.bad { color: var(--danger); }

/* ── Phones and narrow windows ── */
@media (max-width: 1180px) {
  .layout { grid-template-columns: minmax(0, 1fr); }
  .rail { position: static; max-height: none; overflow: visible; display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 380px), 1fr)); align-items: start; }
}
@media (max-width: 720px) {
  body { font-size: 14px; }
  .top { padding: 0 2px; gap: 4px 8px; min-height: 0; margin: 6px 6px 0; }
  .wordmark { height: 18px; }
  .brand-tag { display: none; }
  .readouts { order: 3; flex-basis: 100%; justify-content: space-between; gap: 4px; padding: 2px 0 4px; }
  .readouts .stat:nth-child(5) { display: none; }
  .stat { min-width: 0; }
  .stat .v { font-size: 18px; }
  .stat .k { font-size: 8px; letter-spacing: .12em; }
  .top-actions { margin-left: auto; gap: 2px; }
  .top-actions .tab { min-height: 30px; font-size: 9px; letter-spacing: .06em; border-width: 7px 7px; border-image-width: 7px 7px; padding: 0 1px; }
  .iconbtn { width: 36px; height: 36px; }
  .link { min-width: 0; }
  #link-text { display: none; }
  .layout { padding: 14px 10px; gap: 18px; }
  .stage { gap: 26px; }
  .unit-controls { grid-template-columns: 1fr 1.3fr 1fr 1.3fr; gap: 4px; }
  .unit-controls .btn { font-size: 11px; letter-spacing: .06em; }
  .unit-head .meta { display: none; }
  .hints { display: none; }
  .tab { font-size: 10px; letter-spacing: .08em; }
}
@media (prefers-reduced-motion: reduce) {
  *, *::before, *::after { animation: none !important; transition: none !important; }
}
"""#
}
