// The three cases you can turn. Each stage is one small WebGL scene: the case's own
// print-file meshes (tools/build_models.py), the board inside, and its screen as a
// surface that gives light and plays real pages (screens.js).
//
// Kept cheap on purpose, so a laptop without a graphics card of its own holds its
// frame rate: 10 to 13 thousand triangles a case, one shadow map, one half-size
// mirror pass for the desk, no post-processing. Glows are a few additive quads.

import * as T from "../vendor/three/three.glance.min.js";
import { ScreenPlayer, calm, W, H } from "./screens.js";

const MODELS = new URL("../models/", import.meta.url);
const DEG = Math.PI / 180;
const AMBER = new T.Color(1.0, 0.56, 0.12);

// Per case: the lamps round it, in the mood of its renders.
const LOOKS = {
  terminal: { key: "#fff1dc", rim: "#58d8ff", warm: "#ff9a4d", floor: "#1a120c" },
  console: { key: "#ffe9cf", rim: "#4fd8ee", warm: "#ff8a3a", floor: "#17100b" },
  radio: { key: "#f4fbff", rim: "#5fe6d8", warm: "#ffb070", floor: "#0b1414" },
};
// Pages on which something waits for you: the light bar turns amber, as `attentionLED` does.
const WAITING = new Set(["agents", "permission"]);

function softTexture(draw, w = 256, h = 256) {
  const c = document.createElement("canvas");
  c.width = w; c.height = h;
  draw(c.getContext("2d"), w, h);
  const t = new T.CanvasTexture(c);
  t.colorSpace = T.SRGBColorSpace;
  return t;
}

// A dark room with three lamps, as a panorama: what the plastic and the glass reflect.
function roomTexture(look) {
  return softTexture((g, w, h) => {
    const sky = g.createLinearGradient(0, 0, 0, h);
    sky.addColorStop(0, "#0e141c"); sky.addColorStop(0.5, "#070a0f"); sky.addColorStop(1, "#020304");
    g.fillStyle = sky; g.fillRect(0, 0, w, h);
    const lamp = (x, y, rx, ry, colour, a) => {
      g.save(); g.translate(x * w, y * h); g.scale(rx * w, ry * h);
      const r = g.createRadialGradient(0, 0, 0, 0, 0, 1);
      r.addColorStop(0, colour); r.addColorStop(0.55, colour); r.addColorStop(1, "rgba(0,0,0,0)");
      g.globalAlpha = a; g.fillStyle = r; g.beginPath(); g.arc(0, 0, 1, 0, 7); g.fill(); g.restore();
    };
    lamp(0.36, 0.2, 0.11, 0.13, look.key, 1);        // the key, up and to the left of the viewer
    lamp(0.62, 0.2, 0.045, 0.11, look.rim, 0.8);      // a strip to the right, kept above the horizon so flat tops stay their own colour
    lamp(0.9, 0.36, 0.07, 0.08, look.warm, 0.7);      // warm, behind
    lamp(0.12, 0.34, 0.05, 0.08, look.rim, 0.45);
  }, 512, 256);
}

const FLOOR_VERT = `
varying vec3 vWorld;
void main() { vec4 w = modelMatrix * vec4(position, 1.0); vWorld = w.xyz; gl_Position = projectionMatrix * viewMatrix * w; }`;
// The desk: the mirrored case, blurred and fading, and the shadow the case throws on it.
// Everything else stays clear, so the painted backdrop of the page shows through.
const FLOOR_FRAG = `
precision highp float;
uniform sampler2D tMirror; uniform sampler2D tShadow;
uniform vec2 uRes; uniform vec4 uShadowBox; uniform vec3 uCentre; uniform float uReach; uniform vec3 uTint; uniform float uOpen;
varying vec3 vWorld;
void main() {
  vec2 uv = gl_FragCoord.xy / uRes;
  vec2 px = 1.0 / uRes;
  float d = distance(vWorld.xz, uCentre.xz) / uReach;
  float fade = 1.0 - smoothstep(0.55, 1.5, d);
  float soft = 1.5 + 5.0 * d;
  vec3 m = texture2D(tMirror, uv, 1.2).rgb * 0.4
         + texture2D(tMirror, uv + px * vec2(soft, 0.0), 2.0).rgb * 0.15
         + texture2D(tMirror, uv - px * vec2(soft, 0.0), 2.0).rgb * 0.15
         + texture2D(tMirror, uv + px * vec2(0.0, soft), 2.0).rgb * 0.15
         + texture2D(tMirror, uv - px * vec2(0.0, soft), 2.0).rgb * 0.15;
  vec3 view = normalize(cameraPosition - vWorld);
  float fres = mix(0.32, 0.85, pow(1.0 - clamp(view.y, 0.0, 1.0), 3.0));
  vec2 suv = (vWorld.xz - uShadowBox.xy) / (uShadowBox.zw - uShadowBox.xy);
  float sh = 0.0;
  if (suv.x > 0.0 && suv.x < 1.0 && suv.y > 0.0 && suv.y < 1.0) sh = texture2D(tShadow, suv).r;
  sh *= mix(1.0, 0.45, uOpen);
  float sheen = 0.2 * fade;
  float a = clamp(sh * 0.92 + sheen, 0.0, 1.0);
  gl_FragColor = vec4(m * fres * fade + uTint * sheen * 0.5, a);
}`;

// `file` names the model: "terminal" for the 2.4" board, "terminal-2.8in" for the 2.8".
export async function mount(stage, { canvas = stage.querySelector("canvas.stage-gl"), file = stage.dataset.case } = {}) {
  const name = file;
  const look = LOOKS[stage.dataset.case] || LOOKS.terminal;
  const ids = stage.dataset.pages.trim().split(/\s+/);

  const renderer = new T.WebGLRenderer({ canvas, antialias: true, alpha: true, powerPreference: "high-performance" });
  renderer.setClearColor(0x000000, 0);
  renderer.outputColorSpace = T.SRGBColorSpace;
  renderer.toneMapping = T.NeutralToneMapping;
  renderer.toneMappingExposure = 1.0;
  renderer.shadowMap.enabled = true;
  renderer.shadowMap.type = T.PCFSoftShadowMap;

  const [facts, gltf, shadowTex] = await Promise.all([
    fetch(new URL(name + ".json", MODELS)).then((r) => r.json()),
    new T.GLTFLoader().setMeshoptDecoder(T.MeshoptDecoder).loadAsync(new URL(name + ".glb", MODELS).href),
    new T.TextureLoader().loadAsync(new URL(name + "-shadow.png", MODELS).href),
  ]);

  const scene = new T.Scene();
  const pmrem = new T.PMREMGenerator(renderer);
  const room = roomTexture(look);
  room.mapping = T.EquirectangularReflectionMapping;
  scene.environment = pmrem.fromEquirectangular(room).texture;
  scene.environmentIntensity = 0.9;
  room.dispose(); pmrem.dispose();

  // Scene millimetres (Z up, viewer on +Y) to this scene's metres (Y up, viewer on +Z).
  const mm = (p) => new T.Vector3(-p[0], p[2], p[1]).multiplyScalar(0.001);
  const lo = facts.bounds.min, hi = facts.bounds.max;
  const centre = mm([(lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2, (lo[2] + hi[2]) / 2]);
  const radius = 0.0005 * Math.hypot(hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]);

  const model = gltf.scene;
  scene.add(model);
  model.updateMatrixWorld(true);

  // ---- the screen: a canvas the pages are drawn on, shown as it is (no tone mapping)
  const pageCanvas = document.createElement("canvas");
  pageCanvas.width = W * 2; pageCanvas.height = H * 2;
  const player = new ScreenPlayer(pageCanvas, ids);
  const pageTex = new T.CanvasTexture(pageCanvas);
  pageTex.colorSpace = T.SRGBColorSpace;
  pageTex.flipY = false;
  pageTex.anisotropy = Math.min(8, renderer.capabilities.getMaxAnisotropy());
  pageTex.generateMipmaps = true;
  pageTex.minFilter = T.LinearMipmapLinearFilter;

  const parts = [];
  let screenMesh = null, barMesh = null, glass = null;
  const barMat = new T.MeshStandardMaterial({ color: 0xcfd8e0, roughness: 0.3, emissive: new T.Color(0, 0, 0), emissiveIntensity: 2.4 });
  model.traverse((o) => {
    if (o.userData && o.userData.kind) parts.push({ node: o, home: o.position.clone(), move: new T.Vector3().fromArray(o.userData.explode || [0, 0, 0]).applyQuaternion(o.quaternion) });
    if (!o.isMesh) return;
    o.castShadow = true; o.receiveShadow = true;
    const m = o.material.name;
    if (m === "screen") {
      screenMesh = o;
      o.material = new T.MeshBasicMaterial({ map: pageTex, toneMapped: false });
      o.castShadow = false; o.receiveShadow = false;
    } else if (m === "lightbar") {
      barMesh = o; o.material = barMat; o.castShadow = false;
    } else if (m === "glass") {
      glass = o; o.material.roughness = 0.12; o.material.envMapIntensity = 1.4;
    } else {
      o.material.envMapIntensity = 1.0;
    }
  });

  // ---- what the screen and the light bar throw around them
  const glowTex = softTexture((g, w, h) => {
    const r = g.createRadialGradient(w / 2, h / 2, 0, w / 2, h / 2, w / 2);
    r.addColorStop(0, "rgba(255,255,255,1)"); r.addColorStop(0.25, "rgba(255,255,255,.5)"); r.addColorStop(1, "rgba(255,255,255,0)");
    g.fillStyle = r; g.fillRect(0, 0, w, h);
  }, 128, 128);
  const haloTex = softTexture((g, w, h) => {
    // the screen's light spilling over its surround: brightest at the glass, gone before the quad ends
    g.filter = "blur(20px)";
    g.fillStyle = "#fff";
    g.fillRect(w * 0.2, h * 0.2, w * 0.6, h * 0.6);
  }, 256, 192);
  const additive = (map, opacity) => new T.MeshBasicMaterial({ map, transparent: true, opacity, blending: T.AdditiveBlending, depthWrite: false, toneMapped: false });
  const board = screenMesh.parent;                               // the board's own axes: +Z out of the screen
  // a mesh's box in its parent's axes (the compressed meshes carry a scale of their own)
  const boxOf = (mesh) => { mesh.geometry.computeBoundingBox(); mesh.updateMatrix(); return mesh.geometry.boundingBox.clone().applyMatrix4(mesh.matrix); };
  const sb = boxOf(screenMesh), sc = sb.getCenter(new T.Vector3()), ss = sb.getSize(new T.Vector3());
  const sheenMat = new T.MeshStandardMaterial({ color: 0x000000, roughness: 0.06, metalness: 0, transparent: true, blending: T.AdditiveBlending, depthWrite: false, envMapIntensity: 0.55 });
  const sheen = new T.Mesh(new T.PlaneGeometry(ss.x, ss.y), sheenMat);
  sheen.position.set(sc.x, sc.y, sc.z + 0.05);
  board.add(sheen);
  const halo = new T.Mesh(new T.PlaneGeometry(ss.x * 1.9, ss.y * 1.9), additive(haloTex, 0.2));
  halo.position.set(sc.x, sc.y, 0.3);
  board.add(halo);
  const screenLight = new T.PointLight(0x66ccff, 0.00018, 0.5, 2);
  screenLight.position.set(sc.x, sc.y, sc.z + 34);
  board.add(screenLight);

  let barLight = null, barHalo = null;
  if (barMesh && facts.led_front === false) {
    // The 2.8" board has its LED on the back: a light pipe carries it out through the back cover,
    // so the glow is behind the case, on the far side of the pipe from the board.
    const bb = boxOf(barMesh), bc = bb.getCenter(new T.Vector3()), bs = bb.getSize(new T.Vector3());
    const toPart = new T.Matrix4().copy(barMesh.parent.matrixWorld).invert().multiply(board.matrixWorld);
    const out = new T.Vector3(0, 0, -1).transformDirection(toPart);
    const reach = (Math.abs(out.x) * bs.x + Math.abs(out.y) * bs.y + Math.abs(out.z) * bs.z) / 2;
    const d = Math.max(bs.x, bs.y, bs.z, 5) * 3.2;
    barHalo = new T.Mesh(new T.PlaneGeometry(d, d), additive(glowTex, 0.7));
    barHalo.quaternion.setFromUnitVectors(new T.Vector3(0, 0, 1), out);
    barHalo.position.copy(bc).addScaledVector(out, reach + 0.6);
    barMesh.parent.add(barHalo);
    barLight = new T.PointLight(0x000000, 0.00003, 0.2, 2);
    barLight.position.copy(bc).addScaledVector(out, reach + 5);
    barMesh.parent.add(barLight);
  } else if (barMesh) {
    const bb = boxOf(barMesh), bc = bb.getCenter(new T.Vector3()), bs = bb.getSize(new T.Vector3());
    barHalo = new T.Mesh(new T.PlaneGeometry(Math.max(bs.x, 5) * 3.4, Math.max(bs.y, 5) * 1.7), additive(glowTex, 0.7));
    barHalo.position.set(bc.x, bc.y, bb.max.z + 0.6);
    barMesh.parent.add(barHalo);
    barLight = new T.PointLight(0x000000, 0.00003, 0.2, 2);
    barLight.position.set(bc.x, bc.y, bb.max.z + 5);
    barMesh.parent.add(barLight);
  }

  // ---- lamps
  const key = new T.DirectionalLight(look.key, 2.6);
  key.position.copy(centre).add(new T.Vector3(-0.32, 0.55, 0.42));
  key.target.position.copy(centre);
  key.castShadow = true;
  key.shadow.mapSize.set(1024, 1024);
  const sbx = radius * 1.35;
  Object.assign(key.shadow.camera, { left: -sbx, right: sbx, top: sbx, bottom: -sbx, near: 0.1, far: 1.6 });
  key.shadow.bias = -0.0006; key.shadow.normalBias = 0.0012; key.shadow.radius = 5;
  scene.add(key, key.target);
  // the rim comes in low from behind, so it catches edges and sides and leaves flat tops their own colour
  const rim = new T.DirectionalLight(look.rim, 2.2);
  rim.position.copy(centre).add(new T.Vector3(0.5, 0.05, -0.45));
  rim.target.position.copy(centre);
  scene.add(rim, rim.target);
  const warm = new T.DirectionalLight(look.warm, 0.9);
  warm.position.copy(centre).add(new T.Vector3(-0.5, 0.12, -0.3));
  warm.target.position.copy(centre);
  scene.add(warm, warm.target);
  const lamps = [key, rim, warm];
  // The lamps and the room turn with the viewer, as if the case stood on a turntable under fixed lights:
  // every side you turn to the front is lit like the front.
  for (const l of lamps) l.userData.off = l.position.clone().sub(centre);
  const UP = new T.Vector3(0, 1, 0);

  // ---- the desk
  const mirror = new T.WebGLRenderTarget(4, 4, { generateMipmaps: true, minFilter: T.LinearMipmapLinearFilter, magFilter: T.LinearFilter, colorSpace: T.NoColorSpace });
  shadowTex.flipY = false;
  shadowTex.colorSpace = T.NoColorSpace;
  const sbox = facts.shadow;                                       // scene mm: x, y -> here: -x, y(=z)
  const floorMat = new T.ShaderMaterial({
    vertexShader: FLOOR_VERT, fragmentShader: FLOOR_FRAG, transparent: true, depthWrite: false, premultipliedAlpha: true,
    uniforms: {
      tMirror: { value: mirror.texture }, tShadow: { value: shadowTex }, uRes: { value: new T.Vector2(4, 4) },
      // the shadow picture: left edge is scene x min -> here +x; top edge is scene y max -> here +z
      uShadowBox: { value: new T.Vector4(-sbox.min[0] * 0.001, sbox.max[1] * 0.001, -sbox.max[0] * 0.001, sbox.min[1] * 0.001) },
      uCentre: { value: new T.Vector3(centre.x, 0, centre.z) }, uReach: { value: radius * 1.5 },
      uTint: { value: new T.Color(look.floor) }, uOpen: { value: 0 },
    },
  });
  const floor = new T.Mesh(new T.PlaneGeometry(radius * 9, radius * 9), floorMat);
  floor.rotation.x = -Math.PI / 2;
  floor.position.set(centre.x, 0, centre.z);
  scene.add(floor);

  // ---- camera: turns round the case; the hero view of the renders is where it rests
  const FOV = 24;
  const camera = new T.PerspectiveCamera(FOV, 4 / 3, 0.02, 6);
  const home = { az: -facts.camera.azimuth * DEG, el: Math.max(10, facts.camera.elevation) * DEG };
  const view = { az: home.az, el: home.el, open: 0, zoom: 1 };
  const goal = { az: home.az, el: home.el, open: 0 };
  const EL = [4 * DEG, 62 * DEG];
  let vel = 0, dragging = false, lastTouch = performance.now() - 60000, t0 = performance.now(), dirty = true;
  const target = centre.clone();

  function place() {
    const aspect = canvas.clientWidth / Math.max(1, canvas.clientHeight);
    camera.aspect = aspect;
    // Frame like a 4:3 picture shown with object-fit: contain, so the still and the live view line up at any size.
    camera.fov = aspect < 4 / 3 ? 2 * Math.atan(Math.tan(FOV * DEG / 2) * (4 / 3) / aspect) / DEG : FOV;
    const half = FOV * DEG / 2;
    const r = radius * (1 + 0.5 * view.open);
    const dist = (r / Math.sin(half)) * 1.02;
    const ce = Math.cos(view.el);
    camera.position.set(target.x + dist * Math.sin(view.az) * ce, target.y + r * 0.1 + dist * Math.sin(view.el), target.z + dist * Math.cos(view.az) * ce);
    camera.lookAt(target.x, target.y - r * 0.06, target.z);
    camera.updateProjectionMatrix();
  }

  // Sharpness has a budget: at most twice the CSS size and about 0.9 megapixel per case,
  // and less when frames come slowly (see the end of draw()).
  const BUDGET = 900000;
  let ratio = Math.min(window.devicePixelRatio || 1, 2), slack = 1;
  function resize() {
    const w = canvas.clientWidth, h = canvas.clientHeight;
    if (!w || !h) return;
    ratio = Math.max(0.75, Math.min(window.devicePixelRatio || 1, 2, Math.sqrt(BUDGET / (w * h))) * slack);
    renderer.setPixelRatio(ratio);
    renderer.setSize(w, h, false);
    const bw = renderer.domElement.width, bh = renderer.domElement.height;
    mirror.setSize(Math.max(2, bw >> 1), Math.max(2, bh >> 1));
    floorMat.uniforms.uRes.value.set(bw, bh);
    dirty = true;
  }
  new ResizeObserver(resize).observe(canvas);
  resize();

  // ---- the light bar follows the page. With `attentionLED` on, the board's LED is amber
  // while something waits for you and off otherwise; so is the bar here.
  const OFF = new T.Color(0, 0, 0);
  const barNow = new T.Color(0, 0, 0), barGoal = new T.Color(0, 0, 0);
  let waiting = false, barLevel = -1;
  player.onpage = (i, id) => {
    waiting = WAITING.has(id);
    barGoal.copy(waiting ? AMBER : OFF);
    stage.dispatchEvent(new CustomEvent("stage:page", { detail: { index: i, id } }));
    dirty = true;
  };
  await player.ready;

  // ---- hands: drag turns it; a tap on the screen flicks to the next page
  const ray = new T.Raycaster(), ptr = new T.Vector2();
  let down = null;
  canvas.addEventListener("pointerdown", (e) => {
    if (e.button) return;
    down = { x: e.clientX, y: e.clientY, az: goal.az, el: goal.el, moved: false, t: performance.now(), lx: e.clientX, lt: performance.now() };
    dragging = true; vel = 0;
    canvas.setPointerCapture(e.pointerId);
    stage.classList.add("is-held");
  });
  canvas.addEventListener("pointermove", (e) => {
    if (!down) return;
    const dx = e.clientX - down.x, dy = e.clientY - down.y;
    if (Math.abs(dx) + Math.abs(dy) > 5) down.moved = true;
    const k = 1.9 * Math.PI / Math.max(320, canvas.clientWidth);
    goal.az = down.az - dx * k;
    if (e.pointerType !== "touch") goal.el = Math.min(EL[1], Math.max(EL[0], down.el + dy * k * 0.7));
    const now = performance.now();
    if (now > down.lt) vel = (-(e.clientX - down.lx) * k) / (now - down.lt);
    down.lx = e.clientX; down.lt = now;
    lastTouch = now; dirty = true;
  });
  const up = (e) => {
    if (!down) return;
    stage.classList.remove("is-held");
    dragging = false;
    if (!down.moved && performance.now() - down.t < 500) {
      const b = canvas.getBoundingClientRect();
      ptr.set(((e.clientX - b.left) / b.width) * 2 - 1, -((e.clientY - b.top) / b.height) * 2 + 1);
      ray.setFromCamera(ptr, camera);
      if (ray.intersectObject(screenMesh, false).length) player.next(true);
      vel = 0;
    }
    if (performance.now() - down.lt > 80) vel = 0;
    down = null; lastTouch = performance.now();
  };
  canvas.addEventListener("pointerup", up);
  canvas.addEventListener("pointercancel", () => { down = null; dragging = false; stage.classList.remove("is-held"); });
  canvas.addEventListener("keydown", (e) => {
    const step = 15 * DEG;
    if (e.key === "ArrowLeft") goal.az -= step;
    else if (e.key === "ArrowRight") goal.az += step;
    else if (e.key === "ArrowUp") goal.el = Math.min(EL[1], goal.el + 8 * DEG);
    else if (e.key === "ArrowDown") goal.el = Math.max(EL[0], goal.el - 8 * DEG);
    else if (e.key === "Home") api.view("front");
    else if (e.key === "Enter" || e.key === " ") player.next(true);
    else return;
    e.preventDefault(); lastTouch = performance.now(); dirty = true;
  });

  // ---- drawing
  let fresh = true, shrink = false;
  let glowAt = -1e9, visible = false, raf = 0, last = 0, slow = 0, frames = 0, fpsT = 0, fps = 0, alive = true;
  const stats = { fps: 0, get ratio() { return ratio; } };
  function draw(now) {
    raf = 0;
    if (!visible || document.hidden || !alive) return;
    const dt = Math.min(now - (last || now), 100); last = now;

    // rest: a slow sway round the hero view, unless a hand was on it lately (or motion is unwanted)
    const idle = now - lastTouch > 4000 && !dragging;
    if (!dragging && Math.abs(vel) > 1e-5) { goal.az += vel * dt; vel *= Math.pow(0.0025, dt / 1000); dirty = true; }
    let az = goal.az;
    if (idle && !calm.matches && goal.open < 0.5 && stage.classList.contains("is-front")) {
      const ease = Math.min(1, (now - lastTouch - 4000) / 2500);
      // come back to the front the short way round, then sway
      const turns = Math.round((goal.az - home.az) / (2 * Math.PI));
      goal.az += (home.az + turns * 2 * Math.PI - goal.az) * Math.min(1, dt * 0.0012) * ease;
      goal.el += (home.el - goal.el) * Math.min(1, dt * 0.0012) * ease;
      az = goal.az + Math.sin((now - t0) * 0.00042) * 13 * DEG * ease;
      dirty = true;
    }
    const k = 1 - Math.pow(0.0008, dt / 1000);
    if (Math.abs(az - view.az) + Math.abs(goal.el - view.el) + Math.abs(goal.open - view.open) > 1e-4) {
      view.az += (az - view.az) * k; view.el += (goal.el - view.el) * k; view.open += (goal.open - view.open) * (1 - Math.pow(0.02, dt / 1000));
      dirty = true;
    }
    if (player.tick(now)) {
      pageTex.needsUpdate = true; dirty = true;
      if (now - glowAt > 300) {
        glowAt = now;
        const g = player.glow();
        screenLight.color.setRGB(g[0], g[1], g[2]);
        halo.material.color.setRGB(0.2 + 1.6 * g[0], 0.2 + 1.6 * g[1], 0.2 + 1.6 * g[2]);
      }
    }
    if (barLevel < 0 || !barNow.equals(barGoal) || (waiting && !calm.matches)) {
      barNow.lerp(barGoal, barLevel < 0 ? 1 : Math.min(1, dt * 0.006));
      if (Math.abs(barNow.r - barGoal.r) < 0.004) barNow.copy(barGoal);
      const pulse = waiting && !calm.matches ? 0.8 + 0.2 * Math.sin(now * 0.0042) : 1;
      barLevel = Math.max(barNow.r, barNow.g, barNow.b) * pulse;
      barMat.emissive.copy(barNow); barMat.emissiveIntensity = 2.4 * pulse;
      if (barHalo) { barHalo.material.color.copy(barNow); barHalo.material.opacity = 0.7 * pulse; barHalo.visible = barLevel > 0.01; }
      if (barLight) { barLight.color.copy(barNow); barLight.intensity = 0.00003 * pulse; }
      dirty = true;
    }
    if (dirty) {
      if (shrink) { shrink = false; resize(); }
      dirty = false;
      for (const p of parts) p.node.position.copy(p.home).addScaledVector(p.move, view.open);
      floorMat.uniforms.uOpen.value = view.open;
      stage.style.setProperty("--turn", ((view.az - home.az) / DEG).toFixed(2));
      place();
      const turned = view.az - home.az;
      for (const l of lamps) { l.position.copy(l.userData.off).applyAxisAngle(UP, turned).add(centre); l.target.position.copy(centre); l.target.updateMatrixWorld(); }
      scene.environmentRotation.y = turned;
      // the desk's mirror: the same camera, the case turned upside down under the desk
      floor.visible = false; model.scale.y = -1; model.updateMatrixWorld(true);
      // (the lamps go under the desk with it; their shadows stay above)
      for (const l of lamps) { l.position.y = -l.position.y; l.target.position.y = -l.target.position.y; l.target.updateMatrixWorld(); }
      key.shadow.intensity = 0;
      renderer.shadowMap.autoUpdate = false;
      renderer.setRenderTarget(mirror); renderer.setClearColor(0x000000, 0); renderer.clear();
      renderer.render(scene, camera);
      renderer.setRenderTarget(null);
      floor.visible = true; model.scale.y = 1; model.updateMatrixWorld(true);
      for (const l of lamps) { l.position.y = -l.position.y; l.target.position.y = -l.target.position.y; l.target.updateMatrixWorld(); }
      key.shadow.intensity = 1;
      renderer.shadowMap.autoUpdate = true; renderer.shadowMap.needsUpdate = true;
      renderer.render(scene, camera);
      if (!stage.classList.contains("is-live")) stage.classList.add("is-live");
      if (fresh) { fresh = false; canvas.dispatchEvent(new Event("gl:drawn")); }   // the first frame since it came into view

      // hold the frame rate: if frames take too long, draw fewer pixels
      frames++; slow += dt;
      if (frames === 40) {
        const avg = slow / frames;
        fps = 1000 / avg; stats.fps = fps;
        if (avg > 25 && ratio > 0.75) { slack *= 0.82; shrink = true; dirty = true; }   // (resized before the next frame, so no frame is lost)
        frames = 0; slow = 0;
      }
    }
    raf = requestAnimationFrame(draw);
  }
  const wake = () => { if (!raf && visible && !document.hidden && alive) { last = 0; raf = requestAnimationFrame(draw); } };
  new IntersectionObserver((es) => { const was = visible; visible = es[es.length - 1].isIntersecting; if (visible) { if (!was) fresh = true; dirty = true; wake(); } }, { rootMargin: "40px" }).observe(canvas);
  document.addEventListener("visibilitychange", wake);
  canvas.addEventListener("webglcontextlost", (e) => { e.preventDefault(); alive = false; stage.classList.remove("is-live"); });
  canvas.addEventListener("webglcontextrestored", () => { alive = true; dirty = true; wake(); });
  for (const type of ["pointerdown", "pointermove", "keydown"]) canvas.addEventListener(type, wake);

  const api = {
    player, stats, model: name, canvas,
    get open() { return goal.open > 0.5; },
    view(which) {
      lastTouch = performance.now(); vel = 0;
      const turns = Math.round((goal.az - home.az) / (2 * Math.PI)) * 2 * Math.PI;
      if (which === "front") { goal.az = home.az + turns; goal.el = home.el; goal.open = 0; }
      else if (which === "back") { goal.az = home.az + turns + Math.PI * 0.9; goal.el = 18 * DEG; goal.open = 0; }
      else if (which === "open") { goal.open = goal.open > 0.5 ? 0 : 1; if (goal.open) { goal.az = home.az + turns - 40 * DEG; goal.el = 24 * DEG; } }
      dirty = true; wake();
      return goal.open > 0.5;
    },
    turn(deg) { goal.az += deg * DEG; lastTouch = performance.now(); dirty = true; wake(); },
    redraw() { dirty = true; wake(); },
    // for the stills and the proof: a fixed pose, drawn now
    pose({ az = 0, el = null, open = 0, sway = false } = {}) {
      goal.az = view.az = home.az + az * DEG; goal.el = view.el = el == null ? home.el : el * DEG; goal.open = view.open = open;
      lastTouch = sway ? performance.now() - 60000 : performance.now() + 1e9; dirty = true; visible = true; draw(performance.now());
    },
  };
  return api;
}
