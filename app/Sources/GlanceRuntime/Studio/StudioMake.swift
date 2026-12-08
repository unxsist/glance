/// The studio's "Make a page" panel, dropping pictures and videos on a
/// board, and the page bar fix: a script and a stylesheet next to `app.js`
/// and `app.css`, served by `MakeRoutes` at `/studio/extras.js` and
/// `/studio/extras.css`. They talk to the engine over plain HTTP
/// (`/v1/make`, `/v1/image`, `/v1/boards/{id}/video/frame`) with the token
/// the studio keeps; everything from the engine goes on the page as text.
enum StudioMake {
    static let js = #"""
// Glance Studio extras: make a page by describing it; drop a picture or a
// video on a board. Plain HTTP with the studio's token. Text from the
// engine (and from agents) only ever goes in through textContent.
'use strict';

(() => {
  const TOKEN_KEY = 'glance.studio.token';
  const SELECT_KEY = 'glance.studio.board';
  const THEMES = ['neon', 'amber', 'matrix'];
  const EXAMPLES = [
    'My open pull requests and whether their checks pass',
    'Weather here for the next 6 hours',
    'Free space on my disks, biggest first',
    'A calm clock with the date and week number',
  ];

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
    set(k, v) { try { localStorage.setItem(k, v); } catch { /* memory only */ } },
  };
  const token = () => store.get(TOKEN_KEY) || '';
  const themeNow = () => (document.querySelector('#theme-tabs .tab.on') || {}).dataset?.theme || 'neon';
  function glyph(name, tone = 'accent') {
    return h('img', { alt: '', class: 'mk-glyph', src: `asset/${name}.png?theme=${themeNow()}&tone=${tone}&ramp=glyph`, dataset: { asset: name, tone } });
  }
  const clock = (s) => {
    s = Math.max(0, Math.round(s || 0));
    return s < 60 ? s + 's' : Math.floor(s / 60) + 'm' + String(s % 60).padStart(2, '0');
  };
  const money = (v) => v == null ? '' : '$' + (v < 0.01 ? v.toFixed(3) : v.toFixed(2));

  async function api(method, path, body, raw) {
    const headers = { Authorization: 'Bearer ' + token() };
    let payload;
    if (raw) { payload = raw.data; headers['Content-Type'] = raw.type; }
    else if (body !== undefined) { payload = JSON.stringify(body); headers['Content-Type'] = 'application/json'; }
    const r = await fetch(path, { method, headers, body: payload, cache: 'no-store' });
    const type = r.headers.get('content-type') || '';
    const data = type.startsWith('application/json') ? await r.json() : await r.blob();
    if (!r.ok) throw new Error((data && data.error) || ('HTTP ' + r.status));
    return data;
  }
  function note(text, bad) {
    const el = $('#toast');
    if (!el) return;
    el.textContent = text;
    el.classList.toggle('bad', !!bad);
    el.hidden = false;
    clearTimeout(note.t);
    note.t = setTimeout(() => { el.hidden = true; }, 4200);
  }

  // Pictures need the token, so they come in through fetch as blob URLs.
  const pictures = new Map();
  async function picture(img, path) {
    img.dataset.src = path;
    if (pictures.has(path)) { img.src = pictures.get(path); return; }
    try {
      const blob = await api('GET', path);
      const url = URL.createObjectURL(blob);
      pictures.set(path, url);
      if (pictures.size > 60) { const [k, v] = pictures.entries().next().value; URL.revokeObjectURL(v); pictures.delete(k); }
      if (img.dataset.src === path) img.src = url;
    } catch { img.removeAttribute('src'); }
  }

  // ── The panel ──
  const root = $('#make');
  if (!root) return;
  let overview = null;
  let job = null;          // the job shown in the panel
  let showSource = false;
  let source = null;
  let refining = null;     // name of a made page being changed
  let draft = '';
  let busy = false;

  function selectedBoard() {
    const sel = store.get(SELECT_KEY);
    const units = [...document.querySelectorAll('.unit[data-id]')].map((u) => u.dataset.id);
    return units.includes(sel) ? sel : units[0];
  }
  function boardName(id) {
    const u = document.querySelector(`.unit[data-id="${CSS.escape(id || '')}"] .unit-name`);
    return u ? u.textContent : id;
  }

  async function refresh() {
    if (!token()) return;
    try {
      overview = await api('GET', '/v1/make');
      if (!job || job.status === 'working' || !overview.jobs.some((j) => j.id === job.id)) {
        const active = overview.jobs.find((j) => j.status === 'working') || overview.jobs.find((j) => ['ready', 'failed', 'declined'].includes(j.status));
        if (active && (!job || job.id !== active.id)) { job = await api('GET', `/v1/make/jobs/${active.id}`); source = null; }
        if (!active && job && !overview.jobs.some((j) => j.id === job.id)) job = null;
      }
      render();
      if (job && job.status === 'working') follow(job.id);
    } catch (e) {
      root.replaceChildren(h('div', { class: 'empty', text: 'Make a page is not available: ' + e.message }));
    }
  }

  let following = null;
  async function follow(id) {
    if (following === id) return;
    following = id;
    let version = 0;
    while (following === id) {
      try {
        const j = await api('GET', `/v1/make/jobs/${id}?wait=25&since=${version}&lines=8`);
        version = j.version;
        if (!job || job.id === id) { job = j; render(); }
        if (j.status !== 'working') { following = null; refresh(); return; }
      } catch {
        await new Promise((r) => setTimeout(r, 3000));
        if (!document.querySelector('#make')) return;
      }
    }
  }

  async function start(prompt, refine) {
    if (busy) return;
    busy = true;
    try {
      const body = { prompt, origin: 'studio' };
      const agent = $('#mk-agent')?.value;
      const model = $('#mk-model')?.value.trim();
      if (agent && agent !== 'auto') body.agent = agent;
      if (model) body.model = model;
      const board = selectedBoard();
      if (board) body.board = board;
      if (refine) body.refine = refine;
      job = await api('POST', '/v1/make', body);
      draft = ''; refining = null; source = null; showSource = false;
      render();
      follow(job.id);
    } catch (e) {
      note(e.message, true);
    } finally { busy = false; render(); }
  }

  async function act(action, extra) {
    if (!job || busy) return;
    busy = true;
    try {
      const reply = await api('POST', `/v1/make/jobs/${job.id}/${action}`, extra || {});
      if (action === 'discard') { job = null; note('Discarded.'); }
      else { job = reply; }
      if (action === 'approve') note('Installed. It is on the board now.');
      await refresh();
    } catch (e) {
      note(e.message, true);
    } finally { busy = false; render(); }
  }

  function render() {
    if (!overview) return;
    const kids = [];
    if (job && job.status === 'working') kids.push(working(job));
    else if (job && job.status === 'ready') kids.push(ready(job));
    else if (job && (job.status === 'failed' || job.status === 'declined')) kids.push(ended(job));
    else kids.push(form());
    kids.push(made());
    const scroll = root.scrollTop;
    const focused = document.activeElement && root.contains(document.activeElement) ? document.activeElement.id : null;
    const caret = focused && document.activeElement.selectionStart;
    root.replaceChildren(...kids);
    root.scrollTop = scroll;
    if (focused && document.getElementById(focused)) {
      const el = document.getElementById(focused);
      el.focus();
      if (caret != null && el.setSelectionRange) el.setSelectionRange(caret, caret);
    }
  }

  function agentLine() {
    const installed = overview.agents.filter((a) => a.installed);
    if (!installed.length) return 'No coding agent found: install Claude Code or Codex and sign in.';
    const a = overview.agents.find((x) => x.kind === overview.agent);
    const model = overview.settings.model || overview.defaultModel;
    return `Runs ${a ? a.name : 'your agent'}${model ? ' (' + model + ')' : ''} on your account. Usually a few cents.`;
  }

  function form() {
    const installed = overview.agents.filter((a) => a.installed);
    const can = overview.canStart && installed.length > 0;
    const text = h('textarea', {
      id: 'mk-prompt', class: 'field mk-prompt', rows: 3, maxlength: 2000, spellcheck: 'true',
      placeholder: refining ? `What should change on ${refining}? Bigger text, amber tone, also show…` : 'Describe a page in a sentence: what it shows, where the data comes from.',
      oninput: (e) => { draft = e.target.value; },
      onkeydown: (e) => { if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) go(); },
    });
    text.value = draft;
    function go() {
      const p = $('#mk-prompt').value.trim();
      if (!p) { note('Describe the page first.', true); return; }
      start(p, refining);
    }
    const agentSel = h('select', { id: 'mk-agent', class: 'field mk-select', title: 'Which coding agent writes the page' },
      h('option', { value: 'auto', text: 'AUTO' }),
      ...overview.agents.map((a) => h('option', { value: a.kind, disabled: !a.installed, text: a.name.toUpperCase() + (a.installed ? '' : ' (NOT FOUND)') })));
    agentSel.value = overview.settings.agent || 'auto';
    const model = h('input', { id: 'mk-model', class: 'field mono mk-model', placeholder: overview.settings.model || 'model: your default', spellcheck: 'false', autocomplete: 'off' });
    return h('div', { class: 'mk-form' },
      refining ? h('div', { class: 'mk-refining' }, h('span', { text: 'CHANGING ' + refining.toUpperCase() }),
        h('button', { class: 'x', type: 'button', title: 'Make a new page instead', text: '×', onclick: () => { refining = null; render(); } })) : null,
      text,
      refining ? null : h('div', { class: 'addlist mk-examples' }, EXAMPLES.map((ex) =>
        h('button', { class: 'chip dim', type: 'button', text: ex, onclick: () => { draft = ex; render(); $('#mk-prompt').focus(); } }))),
      h('div', { class: 'mk-row' }, agentSel, model),
      h('button', { class: 'btn wide', type: 'button', disabled: !can || busy, onclick: go, text: refining ? 'CHANGE IT' : 'MAKE IT' }),
      h('div', { class: 'mk-fine', text: can ? agentLine() + ` On ${boardName(selectedBoard()) || 'every board'} while it works.`
        : (installed.length ? 'Pages can be made from this computer only (allowRemote is off in make.json).' : agentLine()) }));
  }

  function steps(j) {
    return h('ol', { class: 'mk-steps' }, j.steps.map((s) => h('li', { class: 'mk-step ' + s.state },
      glyph(s.state === 'done' ? 'icon-done-16' : s.state === 'active' ? 'icon-running-16' : s.state === 'failed' ? 'icon-failed-16' : 'icon-idle-16',
        s.state === 'done' ? 'ok' : s.state === 'failed' ? 'danger' : s.state === 'active' ? 'accent' : 'dim'),
      h('span', { text: s.label.toUpperCase() }), s.detail ? h('small', { text: s.detail }) : null)));
  }

  function working(j) {
    const img = h('img', { class: 'mk-shot', alt: 'Latest draft' });
    if (j.hasDraft) picture(img, `/v1/make/jobs/${j.id}/picture?theme=${themeNow()}&draft=1&n=${j.drafts}`);
    // CSSOM, not a style attribute: the studio's CSP allows no inline styles.
    const fill = h('div', { class: 'mk-fill' });
    fill.style.width = Math.round(j.progress * 100) + '%';
    return h('div', { class: 'mk-job' },
      h('div', { class: 'mk-ask', text: '“' + j.prompt + '”' }),
      h('div', { class: 'mk-meta' }, h('span', { class: 'chip', text: j.stageLabel.toUpperCase() }),
        h('span', { text: [j.agentName + (j.model ? ' · ' + j.model : ''), clock(j.elapsed), j.attempt > 1 ? `TRY ${j.attempt}/${j.maxAttempts}` : '', money(j.costUSD)].filter(Boolean).join(' · ') })),
      h('div', { class: 'mk-bar' }, fill),
      h('div', { class: 'mk-split' }, steps(j), h('div', { class: 'mk-shotbox' }, j.hasDraft ? img : h('div', { class: 'mk-noshot', text: 'NO DRAFT YET' }))),
      h('ul', { class: 'mk-log' }, j.activity.slice(-6).map((a) => h('li', { class: a.kind, text: a.text }))),
      h('div', { class: 'actions' }, h('button', { class: 'btn danger', type: 'button', onclick: () => act('cancel'), text: 'CANCEL' })));
  }

  function shots(j, draftOnly) {
    return h('div', { class: 'mk-shots' }, THEMES.map((t) => {
      const img = h('img', { class: 'mk-shot', alt: t + ' theme' });
      picture(img, `/v1/make/jobs/${j.id}/picture?theme=${t}${draftOnly ? '&draft=1' : ''}&v=${j.version}`);
      return h('figure', {}, img, h('figcaption', { text: t.toUpperCase() }));
    }));
  }

  function ready(j) {
    const trust = j.trust || { summary: [], needsCare: false };
    const warnings = ((j.check && j.check.problems) || []).filter((p) => p.severity !== 'note');
    const risks = h('input', { type: 'checkbox', id: 'mk-risks' });
    const sourceBox = h('pre', { class: 'mk-source', hidden: !showSource });
    if (showSource) {
      if (source && source.id === j.id) sourceBox.textContent = source.text;
      else api('GET', `/v1/make/jobs/${j.id}/source`).then((s) => { source = { id: j.id, text: s.text }; render(); }).catch((e) => note(e.message, true));
    }
    return h('div', { class: 'mk-job' },
      h('div', { class: 'mk-title' }, h('b', { text: ((j.manifest && j.manifest.title) || j.name || 'New page').toUpperCase() }),
        h('span', { text: [j.name ? 'widget:' + j.name : '', clock(j.elapsed), money(j.costUSD)].filter(Boolean).join(' · ') })),
      shots(j),
      j.manifest && j.manifest.summary ? h('p', { class: 'mk-summary', text: j.manifest.summary }) : null,
      h('div', { class: 'mk-ask', text: '“' + j.prompt + '”' }),
      h('ul', { class: 'mk-trust' + (trust.needsCare ? ' care' : '') }, trust.summary.map((line) => h('li', { class: line.startsWith('CAREFUL') ? 'warn' : '', text: line }))),
      warnings.length ? h('ul', { class: 'mk-warnings' }, warnings.map((p) => h('li', { text: p.message }))) : null,
      h('button', { class: 'btn small wide', type: 'button', onclick: () => { showSource = !showSource; render(); }, text: showSource ? 'HIDE THE CODE' : 'READ THE CODE (' + (trust.lines || '?') + ' LINES)' }),
      sourceBox,
      trust.needsCare ? h('label', { class: 'mk-risk', for: 'mk-risks' }, risks, h('span', { text: 'I have read the code and accept what it does.' })) : null,
      h('div', { class: 'actions' },
        h('button', { class: 'btn ok', type: 'button', disabled: busy, text: 'INSTALL', onclick: () => {
          if (trust.needsCare && !$('#mk-risks').checked) { note('This page does something that needs care. Read the code, then tick the box.', true); return; }
          act('approve', { acceptRisks: trust.needsCare, sha256: trust.sha256, by: 'studio' });
        } }),
        h('button', { class: 'btn', type: 'button', disabled: busy, text: 'DISCARD', onclick: () => act('discard') })),
      h('div', { class: 'mk-fine', text: 'Installing puts it in your widget folder as an ordinary script; it runs as you, like your other widgets.' }));
  }

  function ended(j) {
    const declined = j.status === 'declined';
    const problems = ((j.check && j.check.problems) || []).filter((p) => p.severity === 'error');
    return h('div', { class: 'mk-job' },
      h('div', { class: 'mk-title ' + (declined ? 'warn' : 'danger') }, h('b', { text: declined ? 'CANNOT BE DONE HERE' : 'COULD NOT MAKE IT' }),
        h('span', { text: [clock(j.elapsed), money(j.costUSD)].filter(Boolean).join(' · ') })),
      h('div', { class: 'mk-ask', text: '“' + j.prompt + '”' }),
      h('p', { class: 'mk-why', text: j.message || '' }),
      problems.length ? h('ul', { class: 'mk-warnings' }, problems.map((p) => h('li', { text: p.message }))) : null,
      j.hasDraft ? shots(j, true) : null,
      h('div', { class: 'actions' },
        h('button', { class: 'btn', type: 'button', text: 'TRY AGAIN', onclick: async () => { const p = j.prompt; await act('discard'); draft = p; render(); } }),
        h('button', { class: 'btn', type: 'button', text: 'DISMISS', onclick: () => act('discard') })));
  }

  function made() {
    const list = overview.widgets || [];
    if (!list.length) return h('div', { class: 'mk-made-empty', text: 'Pages you make land in your widget folder, with what you asked for, so you can change them later.' });
    return h('div', { class: 'mk-made' }, h('div', { class: 'field-label', text: 'MADE PAGES' }), list.slice(0, 8).map((w) => {
      const img = h('img', { class: 'mk-thumb', alt: '' });
      picture(img, `/v1/make/widgets/${encodeURIComponent(w.name)}/picture?u=${w.updated}`);
      const asks = w.requests || [];
      return h('div', { class: 'row mk-made-row' }, img,
        h('div', { class: 'mk-made-text' }, h('div', { class: 't', text: (w.title || w.name).toUpperCase() }),
          h('div', { class: 's', text: '“' + (asks[asks.length - 1] || '') + '”' + (asks.length > 1 ? ` · ${asks.length - 1} change${asks.length > 2 ? 's' : ''}` : '') })),
        h('button', { class: 'btn small', type: 'button', text: 'CHANGE', disabled: !!(job && job.status === 'working'),
          onclick: () => { refining = w.name; draft = ''; job = null; render(); $('#mk-prompt')?.focus(); } }));
    }));
  }

  refresh();
  // Boards arrive over app.js's socket a moment later; name the right one.
  setTimeout(render, 2500);
  setInterval(() => { if (!following) refresh(); }, 15000);
  // The board selection lives in app.js; follow it for the "on board" line.
  document.addEventListener('click', (e) => { if (e.target.closest && e.target.closest('.unit-name')) setTimeout(render, 50); });

  // ── Drop a picture or a video on a board ──
  const W = 320, H = 240;
  let player = null;

  function unitAt(el) { return el && el.closest ? el.closest('.unit[data-id]') : null; }
  function mediaFile(dt) {
    for (const f of dt.files || []) if (/^(image|video)\//.test(f.type)) return f;
    return null;
  }
  document.addEventListener('dragover', (e) => {
    const u = unitAt(e.target);
    if (!u || ![...(e.dataTransfer.types || [])].includes('Files')) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = 'copy';
    for (const x of document.querySelectorAll('.unit.mk-drop')) if (x !== u) x.classList.remove('mk-drop');
    u.classList.add('mk-drop');
  });
  document.addEventListener('dragleave', (e) => {
    const u = unitAt(e.target);
    if (u && !u.contains(e.relatedTarget)) u.classList.remove('mk-drop');
  });
  document.addEventListener('drop', async (e) => {
    const u = unitAt(e.target);
    for (const x of document.querySelectorAll('.unit.mk-drop')) x.classList.remove('mk-drop');
    if (!u) return;
    e.preventDefault();
    const file = mediaFile(e.dataTransfer);
    if (!file) { note('Drop a picture or a video file.', true); return; }
    try {
      if (file.type.startsWith('image/')) await showPicture(u.dataset.id, file);
      else await playVideo(u, file);
    } catch (err) { note(err.message, true); }
  });

  // Fills the screen (cropping the longer side), like the media page's fill.
  function cover(ctx, source, sw, sh) {
    const scale = Math.max(W / sw, H / sh);
    const dw = sw * scale, dh = sh * scale;
    ctx.fillStyle = '#000';
    ctx.fillRect(0, 0, W, H);
    ctx.drawImage(source, (W - dw) / 2, (H - dh) / 2, dw, dh);
  }

  async function showPicture(board, file) {
    const bitmap = await createImageBitmap(file);
    const canvas = h('canvas', { width: W, height: H });
    cover(canvas.getContext('2d'), bitmap, bitmap.width, bitmap.height);
    const blob = await new Promise((r) => canvas.toBlob(r, 'image/png'));
    await api('POST', `/v1/image?board=${encodeURIComponent(board)}&target=canvas&fit=contain&focus=1`, undefined, { data: blob, type: 'image/png' });
    note('Showing ' + file.name + ' on ' + boardName(board) + ' (the canvas page).');
  }

  async function playVideo(unit, file) {
    if (player) player.stop();
    const board = unit.dataset.id;
    const url = URL.createObjectURL(file);
    const video = h('video', { muted: true, playsinline: true, preload: 'auto' });
    video.muted = true;
    video.src = url;
    await new Promise((ok, bad) => { video.onloadeddata = ok; video.onerror = () => bad(new Error('This browser cannot play ' + file.name)); });
    const canvas = h('canvas', { width: W, height: H });
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    const bar = h('div', { class: 'mk-player' }, glyph('icon-play-16'), h('span', { text: file.name }),
      h('span', { class: 'mk-player-fps', text: '' }),
      h('button', { class: 'x', type: 'button', title: 'Stop', text: '×', onclick: () => p.stop() }));
    unit.append(bar);
    let stopped = false, first = true, linkFPS = null, sent = 0, started = performance.now();
    const p = {
      stop() {
        if (stopped) return;
        stopped = true;
        video.pause();
        URL.revokeObjectURL(url);
        bar.remove();
        api('DELETE', `/v1/boards/${encodeURIComponent(board)}/video`).catch(() => {});
        if (player === p) player = null;
      },
    };
    player = p;
    await video.play();
    note('Playing ' + file.name + ' on ' + boardName(board) + '. Swipe away on the board or press × to stop.');
    // One frame at a time: the next goes when the engine has taken the last
    // and the link can carry it (linkFPS), so nothing piles up.
    while (!stopped && !video.ended) {
      const t0 = performance.now();
      cover(ctx, video, video.videoWidth, video.videoHeight);
      const rgba = ctx.getImageData(0, 0, W, H).data;
      let reply;
      try {
        reply = await api('POST', `/v1/boards/${encodeURIComponent(board)}/video/frame?w=${W}&h=${H}&format=rgba${first ? '&focus=1' : ''}`,
          undefined, { data: rgba, type: 'application/octet-stream' });
      } catch (err) { note(err.message, true); break; }
      first = false;
      sent += 1;
      if (reply.visible === false) { note('The board left the canvas page; video stopped.'); break; }
      linkFPS = reply.linkFPS || linkFPS;
      const fps = sent / ((performance.now() - started) / 1000);
      bar.querySelector('.mk-player-fps').textContent = fps.toFixed(1) + ' FPS';
      const gap = 1000 / Math.min(12, linkFPS || 10) - (performance.now() - t0);
      if (gap > 0) await new Promise((r) => setTimeout(r, gap));
    }
    p.stop();
  }
})();
"""#

    static let css = #"""
/* ── Page bar: wrap instead of clipping at desktop widths ── */
@media (min-width: 721px) {
  .pagebar { flex-wrap: wrap; overflow: visible; row-gap: 4px; }
}
@media (max-width: 720px) {
  .pagebar { mask-image: linear-gradient(90deg, #000 88%, transparent); -webkit-mask-image: linear-gradient(90deg, #000 88%, transparent); }
}

/* ── Make a page ── */
.mk-glyph { width: 16px; height: 16px; flex: none; }
.mk-form { display: flex; flex-direction: column; gap: 8px; }
.mk-prompt { resize: vertical; min-height: 84px; font: 14px/1.4 var(--label); }
.mk-examples .chip { height: auto; min-height: 30px; padding: 4px 8px; text-align: left; letter-spacing: .04em; white-space: normal; line-height: 1.25; }
.mk-row { display: grid; grid-template-columns: 1fr 1fr; gap: 6px; }
.mk-select { appearance: none; -webkit-appearance: none; font: 700 11px/1 var(--display); letter-spacing: .1em; color: var(--accent); cursor: pointer; }
.mk-select option { background: var(--panel); color: var(--text); }
.mk-model { font-size: 13px; }
.mk-fine { font: 11px/1.45 var(--mono); color: var(--dim); }
.mk-refining { display: flex; align-items: center; justify-content: space-between; font: 700 11px/1 var(--display); letter-spacing: .14em; color: var(--accent2); }
.mk-job { display: flex; flex-direction: column; gap: 10px; }
.mk-ask { font: 14px/1.4 var(--label); color: var(--text); overflow-wrap: anywhere; }
.mk-meta { display: flex; align-items: center; gap: 10px; font: 12px/1.3 var(--mono); color: var(--dim); flex-wrap: wrap; }
.mk-meta .chip { height: 26px; font-size: 10px; }
.mk-bar { height: 10px; border: 1px solid var(--edge); background: color-mix(in srgb, var(--panel) 80%, transparent); }
.mk-fill { height: 100%; background: repeating-linear-gradient(90deg, var(--accent) 0 8px, transparent 8px 10px); box-shadow: 0 0 10px var(--accent); transition: width .6s ease; }
.mk-split { display: grid; grid-template-columns: minmax(0, 1fr) 160px; gap: 10px; align-items: start; }
.mk-steps { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; gap: 4px; }
.mk-step { display: grid; grid-template-columns: 16px minmax(0, 1fr); column-gap: 8px; align-items: center; font: 700 11px/1.2 var(--display); letter-spacing: .1em; color: var(--dim); min-height: 22px; }
.mk-step small { grid-column: 2; font: 11px/1.2 var(--mono); letter-spacing: 0; color: var(--dim); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.mk-step.done { color: var(--text); }
.mk-step.active { color: var(--accent); text-shadow: 0 0 10px color-mix(in srgb, var(--accent) 60%, transparent); }
.mk-step.active .mk-glyph { animation: pulse 1.1s ease-in-out infinite; }
.mk-step.failed { color: var(--danger); }
.mk-shotbox { aspect-ratio: 4 / 3; border: 1px solid var(--edge); background: var(--bg); display: grid; place-items: center; }
.mk-shot { width: 100%; height: auto; image-rendering: pixelated; aspect-ratio: 4 / 3; background: var(--bg); }
.mk-noshot { font: 700 9px/1 var(--display); letter-spacing: .16em; color: var(--dim); }
.mk-log { list-style: none; margin: 0; padding: 6px 8px; font: 11px/1.45 var(--mono); color: var(--dim); border-left: 2px solid var(--edge); max-height: 120px; overflow: hidden; }
.mk-log li { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.mk-log li:last-child { color: var(--text); }
.mk-log li.problem { color: var(--warn); }
.mk-log li.check { color: var(--ok); }
.mk-title { display: flex; align-items: baseline; justify-content: space-between; gap: 10px; }
.mk-title b { font: 700 15px/1.2 var(--display); letter-spacing: .1em; color: var(--accent); }
.mk-title.warn b { color: var(--warn); }
.mk-title.danger b { color: var(--danger); }
.mk-title span { font: 12px/1 var(--mono); color: var(--dim); white-space: nowrap; }
.mk-shots { display: grid; grid-template-columns: repeat(3, 1fr); gap: 6px; }
.mk-shots figure { margin: 0; }
.mk-shots figcaption { font: 700 9px/1 var(--display); letter-spacing: .16em; color: var(--dim); margin-top: 4px; text-align: center; }
.mk-shots .mk-shot { border: 1px solid var(--edge); }
.mk-summary { margin: 0; font: 13px/1.4 var(--label); color: var(--text); }
.mk-trust { list-style: none; margin: 0; padding: 8px 10px; font: 700 10px/1.6 var(--display); letter-spacing: .12em; color: var(--accent); border-left: 2px solid var(--accent); background: color-mix(in srgb, var(--accent) 6%, transparent); }
.mk-trust.care { border-left-color: var(--warn); background: color-mix(in srgb, var(--warn) 8%, transparent); }
.mk-trust li.warn { color: var(--warn); }
.mk-warnings { margin: 0; padding: 0 0 0 16px; font: 11px/1.45 var(--mono); color: var(--warn); }
.mk-why { margin: 0; font: 13px/1.45 var(--label); color: var(--text); padding: 8px 10px; border-left: 2px solid var(--danger); background: color-mix(in srgb, var(--danger) 7%, transparent); }
.mk-source { margin: 0; max-height: 320px; overflow: auto; padding: 8px 10px; font: 11px/1.45 var(--mono); color: var(--text); background: var(--bg); border: 1px solid var(--edge); white-space: pre; tab-size: 2; }
.mk-risk { display: flex; gap: 8px; align-items: flex-start; font: 12px/1.4 var(--mono); color: var(--warn); cursor: pointer; }
.mk-made { margin-top: 6px; }
.mk-made-empty { margin-top: 12px; font: 11px/1.45 var(--mono); color: var(--dim); }
.mk-made-row { display: grid; grid-template-columns: 64px minmax(0, 1fr) auto; gap: 10px; align-items: center; margin-bottom: 4px; }
.mk-thumb { width: 64px; height: 48px; image-rendering: pixelated; background: var(--bg); border: 1px solid var(--edge); }
.mk-made-text { min-width: 0; }
.mk-made-text .t { font: 700 13px/1.2 var(--label); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.mk-made-text .s { font: 11px/1.3 var(--mono); color: var(--dim); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }

/* ── Drop a picture or video on a board ── */
.unit.mk-drop .screen { outline: 2px dashed var(--accent); outline-offset: 6px; }
.unit.mk-drop::after {
  content: "DROP TO SHOW ON THIS BOARD"; position: absolute; left: 0; right: 0; top: 46%; text-align: center; z-index: 5; pointer-events: none;
  font: 700 13px/1 var(--display); letter-spacing: .2em; color: var(--accent); text-shadow: 0 0 12px var(--accent), 0 0 3px #000;
}
.mk-player { display: flex; align-items: center; gap: 8px; padding: 4px 8px; font: 12px/1 var(--mono); color: var(--text); border-left: 2px solid var(--accent); background: color-mix(in srgb, var(--accent) 8%, transparent); }
.mk-player span:nth-child(2) { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.mk-player-fps { color: var(--accent); }
"""#
}
