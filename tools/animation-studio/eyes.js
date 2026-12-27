// Coco Eye Studio: compare the eye of every sprite, retouch it pixel by pixel, export PNGs.
import { SPRITE_FAMILIES } from "./animations.js";
import { EYE_BOXES } from "./eye-boxes.js";

const W = 208, H = 168;
const VIEW_W = 35, VIEW_H = 28; // pixels of the sprite shown in the editor
const ZOOM = 16;
const REACH = 4; // how far beyond its original box an eye may extend
const STORE = "coco_eye_studio_v1";
const SWATCHES = ["#0a0a0a", "#ffffff", "#fffd1e", "#d9e41d"];

const families = SPRITE_FAMILIES.map((f) => ({ label: f.label, frames: [...f.frames] }));
const listed = new Set(families.flatMap((f) => f.frames));
const unlisted = Object.keys(EYE_BOXES).filter((n) => !listed.has(n));
if (unlisted.length) families.push({ label: "Altri", frames: unlisted });
const NAMES = families.flatMap((f) => f.frames).filter((n) => EYE_BOXES[n]);

const $ = (id) => document.getElementById(id);
const base = {};    // original pixels
const work = {};    // retouched pixels
const history = {}; // name -> { undo: [], redo: [] }
const selected = new Set();
let current = "idle", tool = "pencil", clipboard = null, noteTimer;

// --- Pixels ---
const at = (x, y) => (y * W + x) * 4;
const get = (d, x, y) => [d[at(x, y)], d[at(x, y) + 1], d[at(x, y) + 2], d[at(x, y) + 3]];
const put = (d, x, y, c) => { if (x >= 0 && y >= 0 && x < W && y < H) d.set(c, at(x, y)); };
const rgb = (hex) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16)).concat(255);
const hex = (c) => "#" + c.slice(0, 3).map((v) => v.toString(16).padStart(2, "0")).join("");
const words = (d) => new Uint32Array(d.buffer); // one number per pixel, for quick comparisons
const isEdited = (n) => { const a = words(work[n]), b = words(base[n]); return a.some((v, i) => v !== b[i]); };

function isEyeColour([r, g, b, a]) {
  if (!a) return false;
  if (Math.min(r, g, b) > 190) return true;                       // highlight
  return Math.min(r, g) < 170 && b <= r + 60 && g <= r + 25;      // not cheek, not plumage
}

/** Pixels of the eye: everything eye-coloured connected to dark pixels in its box. */
function eyePixels(d, name) {
  const [l, t, r, b] = EYE_BOXES[name];
  const inside = (x, y) => x >= l - REACH && x <= r + REACH && y >= t - REACH && y <= b + REACH;
  const seen = new Set(), stack = [], found = [];
  const visit = (x, y) => {
    const key = y * W + x;
    if (seen.has(key) || !inside(x, y) || !isEyeColour(get(d, x, y))) return;
    seen.add(key);
    stack.push([x, y]);
  };
  for (let y = t; y <= b; y++) for (let x = l; x <= r; x++) {
    if (Math.max(...get(d, x, y).slice(0, 3)) < 75) visit(x, y);
  }
  while (stack.length) {
    const [x, y] = stack.pop();
    found.push({ x, y, c: get(d, x, y) });
    for (let j = -1; j <= 1; j++) for (let i = -1; i <= 1; i++) visit(x + i, y + j);
  }
  return found;
}

function bounds(px) {
  const xs = px.map((p) => p.x), ys = px.map((p) => p.y);
  return { l: Math.min(...xs), t: Math.min(...ys), r: Math.max(...xs), b: Math.max(...ys) };
}

/** Same key = same drawing, wherever it sits on the canvas. */
function shapeOf(name) {
  const px = eyePixels(work[name], name);
  if (!px.length) return { key: "", fine: false };
  const { l, t, r, b } = bounds(px);
  const rows = Array.from({ length: b - t + 1 }, () => Array(r - l + 1).fill("."));
  for (const { x, y, c } of px) {
    rows[y - t][x - l] = Math.max(...c.slice(0, 3)) < 75 ? "#" : Math.min(...c.slice(0, 3)) > 190 ? "O" : "+";
  }
  // The art grid is 2x2 blocks starting at odd x and even y.
  const keys = new Set(px.map((p) => p.y * W + p.x));
  const fine = px.some(({ x, y }) => {
    const bx = x - ((x + 1) % 2), by = y - (y % 2);
    return [[0, 0], [1, 0], [0, 1], [1, 1]].some(([i, j]) => !keys.has((by + j) * W + bx + i));
  });
  return { key: rows.map((row) => row.join("")).join("/"), fine, w: r - l + 1, h: b - t + 1 };
}

/** Paint the eye out with the plumage colour around it. */
function eraseEye(d, name) {
  const px = eyePixels(d, name);
  if (!px.length) return null;
  const { l, t, r, b } = bounds(px);
  const eye = new Set(px.map((p) => p.y * W + p.x)), tally = new Map();
  for (let y = t - 1; y <= b + 1; y++) for (let x = l - 1; x <= r + 1; x++) {
    const c = get(d, x, y);
    if (eye.has(y * W + x) || isEyeColour(c) || !c[3]) continue;
    tally.set(hex(c), (tally.get(hex(c)) || 0) + 1);
  }
  const skin = rgb([...tally].sort((a, b) => b[1] - a[1])[0]?.[0] || "#fffd1e");
  for (const { x, y } of px) put(d, x, y, skin);
  return { l, t, r, b };
}

function copyEye(name) {
  const px = eyePixels(work[name], name);
  if (!px.length) return null;
  const { l, t, r, b } = bounds(px);
  return { name, w: r - l + 1, h: b - t + 1, px: px.map((p) => ({ x: p.x - l, y: p.y - t, c: p.c })) };
}

function stampEye(name, eye) {
  const [l, t, r, b] = EYE_BOXES[name];
  const d = work[name];
  const old = eraseEye(d, name) || { l, t, r, b };
  const x0 = Math.round((old.l + old.r + 1 - eye.w) / 2), y0 = Math.round((old.t + old.b + 1 - eye.h) / 2);
  for (const p of eye.px) put(d, x0 + p.x, y0 + p.y, p.c);
}

// --- Edits ---
function remember(name) {
  const h = (history[name] ||= { undo: [], redo: [] });
  h.undo.push(work[name].slice());
  if (h.undo.length > 100) h.undo.shift();
  h.redo = [];
}

function step(from, to) {
  const h = history[current];
  if (!h?.[from].length) return;
  h[to].push(work[current].slice());
  work[current] = h[from].pop();
  save();
  render();
}

function save() {
  const out = {};
  for (const n of NAMES) {
    const diff = [], now = words(work[n]), was = words(base[n]);
    for (let i = 0; i < now.length; i++) if (now[i] !== was[i]) diff.push([i, ...work[n].slice(i * 4, i * 4 + 4)]);
    if (diff.length) out[n] = diff;
  }
  try { localStorage.setItem(STORE, JSON.stringify(out)); }
  catch { note("Bozza non salvata nel browser: esporta prima di chiudere"); }
}

function restoreDraft() {
  try {
    for (const [n, diff] of Object.entries(JSON.parse(localStorage.getItem(STORE) || "{}"))) {
      if (work[n]) for (const [i, ...c] of diff) work[n].set(c, i * 4);
    }
  } catch { note("Bozza precedente illeggibile: riparto dagli originali"); }
}

function note(text) {
  $("note").textContent = text;
  $("note").classList.add("show");
  clearTimeout(noteTimer);
  noteTimer = setTimeout(() => $("note").classList.remove("show"), 2600);
}

// --- Drawing ---
const image = (d) => new ImageData(new Uint8ClampedArray(d), W, H);
const show = (canvas, d) => canvas.getContext("2d").putImageData(image(d), 0, 0);

function viewOrigin(name) {
  const [l, t, r, b] = EYE_BOXES[name];
  const clamp = (v, max) => Math.max(0, Math.min(max, v));
  return [clamp(Math.round((l + r + 1 - VIEW_W) / 2), W - VIEW_W), clamp(Math.round((t + b + 1 - VIEW_H) / 2), H - VIEW_H)];
}

function drawEditor() {
  const g = $("editor").getContext("2d"), d = work[current], [x0, y0] = viewOrigin(current);
  g.fillStyle = "#60607a";
  g.fillRect(0, 0, VIEW_W * ZOOM, VIEW_H * ZOOM);
  for (let y = 0; y < VIEW_H; y++) for (let x = 0; x < VIEW_W; x++) {
    const c = get(d, x0 + x, y0 + y);
    if (!c[3]) continue;
    g.fillStyle = hex(c);
    g.fillRect(x * ZOOM, y * ZOOM, ZOOM, ZOOM);
  }
  if (!$("grid").checked) return;
  for (let x = 1; x < VIEW_W; x++) {
    g.fillStyle = (x0 + x) % 2 ? "rgba(0,0,0,.32)" : "rgba(0,0,0,.1)";
    g.fillRect(x * ZOOM, 0, 1, VIEW_H * ZOOM);
  }
  for (let y = 1; y < VIEW_H; y++) {
    g.fillStyle = (y0 + y) % 2 ? "rgba(0,0,0,.1)" : "rgba(0,0,0,.32)";
    g.fillRect(0, y * ZOOM, VIEW_W * ZOOM, 1);
  }
}

function groups() {
  if ($("groupBy").value === "family") {
    return families.map((f) => ({ title: f.label, tag: "", names: f.frames.filter((n) => EYE_BOXES[n]) }));
  }
  const map = new Map();
  for (const n of NAMES) {
    const s = shapeOf(n);
    if (!map.has(s.key)) map.set(s.key, { ...s, names: [] });
    map.get(s.key).names.push(n);
  }
  return [...map.values()].sort((a, b) => b.names.length - a.names.length).map((s, i) => ({
    title: s.key ? `Forma ${i + 1}` : "Occhio non trovato",
    tag: s.key ? `${s.w}×${s.h} px, ${s.fine ? "rifinita a 1 px" : "a blocchi 2×2"}` : "",
    names: s.names,
  }));
}

function drawGallery() {
  const top = $("gallery").scrollTop;
  $("gallery").replaceChildren(...groups().map(({ title, tag, names }) => {
    const box = document.createElement("div");
    const head = document.createElement("div");
    head.className = "group-head";
    const h = document.createElement("h3");
    h.textContent = title;
    const info = document.createElement("span");
    info.className = "hint";
    info.textContent = [`${names.length} frame`, tag].filter(Boolean).join(" · ");
    const pick = document.createElement("button");
    pick.className = "btn";
    pick.textContent = "Seleziona gruppo";
    pick.onclick = () => { names.forEach((n) => selected.add(n)); render(); };
    head.append(h, info, pick);
    const cards = document.createElement("div");
    cards.className = "cards";
    for (const n of names) {
      const card = document.createElement("button");
      card.className = "card";
      card.dataset.name = n;
      card.classList.toggle("active", n === current);
      card.classList.toggle("selected", selected.has(n));
      card.classList.toggle("edited", isEdited(n));
      const c = document.createElement("canvas");
      c.width = 24; c.height = 20;
      const [l, t, r, b] = EYE_BOXES[n];
      c.getContext("2d").putImageData(image(work[n]), -Math.round((l + r + 1) / 2 - 12), -Math.round((t + b + 1) / 2 - 10));
      const label = document.createElement("span");
      label.textContent = n;
      card.append(c, label);
      card.onclick = (e) => {
        if (e.metaKey || e.ctrlKey) selected.has(n) ? selected.delete(n) : selected.add(n);
        else current = n;
        render();
      };
      cards.append(card);
    }
    box.append(head, cards);
    return box;
  }));
  $("gallery").scrollTop = top;
}

function render() {
  const edited = NAMES.filter(isEdited), shapes = new Set(NAMES.map((n) => shapeOf(n).key));
  $("summary").textContent = `${NAMES.length} sprite, ${shapes.size} forme diverse`;
  $("changed").textContent = edited.length ? `${edited.length} ritoccati` : "Nessun ritocco";
  $("changed").className = `pill ${edited.length ? "pill-warn" : "pill-muted"}`;
  $("exportAll").disabled = !edited.length;
  $("selectionText").textContent = selected.size ? `${selected.size} selezionati` : "⌘-clic per selezionare più occhi";
  $("clearSelection").disabled = !selected.size;
  const s = shapeOf(current);
  $("frameName").textContent = current;
  $("frameInfo").textContent = s.key ? `${s.w}×${s.h} px, ${s.fine ? "rifinito a 1 px" : "a blocchi 2×2"}` : "occhio non trovato";
  $("undo").disabled = !history[current]?.undo.length;
  $("redo").disabled = !history[current]?.redo.length;
  $("reset").disabled = !isEdited(current);
  $("paste").disabled = !clipboard;
  $("paste").textContent = clipboard ? `Incolla ${clipboard.name}` : "Incolla qui";
  $("apply").disabled = ![...selected].some((n) => n !== current) || !s.key;
  document.querySelectorAll(".tool").forEach((b) => b.classList.toggle("on", b.dataset.tool === tool));
  document.querySelectorAll(".swatch").forEach((b) => b.classList.toggle("on", b.dataset.c === $("color").value));
  drawEditor();
  show($("before"), base[current]);
  show($("after"), work[current]);
  drawGallery();
}

// --- Export ---
function pngOf(name) {
  const c = document.createElement("canvas");
  c.width = W; c.height = H;
  show(c, work[name]);
  return new Promise((ok, no) => c.toBlob((b) => (b ? ok(b) : no(new Error("PNG non creato"))), "image/png"));
}

function crc32(bytes) {
  let crc = ~0;
  for (const v of bytes) {
    crc ^= v;
    for (let k = 0; k < 8; k++) crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0);
  }
  return ~crc >>> 0;
}

/** A plain uncompressed ZIP: PNGs are already compressed. */
async function zipOf(names) {
  const parts = [], index = [];
  let offset = 0;
  for (const n of names) {
    const data = new Uint8Array(await (await pngOf(n)).arrayBuffer());
    const file = new TextEncoder().encode(`Sprites/${n}.png`);
    const head = new DataView(new ArrayBuffer(26));
    head.setUint16(0, 20, true);
    head.setUint16(8, 0x21, true); // 1 January 1980: ZIP has no "no date"
    head.setUint32(10, crc32(data), true);
    head.setUint32(14, data.length, true);
    head.setUint32(18, data.length, true);
    head.setUint16(22, file.length, true);
    parts.push(new Uint8Array([80, 75, 3, 4]), head.buffer, file, data);
    const tail = new DataView(new ArrayBuffer(14));
    tail.setUint32(10, offset, true);
    index.push(new Uint8Array([80, 75, 1, 2, 20, 0]), head.buffer, tail.buffer, file);
    offset += 30 + file.length + data.length;
  }
  const size = index.reduce((sum, p) => sum + p.byteLength, 0);
  const end = new DataView(new ArrayBuffer(22));
  end.setUint32(0, 0x06054b50, true);
  end.setUint16(8, names.length, true);
  end.setUint16(10, names.length, true);
  end.setUint32(12, size, true);
  end.setUint32(16, offset, true);
  return new Blob([...parts, ...index, end.buffer], { type: "application/zip" });
}

function download(blob, name) {
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob);
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}

// --- Input ---
function paint(e) {
  const box = $("editor").getBoundingClientRect(), [x0, y0] = viewOrigin(current);
  let x = x0 + Math.floor(((e.clientX - box.left) / box.width) * VIEW_W);
  let y = y0 + Math.floor(((e.clientY - box.top) / box.height) * VIEW_H);
  if (x < x0 || y < y0 || x >= x0 + VIEW_W || y >= y0 + VIEW_H) return;
  if (tool === "picker") {
    const c = get(work[current], x, y);
    if (c[3]) $("color").value = hex(c);
    return;
  }
  const size = Number($("brush").value);
  if (size === 2) { x -= (x + 1) % 2; y -= y % 2; } // snap to the art grid
  for (let j = 0; j < size; j++) for (let i = 0; i < size; i++) {
    if (x + i < 0 || x + i >= W || y + j >= H) continue;
    put(work[current], x + i, y + j, tool === "restore" ? get(base[current], x + i, y + j) : rgb($("color").value));
  }
  drawEditor();
  show($("after"), work[current]);
}

function change(name, edit) {
  remember(name);
  edit();
}

function nudge(dx, dy) {
  const eye = eyePixels(work[current], current);
  if (!eye.length) return;
  change(current, () => {
    eraseEye(work[current], current);
    for (const p of eye) put(work[current], p.x + dx, p.y + dy, p.c);
  });
  save();
  render();
}

function bind() {
  const editor = $("editor");
  let painting = false;
  editor.onpointerdown = (e) => {
    if (e.button) return;
    editor.setPointerCapture(e.pointerId);
    painting = true;
    if (tool !== "picker") remember(current);
    paint(e);
  };
  editor.onpointermove = (e) => { if (painting) paint(e); };
  editor.onpointerup = editor.onpointercancel = () => {
    if (!painting) return;
    painting = false;
    if (tool === "picker") tool = "pencil"; else save();
    render();
  };

  document.querySelectorAll(".tool").forEach((b) => { b.onclick = () => { tool = b.dataset.tool; render(); }; });
  document.querySelectorAll("[data-nudge]").forEach((b) => { b.onclick = () => nudge(...b.dataset.nudge.split(",").map(Number)); });
  $("swatches").append(...SWATCHES.map((c) => {
    const b = document.createElement("button");
    b.className = "swatch";
    b.dataset.c = c;
    b.style.background = c;
    b.setAttribute("aria-label", `Colore ${c}`);
    b.onclick = () => { $("color").value = c; tool = "pencil"; render(); };
    return b;
  }));
  $("color").oninput = render;
  $("grid").onchange = drawEditor;
  $("groupBy").onchange = render;
  $("clearSelection").onclick = () => { selected.clear(); render(); };
  $("undo").onclick = () => step("undo", "redo");
  $("redo").onclick = () => step("redo", "undo");
  $("reset").onclick = () => { change(current, () => { work[current] = base[current].slice(); }); save(); render(); };
  $("copy").onclick = () => { clipboard = copyEye(current); render(); note(clipboard ? `Copiato l'occhio di ${current}` : "Nessun occhio da copiare"); };
  $("paste").onclick = () => { change(current, () => stampEye(current, clipboard)); save(); render(); };
  $("apply").onclick = () => {
    const eye = copyEye(current), targets = [...selected].filter((n) => n !== current);
    for (const n of targets) change(n, () => stampEye(n, eye));
    save();
    render();
    note(`Occhio di ${current} applicato a ${targets.length} sprite`);
  };
  $("exportOne").onclick = async () => {
    try { download(await pngOf(current), `${current}.png`); note(`Esportato ${current}.png`); }
    catch (err) { note(`Esportazione fallita: ${err.message}`); }
  };
  $("exportAll").onclick = async () => {
    const names = NAMES.filter(isEdited);
    try { download(await zipOf(names), "coco-occhi.zip"); note(`Esportati ${names.length} PNG`); }
    catch (err) { note(`Esportazione fallita: ${err.message}`); }
  };
  window.addEventListener("keydown", (e) => {
    if (e.target.matches("input, select")) return;
    const key = e.key.toLowerCase();
    if ((e.metaKey || e.ctrlKey) && key === "z") { e.preventDefault(); e.shiftKey ? step("redo", "undo") : step("undo", "redo"); return; }
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    const arrow = { arrowleft: [-1, 0], arrowright: [1, 0], arrowup: [0, -1], arrowdown: [0, 1] }[key];
    if (arrow) { e.preventDefault(); nudge(...arrow); return; }
    const picked = { b: "pencil", i: "picker", e: "restore" }[key];
    if (picked) { tool = picked; render(); }
  });

  let tick = 0;
  setInterval(() => {
    const family = families.find((f) => f.frames.includes(current));
    const n = family.frames[tick++ % family.frames.length];
    show($("motion"), work[n]);
    $("motionText").textContent = family.label;
  }, 140);
}

async function load(name) {
  const img = new Image();
  img.src = `/sprites/${name}.png`;
  await img.decode();
  const c = document.createElement("canvas");
  c.width = W; c.height = H;
  const g = c.getContext("2d", { willReadFrequently: true });
  g.drawImage(img, 0, 0);
  base[name] = g.getImageData(0, 0, W, H).data;
  work[name] = base[name].slice();
}

try {
  await Promise.all(NAMES.map(load));
  restoreDraft();
  bind();
  render();
} catch (err) {
  $("summary").textContent = "Sprite non caricati: avvia la pagina da serve.py";
  $("summary").className = "pill pill-bad";
  console.error(err);
}
