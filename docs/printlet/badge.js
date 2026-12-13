"use strict";

// A 46 mm insert with the same 23 x 4 mm tongue as the robot. Build just
// the boundary. All edges on adjacent cells share the same two endpoints.
const columns = 20, rows = 13;
function badgeSTL(pixels) {
  const faces = [];
  function quad(a, b, c, d) { faces.push([a,b,c], [a,c,d]); }
  function sides(lo, hi, edges) {
    for (const i of edges) {
      const j = (i+1) % 4;
      quad(lo[i], lo[j], hi[j], hi[i]);
    }
  }
  for (let y = -1; y < rows; y++) {
    for (let x = 0; x < columns; x++) {
      const tongue = x >= 5 && x < 15;
      if (y === -1 && !tongue) continue;
      // Integer hundredths of a millimetre until serialization. A 0.5 mm
      // channel separates pixels, including diagonals in checkerboards.
      const l = (x - 10)*230, r = l+230, b = y < 0 ? -300 : y*230, t = (y+1)*230;
      const rect = (z, d = 0) => [[l+d,b+d,z],[r-d,b+d,z],[r-d,t-d,z],[l+d,t-d,z]];
      const floor = rect(0), rim = rect(300);
      quad(...floor.slice().reverse());
      if (y < 0) {
        const top = rect(400);
        const outer = [0];
        if (x === 5) outer.push(3);
        if (x === 14) outer.push(1);
        sides(floor, rim, outer);
        sides(rim, top, [...outer,2]);
        quad(...top);
        continue;
      }
      const outer = [];
      if (y === 0 && !tongue) outer.push(0);
      if (x === columns-1) outer.push(1);
      if (y === rows-1) outer.push(2);
      if (x === 0) outer.push(3);
      sides(floor, rim, outer);
      if (pixels[(rows-1-y)*columns+x]) {
        const base = rect(300,25), top = rect(400,25);
        sides(rim, base, [0,1,2,3]);
        sides(base, top, [0,1,2,3]);
        quad(...top);
      } else quad(...rim);
    }
  }
  const bytes = new DataView(new ArrayBuffer(84 + faces.length*50));
  bytes.setUint32(80, faces.length, true);
  let p = 84;
  for (const [a,b,c] of faces) {
    const u = b.map((v,i) => v-a[i]), v = c.map((w,i) => w-a[i]);
    const n = [u[1]*v[2]-u[2]*v[1],u[2]*v[0]-u[0]*v[2],u[0]*v[1]-u[1]*v[0]];
    const length = Math.hypot(...n);
    for (const value of n) { bytes.setFloat32(p, value/length, true); p += 4; }
    for (const point of [a,b,c]) {
      for (const value of point) { bytes.setFloat32(p, value/100, true); p += 4; }
    }
    p += 2;
  }
  return bytes.buffer;
}

function badgeEditor() {
  const grid = document.getElementById("pixels");
  const ctx = grid.getContext("2d");
  const initials = document.getElementById("initials");
  const save = document.getElementById("save-badge");
  const pixels = new Uint8Array(columns * rows);
  let cursor = 0, stroke, previous;
  function paint() {
    ctx.fillStyle = "#0c1722";
    ctx.fillRect(0,0,grid.width,grid.height);
    pixels.forEach((v,i) => {
      const x = (i%columns)*30, y = Math.floor(i/columns)*30;
      ctx.fillStyle = v ? "#ffc047" : "#1d3143";
      ctx.fillRect(x+2,y+2,26,26);
      if (document.activeElement === grid && i === cursor) {
        ctx.strokeStyle = "white";
        ctx.lineWidth = 3;
        ctx.strokeRect(x+2,y+2,26,26);
      }
    });
    save.disabled = !pixels.some(Boolean);
  }
  function stamp() {
    const text = initials.value.toUpperCase().replace(/[^A-Z0-9!?%: ]/g, "").slice(0,3);
    initials.value = text;
    pixels.fill(0);
    for (let i=0; i<text.length; i++) {
      const x = Math.round((columns - text.length*6 + 1)/2) + i*6;
      const glyph = badgeFont["0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ%:!? ".indexOf(text[i])];
      for (let j=0; j<5; j++) for (let k=0; k<7; k++) {
        pixels[(3+k)*columns+x+j] = (glyph[j] >> k) & 1;
      }
    }
    paint();
  }
  initials.addEventListener("input", stamp);
  document.getElementById("clear-badge").onclick = () => { initials.value = ""; stamp(); };
  function position(e) {
    const r = grid.getBoundingClientRect();
    const cell = (v, count) => Math.max(0,Math.min(count-1,Math.floor(count*v)));
    return [cell((e.clientX-r.left)/r.width, columns),cell((e.clientY-r.top)/r.height, rows)];
  }
  grid.onpointerdown = e => {
    if (!e.isPrimary || e.button !== 0) return;
    grid.setPointerCapture(e.pointerId);
    previous = position(e);
    cursor = previous[0]+previous[1]*columns;
    stroke = 1-pixels[cursor];
    pixels[cursor] = stroke;
    paint();
  };
  grid.onpointermove = e => {
    if (!grid.hasPointerCapture(e.pointerId) || !previous) return;
    const [x,y] = position(e), [a,b] = previous;
    const steps = Math.max(Math.abs(x-a), Math.abs(y-b));
    for (let i=1;i<=steps;i++) {
      cursor = Math.round(a+(x-a)*i/steps)+columns*Math.round(b+(y-b)*i/steps);
      pixels[cursor] = stroke;
    }
    previous = [x,y];
    paint();
  };
  grid.onlostpointercapture = () => { previous = null; };
  grid.onfocus = grid.onblur = paint;
  grid.onkeydown = e => {
    if (e.key === " " || e.key === "Enter") pixels[cursor] ^= 1;
    else {
      const step = {ArrowLeft:-1, ArrowRight:1, ArrowUp:-columns, ArrowDown:columns}[e.key];
      if (!step) return;
      cursor = (cursor+step+pixels.length)%pixels.length;
    }
    e.preventDefault();
    paint();
  };
  save.onclick = () => {
    const a = document.createElement("a");
    a.href = URL.createObjectURL(new Blob([badgeSTL(pixels)],{type:"model/stl"}));
    a.download = "Printlet-insert.stl";
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 5000);
  };
  stamp();
}

// The same 5 x 7 alphabet as the firmware labels.
const badgeFont = [
    [62,127,65,127,62],[68,66,127,127,64],[98,115,89,79,70],[34,99,73,127,54],[28,30,17,127,127],
    [39,103,69,125,57],[62,127,73,123,50],[1,113,125,15,3],[54,127,73,127,54],[38,111,73,127,62],
    [126,127,9,127,126],[127,127,73,127,54],[62,127,65,99,34],[127,127,65,127,62],[127,127,73,73,65],
    [127,127,9,9,1],[62,127,65,121,58],[127,127,8,127,127],[0,65,127,65,0],[32,96,65,127,63],
    [127,127,28,54,99],[127,127,64,64,64],[127,6,12,6,127],[127,6,12,24,127],[62,127,65,127,62],
    [127,127,9,15,6],[62,127,81,63,94],[127,127,25,47,70],[38,111,73,123,50],[1,1,127,127,1],
    [63,127,64,127,63],[31,63,96,63,31],[127,48,24,48,127],[99,54,28,54,99],[7,15,120,15,7],
    [97,113,89,79,67],[99,51,24,102,99],[0,54,54,0,0],[0,95,95,0,0],[2,3,89,15,6],[0,0,0,0,0]
];
if (typeof document !== "undefined") badgeEditor();
