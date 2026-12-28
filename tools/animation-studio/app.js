import { ANIMATIONS, ALL_UNIQUE_FRAMES, CANVAS, SPRITE_FAMILIES } from "./animations.js";
import {
  createBuiltInHats,
  DEFAULT_HAT_TRANSFORM,
  drawHatLayer,
  loadCustomHatFromFile,
  normalizeHatTransform,
} from "./hats.js";

const STORAGE_KEYS = {
  hats: "coco_studio_hat_anchors_v1",
  review: "coco_studio_review_v1",
  unsaved: "coco_studio_unsaved_v1", // present while localStorage is ahead of the disk
};

const FLOOR_Y = CANVAS.height - CANVAS.floorMargin; // 142

// --- State ---
const state = {
  serverAvailable: false,
  dirty: false,
  revision: 0, // grows with every edit
  diskLoaded: false, // the files on disk have been read, so they may be overwritten

  sidebarTab: "animations", // "animations" | "frames"
  sidebarFilter: "all",
  sidebarSearch: "",

  selectedAnimId: ANIMATIONS[0].id,
  selectedUniqueFrame: "idle",

  // Playback
  playbackMode: "loop", // "loop" | "context_once" | "context_loop"
  playing: false,
  speed: 1,
  fpsOverride: null, // number | null
  contextPresetIdx: 0,
  beforeOverride: null, // string[] | null
  afterOverride: null, // string[] | null
  contextHoldMs: 400,
  cursorIndex: 0,
  elapsedInEntryMs: 0,
  lastTickTs: null,

  // View options
  zoom: 3,
  bg: "checker",
  showHat: true,
  flipCoco: false,
  showGrid: false,
  showGuides: true,
  showOnion: false,
  showLegacyHat: false,
  showRealPreview: true,

  // Hats
  hats: createBuiltInHats(),
  activeHatId: "party",
  snapGrid: true,
  lockScale: true,
  clipboardTransform: null,

  // Persisted Data
  // Map<spriteName, HatTransform>
  hatAnchors: {},
  // { animations: { [animId]: { status: "todo"|"ok"|"fix"|"redo", notes: string } }, frames: { [spriteName]: string } }
  review: {
    animations: {},
    frames: {},
  },

  // Sprite cache
  sprites: new Map(), // name -> HTMLImageElement
  legacyHats: new Map(), // baseName -> HTMLImageElement
  availableLegacyHats: new Set(),

  // Dragging interaction on stage canvas
  drag: null, // { mode: "move"|"rotate", startCanvasX, startCanvasY, startX, startY }
};

// --- DOM refs ---
const el = {
  serverBadge: document.getElementById("serverBadge"),
  saveStateBadge: document.getElementById("saveStateBadge"),
  btnSaveDisk: document.getElementById("btnSaveDisk"),
  btnExportHats: document.getElementById("btnExportHats"),
  inputImportJson: document.getElementById("inputImportJson"),
  btnCopyReport: document.getElementById("btnCopyReport"),
  btnExportReview: document.getElementById("btnExportReview"),

  tabAnimations: document.getElementById("tabAnimations"),
  tabFrames: document.getElementById("tabFrames"),
  hatProgressText: document.getElementById("hatProgressText"),
  hatProgressFill: document.getElementById("hatProgressFill"),
  reviewSummary: document.getElementById("reviewSummary"),
  sidebarFilter: document.getElementById("sidebarFilter"),
  sidebarSearch: document.getElementById("sidebarSearch"),
  sidebarList: document.getElementById("sidebarList"),

  zoomButtons: document.getElementById("zoomButtons"),
  bgSelect: document.getElementById("bgSelect"),
  toggleHat: document.getElementById("toggleHat"),
  toggleFlipCoco: document.getElementById("toggleFlipCoco"),
  toggleGrid: document.getElementById("toggleGrid"),
  toggleGuides: document.getElementById("toggleGuides"),
  toggleOnion: document.getElementById("toggleOnion"),
  toggleLegacyHat: document.getElementById("toggleLegacyHat"),
  toggleRealPreview: document.getElementById("toggleRealPreview"),

  stageCanvas: document.getElementById("stageCanvas"),
  realPreviewBox: document.getElementById("realPreviewBox"),
  realPreviewCanvas: document.getElementById("realPreviewCanvas"),

  playbackModeButtons: document.getElementById("playbackModeButtons"),
  btnFirst: document.getElementById("btnFirst"),
  btnPrev: document.getElementById("btnPrev"),
  btnPlayPause: document.getElementById("btnPlayPause"),
  btnNext: document.getElementById("btnNext"),
  btnLast: document.getElementById("btnLast"),
  speedButtons: document.getElementById("speedButtons"),
  fpsInput: document.getElementById("fpsInput"),
  btnResetFps: document.getElementById("btnResetFps"),
  currentFrameBadge: document.getElementById("currentFrameBadge"),
  filmstrip: document.getElementById("filmstrip"),

  contextCard: document.getElementById("contextCard"),
  animMetaPill: document.getElementById("animMetaPill"),
  animNotesText: document.getElementById("animNotesText"),
  contextPresetSelect: document.getElementById("contextPresetSelect"),
  beforeFrameSelect: document.getElementById("beforeFrameSelect"),
  afterFrameSelect: document.getElementById("afterFrameSelect"),
  contextHoldRange: document.getElementById("contextHoldRange"),
  contextHoldLabel: document.getElementById("contextHoldLabel"),

  hatSpriteName: document.getElementById("hatSpriteName"),
  hatStatusPill: document.getElementById("hatStatusPill"),
  hatPresetSelect: document.getElementById("hatPresetSelect"),
  inputCustomHat: document.getElementById("inputCustomHat"),
  customPivotRow: document.getElementById("customPivotRow"),
  customPivotRange: document.getElementById("customPivotRange"),
  customPivotLabel: document.getElementById("customPivotLabel"),
  layerButtons: document.getElementById("layerButtons"),
  hatVisible: document.getElementById("hatVisible"),
  hatFlipX: document.getElementById("hatFlipX"),
  hatSnapGrid: document.getElementById("hatSnapGrid"),
  hatX: document.getElementById("hatX"),
  hatY: document.getElementById("hatY"),
  hatRotRange: document.getElementById("hatRotRange"),
  hatRotNum: document.getElementById("hatRotNum"),
  hatLockScale: document.getElementById("hatLockScale"),
  hatScaleXRange: document.getElementById("hatScaleXRange"),
  hatScaleXNum: document.getElementById("hatScaleXNum"),
  hatScaleYRange: document.getElementById("hatScaleYRange"),
  hatScaleYNum: document.getElementById("hatScaleYNum"),
  hatSkewRange: document.getElementById("hatSkewRange"),
  hatSkewNum: document.getElementById("hatSkewNum"),
  hatClipRange: document.getElementById("hatClipRange"),
  hatClipNum: document.getElementById("hatClipNum"),

  btnCopyIdle: document.getElementById("btnCopyIdle"),
  btnCopyPrev: document.getElementById("btnCopyPrev"),
  btnCopyTransform: document.getElementById("btnCopyTransform"),
  btnPasteTransform: document.getElementById("btnPasteTransform"),
  btnApplyAllAnim: document.getElementById("btnApplyAllAnim"),
  btnInterpolateAnim: document.getElementById("btnInterpolateAnim"),
  btnResetFrameHat: document.getElementById("btnResetFrameHat"),

  animReviewBlock: document.getElementById("animReviewBlock"),
  reviewStatusButtons: document.getElementById("reviewStatusButtons"),
  animReviewNotes: document.getElementById("animReviewNotes"),
  noteSpriteName: document.getElementById("noteSpriteName"),
  frameReviewNotes: document.getElementById("frameReviewNotes"),

  toast: document.getElementById("toast"),
};

const stageCtx = el.stageCanvas.getContext("2d");
const realCtx = el.realPreviewCanvas.getContext("2d");

// Offscreen 208x168 canvas for pixel-crisp compositing
const compCanvas = document.createElement("canvas");
compCanvas.width = CANVAS.width;
compCanvas.height = CANVAS.height;
const compCtx = compCanvas.getContext("2d");

const onionCanvas = document.createElement("canvas");
onionCanvas.width = CANVAS.width;
onionCanvas.height = CANVAS.height;
const onionCtx = onionCanvas.getContext("2d");

// --- Toast helper ---
let toastTimer = null;
function showToast(msg) {
  el.toast.textContent = msg;
  el.toast.classList.remove("hidden");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.toast.classList.add("hidden"), 2400);
}

// --- Helpers ---
function getSelectedAnimation() {
  return ANIMATIONS.find((a) => a.id === state.selectedAnimId) || ANIMATIONS[0];
}

function getActiveHatAsset() {
  return state.hats.find((h) => h.id === state.activeHatId) || state.hats[0];
}

function getEffectiveFps() {
  const anim = getSelectedAnimation();
  return state.fpsOverride ?? anim.fps;
}

/**
 * Builds the active timeline array of entries:
 *   { sprite: string, role: "before"|"anim"|"after", durationMs: number, animIndex?: number }
 */
function getTimeline() {
  if (state.sidebarTab === "frames") {
    return [{ sprite: state.selectedUniqueFrame, role: "anim", durationMs: 1000, animIndex: 0 }];
  }

  const anim = getSelectedAnimation();
  const fps = Math.max(0.5, getEffectiveFps());
  const frameMs = 1000 / fps;
  const entries = [];

  const includeContext = state.playbackMode !== "loop";
  if (includeContext) {
    const preset = anim.contexts[state.contextPresetIdx] || anim.contexts[0];
    const beforeList = state.beforeOverride !== null ? state.beforeOverride : preset?.before || [];
    for (let i = 0; i < beforeList.length; i++) {
      // Single hold frame uses contextHoldMs; multi-frame sequences play at animation cadence
      const dur = beforeList.length === 1 ? state.contextHoldMs : frameMs;
      entries.push({ sprite: beforeList[i], role: "before", durationMs: dur });
    }
  }

  anim.frames.forEach((sprite, idx) => {
    entries.push({ sprite, role: "anim", durationMs: frameMs, animIndex: idx });
  });

  if (includeContext) {
    const preset = anim.contexts[state.contextPresetIdx] || anim.contexts[0];
    const afterList = state.afterOverride !== null ? state.afterOverride : preset?.after || [];
    for (let i = 0; i < afterList.length; i++) {
      const dur = afterList.length === 1 ? state.contextHoldMs : frameMs;
      entries.push({ sprite: afterList[i], role: "after", durationMs: dur });
    }
  }

  return entries;
}

function getCurrentEntry() {
  const timeline = getTimeline();
  if (timeline.length === 0) return { sprite: "idle", role: "anim", durationMs: 100 };
  const idx = Math.max(0, Math.min(state.cursorIndex, timeline.length - 1));
  state.cursorIndex = idx;
  return timeline[idx];
}

function getCurrentSpriteName() {
  return getCurrentEntry().sprite;
}

function getAnimReview(animId) {
  return state.review.animations[animId] || { status: "todo", notes: "" };
}

function getHatTransformOrNull(spriteName) {
  return state.hatAnchors[spriteName] || null;
}

function getEditableHatTransform(spriteName) {
  return state.hatAnchors[spriteName] || DEFAULT_HAT_TRANSFORM;
}

function setHatTransform(spriteName, patch) {
  const base = state.hatAnchors[spriteName]
    ? { ...state.hatAnchors[spriteName] }
    : { ...DEFAULT_HAT_TRANSFORM };
  const next = normalizeHatTransform({ ...base, ...patch });
  state.hatAnchors[spriteName] = next;
  markDirty();
  persistLocal();
  syncHatInspector();
  updateSidebarProgress();
  refreshFilmstripDots();
  renderAll();
}

function markDirty(isDirty = true) {
  state.dirty = isDirty;
  try {
    if (isDirty) localStorage.setItem(STORAGE_KEYS.unsaved, "1");
    else localStorage.removeItem(STORAGE_KEYS.unsaved);
  } catch {
    // Ignore quota errors
  }
  if (isDirty) {
    state.revision++;
    scheduleAutosave();
    el.saveStateBadge.textContent = "Modifiche locali";
    el.saveStateBadge.className = "pill pill-warn";
  } else {
    el.saveStateBadge.textContent = "Salvato su disco";
    el.saveStateBadge.className = "pill pill-ok";
  }
}

// --- Persistence & Export ---
function buildHatExportPayload() {
  const orderedFrames = {};
  for (const name of ALL_UNIQUE_FRAMES) {
    if (state.hatAnchors[name]) {
      const t = normalizeHatTransform(state.hatAnchors[name]);
      orderedFrames[name] = {
        visible: t.visible,
        layer: t.layer,
        x: round2(t.x),
        y: round2(t.y),
        rotation: round2(t.rotation),
        flipX: t.flipX,
        scaleX: round3(t.scaleX),
        scaleY: round3(t.scaleY),
        skewX: round2(t.skewX),
        clipBottom: round2(t.clipBottom),
      };
    }
  }
  return {
    schemaVersion: 1,
    exportedAt: new Date().toISOString(),
    canvas: {
      width: CANVAS.width,
      height: CANVAS.height,
      artPixelSize: CANVAS.artPixelSize,
      floorMargin: CANVAS.floorMargin,
      facing: "right",
      origin: "top-left",
    },
    hatPivot: {
      x: 0.5,
      y: 1.0,
      description: "Bottom-center of the hat base where it rests on Coco's head",
    },
    configuredCount: Object.keys(orderedFrames).length,
    totalFrames: ALL_UNIQUE_FRAMES.length,
    frames: orderedFrames,
  };
}

function round2(n) {
  return Math.round(n * 100) / 100;
}

function round3(n) {
  return Math.round(n * 1000) / 1000;
}

function persistLocal() {
  try {
    localStorage.setItem(STORAGE_KEYS.hats, JSON.stringify(buildHatExportPayload()));
    localStorage.setItem(STORAGE_KEYS.review, JSON.stringify(state.review));
  } catch {
    // Ignore quota errors
  }
}

function loadFromLocal() {
  try {
    const rawHats = localStorage.getItem(STORAGE_KEYS.hats);
    if (rawHats) {
      const parsed = JSON.parse(rawHats);
      if (parsed?.frames && typeof parsed.frames === "object") {
        for (const [k, v] of Object.entries(parsed.frames)) {
          if (ALL_UNIQUE_FRAMES.includes(k)) {
            state.hatAnchors[k] = normalizeHatTransform(v);
          }
        }
      }
    }
    const rawReview = localStorage.getItem(STORAGE_KEYS.review);
    if (rawReview) {
      const parsed = JSON.parse(rawReview);
      if (parsed && typeof parsed === "object") {
        state.review = {
          animations: parsed.animations || {},
          frames: parsed.frames || {},
        };
      }
    }
  } catch {
    // Ignore malformed storage
  }
}

const AUTOSAVE_DELAY_MS = 800;
let autosaveTimer = null;
let saving = Promise.resolve();

function scheduleAutosave() {
  clearTimeout(autosaveTimer);
  if (!state.diskLoaded) return;
  autosaveTimer = setTimeout(() => saveToDisk({ quiet: true }), AUTOSAVE_DELAY_MS);
}

// One at a time, so that an older save never lands after a newer one.
function saveToDisk({ quiet = false } = {}) {
  clearTimeout(autosaveTimer);
  saving = saving.then(() => writeToDisk(quiet));
  return saving;
}

async function writeToDisk(quiet) {
  persistLocal();
  const revision = state.revision;
  if (!state.serverAvailable) {
    showToast("Server non attivo: salvato in localStorage (usa Esporta JSON)");
    return;
  }
  try {
    const [r1, r2] = await Promise.all([
      fetch("/api/hat-anchors", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(buildHatExportPayload()),
      }),
      fetch("/api/review", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          schemaVersion: 1,
          exportedAt: new Date().toISOString(),
          ...state.review,
        }),
      }),
    ]);
    if (!r1.ok || !r2.ok) throw new Error("Errore HTTP durante il salvataggio");
    // Whatever was edited in the meantime has its own save on the way.
    if (state.revision === revision) markDirty(false);
    if (!quiet) showToast("Salvato in tools/animation-studio/data/");
  } catch (err) {
    showToast(`Errore salvataggio: ${err.message}`);
  }
}

function downloadJson(filename, obj) {
  const blob = new Blob([JSON.stringify(obj, null, 2) + "\n"], { type: "application/json" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function buildMarkdownReport() {
  const redo = [];
  const fix = [];
  const ok = [];
  const todo = [];

  for (const anim of ANIMATIONS) {
    const rev = getAnimReview(anim.id);
    const entry = { anim, rev };
    if (rev.status === "redo") redo.push(entry);
    else if (rev.status === "fix") fix.push(entry);
    else if (rev.status === "ok") ok.push(entry);
    else todo.push(entry);
  }

  const frameNotes = ALL_UNIQUE_FRAMES.filter((f) => (state.review.frames[f] || "").trim().length > 0);
  const lines = ["# Report revisione animazioni Coco", ""];

  lines.push(
    `Riepilogo: **${redo.length} da rifare**, **${fix.length} piccoli fix**, **${ok.length} OK**, **${todo.length} da rivedere** | Cappelli posizionati: **${Object.keys(state.hatAnchors).length}/${ALL_UNIQUE_FRAMES.length}**.`,
    ""
  );

  if (redo.length) {
    lines.push("## Da rifare");
    for (const { anim, rev } of redo) {
      const note = rev.notes?.trim() ? ` — ${rev.notes.trim()}` : "";
      lines.push(`- **${anim.name}** (\`${anim.id}\`)${note}`);
    }
    lines.push("");
  }

  if (fix.length) {
    lines.push("## Piccoli fix");
    for (const { anim, rev } of fix) {
      const note = rev.notes?.trim() ? ` — ${rev.notes.trim()}` : "";
      lines.push(`- **${anim.name}** (\`${anim.id}\`)${note}`);
    }
    lines.push("");
  }

  if (frameNotes.length) {
    lines.push("## Note su singoli frame");
    for (const f of frameNotes) {
      lines.push(`- \`${f}\`: ${state.review.frames[f].trim()}`);
    }
    lines.push("");
  }

  if (!redo.length && !fix.length && !frameNotes.length) {
    lines.push("_Nessuna animazione segnalata come da rifare o con note._");
  }

  return lines.join("\n");
}

// --- Sprite Loading ---
function spriteUrl(filename) {
  return state.serverAvailable ? `/sprites/${filename}` : `../../Assets/Sprites/${filename}`;
}

function loadImage(url) {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.onload = () => resolve(img);
    img.onerror = () => reject(new Error(`Impossibile caricare ${url}`));
    img.src = url;
  });
}

async function preloadAllSprites() {
  const tasks = ALL_UNIQUE_FRAMES.map(async (name) => {
    try {
      const img = await loadImage(spriteUrl(`${name}.png`));
      state.sprites.set(name, img);
    } catch {
      // Ignore missing sprite
    }
  });
  await Promise.all(tasks);
}

async function ensureLegacyHatImage(baseName) {
  if (state.legacyHats.has(baseName)) return state.legacyHats.get(baseName);
  if (state.availableLegacyHats.size > 0 && !state.availableLegacyHats.has(baseName)) return null;
  try {
    const img = await loadImage(spriteUrl(`${baseName}_hat.png`));
    state.legacyHats.set(baseName, img);
    return img;
  } catch {
    state.legacyHats.set(baseName, null);
    return null;
  }
}

// --- Rendering ---
function drawBackground(ctx, width, height, scale) {
  ctx.save();
  if (state.bg === "checker") {
    const cell = Math.max(6, Math.round(8 * scale));
    for (let y = 0; y < height; y += cell) {
      for (let x = 0; x < width; x += cell) {
        ctx.fillStyle = ((x / cell + y / cell) & 1) === 0 ? "#242934" : "#1c202a";
        ctx.fillRect(x, y, cell, cell);
      }
    }
  } else if (state.bg === "dark") {
    ctx.fillStyle = "#14171f";
    ctx.fillRect(0, 0, width, height);
  } else if (state.bg === "light") {
    ctx.fillStyle = "#e9edf5";
    ctx.fillRect(0, 0, width, height);
  } else if (state.bg === "window") {
    // Desktop wallpaper above the rim + macOS window titlebar starting exactly at FLOOR_Y
    const rimY = Math.round(FLOOR_Y * scale);
    const grad = ctx.createLinearGradient(0, 0, 0, rimY);
    grad.addColorStop(0, "#1c2740");
    grad.addColorStop(1, "#2a3b5c");
    ctx.fillStyle = grad;
    ctx.fillRect(0, 0, width, rimY);

    // Window body below rimY
    const padX = Math.round(14 * scale);
    const winW = width - padX * 2;
    const winH = height - rimY;
    ctx.fillStyle = "#262a33";
    ctx.beginPath();
    ctx.roundRect(padX, rimY, winW, winH + 12, [10, 10, 0, 0]);
    ctx.fill();

    // Rim highlight line
    ctx.strokeStyle = "rgba(255,255,255,0.22)";
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.moveTo(padX + 8, rimY + 0.5);
    ctx.lineTo(padX + winW - 8, rimY + 0.5);
    ctx.stroke();

    // Traffic lights
    const dotY = rimY + Math.min(winH * 0.5, Math.max(10, 11 * scale));
    const r = Math.max(3, 3.2 * scale);
    const colors = ["#ff5f57", "#febc2e", "#28c840"];
    colors.forEach((c, i) => {
      ctx.fillStyle = c;
      ctx.beginPath();
      ctx.arc(padX + 16 + i * (r * 3.1), dotY, r, 0, Math.PI * 2);
      ctx.fill();
    });
  }
  ctx.restore();
}

function compositeFrameToCanvas(targetCtx, spriteName, { includeHat = true, tintColor = null } = {}) {
  targetCtx.clearRect(0, 0, CANVAS.width, CANVAS.height);
  targetCtx.imageSmoothingEnabled = false;

  const spriteImg = state.sprites.get(spriteName);
  const hatTransform = getHatTransformOrNull(spriteName);
  const hatAsset = getActiveHatAsset();
  const shouldDrawHat = includeHat && state.showHat && hatTransform && hatTransform.visible;

  targetCtx.save();
  if (state.flipCoco) {
    targetCtx.translate(CANVAS.width, 0);
    targetCtx.scale(-1, 1);
  }

  if (shouldDrawHat && hatTransform.layer === "below") {
    drawHatLayer(targetCtx, hatAsset, hatTransform, 1.0);
  }
  if (spriteImg) {
    targetCtx.drawImage(spriteImg, 0, 0, CANVAS.width, CANVAS.height);
  }
  if (shouldDrawHat && hatTransform.layer === "above") {
    drawHatLayer(targetCtx, hatAsset, hatTransform, 1.0);
  }
  targetCtx.restore();

  if (tintColor) {
    targetCtx.save();
    targetCtx.globalCompositeOperation = "source-atop";
    targetCtx.fillStyle = tintColor;
    targetCtx.fillRect(0, 0, CANVAS.width, CANVAS.height);
    targetCtx.restore();
  }
}

function renderStage() {
  const z = state.zoom;
  const w = CANVAS.width * z;
  const h = CANVAS.height * z;
  if (el.stageCanvas.width !== w || el.stageCanvas.height !== h) {
    el.stageCanvas.width = w;
    el.stageCanvas.height = h;
  }

  stageCtx.imageSmoothingEnabled = false;
  drawBackground(stageCtx, w, h, z);

  // Optional 2x art pixel grid
  if (state.showGrid && z >= 2) {
    stageCtx.save();
    stageCtx.strokeStyle = state.bg === "light" ? "rgba(0,0,0,0.08)" : "rgba(255,255,255,0.06)";
    stageCtx.lineWidth = 1;
    const step = CANVAS.artPixelSize * z;
    stageCtx.beginPath();
    for (let x = step; x < w; x += step) {
      stageCtx.moveTo(x + 0.5, 0);
      stageCtx.lineTo(x + 0.5, h);
    }
    for (let y = step; y < h; y += step) {
      stageCtx.moveTo(0, y + 0.5);
      stageCtx.lineTo(w, y + 0.5);
    }
    stageCtx.stroke();
    stageCtx.restore();
  }

  const timeline = getTimeline();
  const entry = getCurrentEntry();
  const spriteName = entry.sprite;

  // Onion skinning (previous in red, next in cyan)
  if (state.showOnion && timeline.length > 1) {
    const prevIdx = (state.cursorIndex - 1 + timeline.length) % timeline.length;
    const nextIdx = (state.cursorIndex + 1) % timeline.length;

    if (timeline[prevIdx].sprite !== spriteName) {
      compositeFrameToCanvas(onionCtx, timeline[prevIdx].sprite, {
        includeHat: true,
        tintColor: "rgba(255, 85, 95, 0.55)",
      });
      stageCtx.save();
      stageCtx.globalAlpha = 0.28;
      stageCtx.imageSmoothingEnabled = false;
      stageCtx.drawImage(onionCanvas, 0, 0, w, h);
      stageCtx.restore();
    }

    if (timeline[nextIdx].sprite !== spriteName) {
      compositeFrameToCanvas(onionCtx, timeline[nextIdx].sprite, {
        includeHat: true,
        tintColor: "rgba(70, 175, 255, 0.55)",
      });
      stageCtx.save();
      stageCtx.globalAlpha = 0.26;
      stageCtx.imageSmoothingEnabled = false;
      stageCtx.drawImage(onionCanvas, 0, 0, w, h);
      stageCtx.restore();
    }
  }

  // Legacy _hat.png reference ghost
  if (state.showLegacyHat) {
    const legacy = state.legacyHats.get(spriteName);
    if (legacy) {
      stageCtx.save();
      stageCtx.globalAlpha = 0.42;
      stageCtx.imageSmoothingEnabled = false;
      if (state.flipCoco) {
        stageCtx.translate(w, 0);
        stageCtx.scale(-1, 1);
      }
      stageCtx.drawImage(legacy, 0, 0, w, h);
      stageCtx.restore();
    } else if (!state.legacyHats.has(spriteName)) {
      ensureLegacyHatImage(spriteName).then((img) => {
        if (img && state.showLegacyHat) renderStage();
      });
    }
  }

  // Main composited frame
  compositeFrameToCanvas(compCtx, spriteName, { includeHat: true });
  stageCtx.save();
  stageCtx.imageSmoothingEnabled = false;
  stageCtx.drawImage(compCanvas, 0, 0, w, h);
  stageCtx.restore();

  // Guides: floor/rim line + hat pivot crosshair + rotation handle
  if (state.showGuides) {
    stageCtx.save();
    // Floor / Perch rim line at y = 142
    const fy = FLOOR_Y * z;
    stageCtx.strokeStyle = "rgba(103, 214, 70, 0.55)";
    stageCtx.setLineDash([5, 4]);
    stageCtx.lineWidth = 1;
    stageCtx.beginPath();
    stageCtx.moveTo(0, fy + 0.5);
    stageCtx.lineTo(w, fy + 0.5);
    stageCtx.stroke();
    stageCtx.setLineDash([]);

    const t = getHatTransformOrNull(spriteName);
    if (state.showHat && t && t.visible) {
      const { px, py, handleX, handleY } = getGizmoPoints(t, z);

      // Rotation stem
      stageCtx.strokeStyle = "rgba(76, 141, 255, 0.9)";
      stageCtx.lineWidth = 1.5;
      stageCtx.beginPath();
      stageCtx.moveTo(px, py);
      stageCtx.lineTo(handleX, handleY);
      stageCtx.stroke();

      // Rotation handle knob
      stageCtx.fillStyle = "#4c8dff";
      stageCtx.strokeStyle = "#ffffff";
      stageCtx.lineWidth = 1.5;
      stageCtx.beginPath();
      stageCtx.arc(handleX, handleY, 5.5, 0, Math.PI * 2);
      stageCtx.fill();
      stageCtx.stroke();

      // Pivot crosshair
      stageCtx.strokeStyle = "#ffdd57";
      stageCtx.lineWidth = 1.5;
      stageCtx.beginPath();
      stageCtx.moveTo(px - 6, py);
      stageCtx.lineTo(px + 6, py);
      stageCtx.moveTo(px, py - 6);
      stageCtx.lineTo(px, py + 6);
      stageCtx.stroke();

      stageCtx.fillStyle = "#111318";
      stageCtx.beginPath();
      stageCtx.arc(px, py, 2.5, 0, Math.PI * 2);
      stageCtx.fill();
    }
    stageCtx.restore();
  }
}

function getGizmoPoints(t, zoom) {
  const hatAsset = getActiveHatAsset();
  const displayX = state.flipCoco ? CANVAS.width - t.x : t.x;
  const displayRotDeg = state.flipCoco ? -t.rotation : t.rotation;
  const px = displayX * zoom;
  const py = t.y * zoom;

  const stemLen = Math.max(24, (hatAsset.height * (t.scaleY || 1) + 10) * zoom);
  const rad = ((displayRotDeg - 90) * Math.PI) / 180;
  const handleX = px + Math.cos(rad) * stemLen;
  const handleY = py + Math.sin(rad) * stemLen;
  return { px, py, handleX, handleY };
}

function renderRealPreview() {
  if (!state.showRealPreview) return;
  const w = el.realPreviewCanvas.width;
  const h = el.realPreviewCanvas.height;
  realCtx.imageSmoothingEnabled = false;
  drawBackground(realCtx, w, h, CANVAS.pointsPerPixel);
  // compCanvas already holds the current frame composited
  realCtx.drawImage(compCanvas, 0, 0, w, h);
}

function updateCurrentBadge() {
  const timeline = getTimeline();
  const entry = getCurrentEntry();
  const idxLabel = `${state.cursorIndex + 1}/${timeline.length}`;
  let prefix = "";
  if (entry.role === "before") prefix = "[PRIMA] ";
  else if (entry.role === "after") prefix = "[DOPO] ";
  el.currentFrameBadge.textContent = `${prefix}${entry.sprite} (${idxLabel})`;
}

function renderAll() {
  renderStage();
  renderRealPreview();
  updateCurrentBadge();
  highlightActiveFilmCard();
}

// --- Stage Mouse Interaction (Drag Move / Rotate Hat) ---
function stagePointerCoords(evt) {
  const rect = el.stageCanvas.getBoundingClientRect();
  const scaleX = el.stageCanvas.width / rect.width;
  const scaleY = el.stageCanvas.height / rect.height;
  const sx = (evt.clientX - rect.left) * scaleX;
  const sy = (evt.clientY - rect.top) * scaleY;
  return { sx, sy, cx: sx / state.zoom, cy: sy / state.zoom };
}

el.stageCanvas.addEventListener("pointerdown", (evt) => {
  if (!state.showHat) return;
  const spriteName = getCurrentSpriteName();
  const t = getHatTransformOrNull(spriteName);
  const { sx, sy, cx, cy } = stagePointerCoords(evt);

  // Pause when directly editing on canvas
  if (state.playing) setPlaying(false);

  if (t && t.visible && state.showGuides) {
    const { handleX, handleY } = getGizmoPoints(t, state.zoom);
    if (Math.hypot(sx - handleX, sy - handleY) <= 12) {
      state.drag = { mode: "rotate", spriteName };
      el.stageCanvas.setPointerCapture(evt.pointerId);
      return;
    }
  }

  // Start moving the hat (auto-initializes if frame wasn't configured yet!)
  const canonicalX = state.flipCoco ? CANVAS.width - cx : cx;
  const startTransform = t || {
    ...DEFAULT_HAT_TRANSFORM,
    x: snapCoord(canonicalX, evt.shiftKey),
    y: snapCoord(cy, evt.shiftKey),
  };

  if (!t) {
    setHatTransform(spriteName, startTransform);
  }

  state.drag = {
    mode: "move",
    spriteName,
    offsetX: startTransform.x - canonicalX,
    offsetY: startTransform.y - cy,
  };
  el.stageCanvas.setPointerCapture(evt.pointerId);
});

el.stageCanvas.addEventListener("pointermove", (evt) => {
  const { sx, sy, cx, cy } = stagePointerCoords(evt);

  if (!state.drag) {
    // Hover cursor feedback
    const t = getHatTransformOrNull(getCurrentSpriteName());
    if (state.showHat && state.showGuides && t && t.visible) {
      const { handleX, handleY } = getGizmoPoints(t, state.zoom);
      if (Math.hypot(sx - handleX, sy - handleY) <= 12) {
        el.stageCanvas.style.cursor = "grab";
        return;
      }
    }
    el.stageCanvas.style.cursor = state.showHat ? "move" : "default";
    return;
  }

  const { mode, spriteName } = state.drag;
  const t = getEditableHatTransform(spriteName);

  if (mode === "rotate") {
    const displayX = state.flipCoco ? CANVAS.width - t.x : t.x;
    const dx = cx - displayX;
    const dy = cy - t.y;
    let deg = (Math.atan2(dy, dx) * 180) / Math.PI + 90;
    while (deg > 180) deg -= 360;
    while (deg < -180) deg += 360;
    if (state.flipCoco) deg = -deg;
    deg = evt.shiftKey ? Math.round(deg / 5) * 5 : Math.round(deg);
    setHatTransform(spriteName, { rotation: deg });
  } else if (mode === "move") {
    const canonicalX = state.flipCoco ? CANVAS.width - cx : cx;
    const rawX = Math.max(0, Math.min(CANVAS.width, canonicalX + state.drag.offsetX));
    const rawY = Math.max(0, Math.min(CANVAS.height, cy + state.drag.offsetY));
    setHatTransform(spriteName, {
      x: snapCoord(rawX, evt.shiftKey),
      y: snapCoord(rawY, evt.shiftKey),
    });
  }
});

el.stageCanvas.addEventListener("pointerup", () => {
  state.drag = null;
});

function snapCoord(val, fineOverride) {
  const useSnap = state.snapGrid && !fineOverride;
  return useSnap ? Math.round(val / CANVAS.artPixelSize) * CANVAS.artPixelSize : Math.round(val);
}

// --- Playback Loop ---
function setPlaying(shouldPlay) {
  state.playing = shouldPlay;
  el.btnPlayPause.textContent = shouldPlay ? "⏸" : "▶";
  state.lastTickTs = null;
  if (shouldPlay) {
    const timeline = getTimeline();
    if (state.playbackMode === "context_once" && state.cursorIndex >= timeline.length - 1) {
      state.cursorIndex = 0;
      state.elapsedInEntryMs = 0;
    }
    requestAnimationFrame(tickLoop);
  }
}

function tickLoop(ts) {
  if (!state.playing) return;
  if (state.lastTickTs == null) {
    state.lastTickTs = ts;
    requestAnimationFrame(tickLoop);
    return;
  }

  const dt = Math.min(100, ts - state.lastTickTs) * state.speed;
  state.lastTickTs = ts;
  state.elapsedInEntryMs += dt;

  const timeline = getTimeline();
  let advanced = false;

  while (timeline.length > 0) {
    const cur = timeline[state.cursorIndex] || timeline[0];
    if (state.elapsedInEntryMs < cur.durationMs) break;
    state.elapsedInEntryMs -= cur.durationMs;
    advanced = true;

    if (state.cursorIndex + 1 < timeline.length) {
      state.cursorIndex += 1;
    } else if (state.playbackMode === "context_once") {
      state.cursorIndex = timeline.length - 1;
      state.elapsedInEntryMs = 0;
      setPlaying(false);
      break;
    } else {
      state.cursorIndex = 0;
    }
  }

  if (advanced) {
    syncHatInspector();
    syncFrameNotes();
    renderAll();
  }

  if (state.playing) {
    requestAnimationFrame(tickLoop);
  }
}

function jumpToIndex(idx) {
  const timeline = getTimeline();
  if (timeline.length === 0) return;
  state.cursorIndex = ((idx % timeline.length) + timeline.length) % timeline.length;
  state.elapsedInEntryMs = 0;
  syncHatInspector();
  syncFrameNotes();
  renderAll();
}

// --- Filmstrip ---
function buildFilmstrip() {
  const timeline = getTimeline();
  el.filmstrip.innerHTML = "";

  timeline.forEach((entry, idx) => {
    const card = document.createElement("button");
    card.className = "film-card";
    if (entry.role === "before") card.classList.add("role-before");
    if (entry.role === "after") card.classList.add("role-after");
    if (idx === state.cursorIndex) card.classList.add("active");
    card.dataset.index = String(idx);
    card.dataset.sprite = entry.sprite;

    if (entry.role === "before" || entry.role === "after") {
      const tag = document.createElement("span");
      tag.className = `film-role-tag ${entry.role === "before" ? "tag-before" : "tag-after"}`;
      tag.textContent = entry.role === "before" ? "PRIMA" : "DOPO";
      card.appendChild(tag);
    }

    const dot = document.createElement("span");
    dot.className = "film-hat-dot";
    card.appendChild(dot);

    const thumb = document.createElement("canvas");
    thumb.className = "film-thumb";
    thumb.width = 78;
    thumb.height = 62;
    drawThumb(thumb, entry.sprite);
    card.appendChild(thumb);

    const label = document.createElement("span");
    label.className = "film-label";
    label.textContent = entry.sprite;
    card.appendChild(label);

    card.addEventListener("click", () => {
      if (state.playing) setPlaying(false);
      jumpToIndex(idx);
    });

    el.filmstrip.appendChild(card);
  });

  refreshFilmstripDots();
}

function drawThumb(canvas, spriteName) {
  const ctx = canvas.getContext("2d");
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  ctx.imageSmoothingEnabled = false;
  const img = state.sprites.get(spriteName);
  if (!img) return;

  // Crop loosely around the active area so Coco looks big in the thumbnail
  const sx = 34;
  const sy = 26;
  const sw = 140;
  const sh = 128;
  ctx.drawImage(img, sx, sy, sw, sh, 4, 2, canvas.width - 8, canvas.height - 4);
}

function refreshFilmstripDots() {
  const cards = el.filmstrip.querySelectorAll(".film-card");
  cards.forEach((card) => {
    const sprite = card.dataset.sprite;
    const dot = card.querySelector(".film-hat-dot");
    if (!dot) return;
    const t = getHatTransformOrNull(sprite);
    dot.className = "film-hat-dot";
    if (t) {
      dot.classList.add(t.visible ? "configured" : "hidden-hat");
    }
  });
}

function highlightActiveFilmCard() {
  const cards = el.filmstrip.querySelectorAll(".film-card");
  cards.forEach((card, i) => {
    const isActive = i === state.cursorIndex;
    card.classList.toggle("active", isActive);
    if (isActive && !state.playing) {
      card.scrollIntoView({ behavior: "smooth", block: "nearest", inline: "nearest" });
    }
  });
}

// --- Sidebar ---
function updateSidebarProgress() {
  const doneCount = Object.keys(state.hatAnchors).length;
  const total = ALL_UNIQUE_FRAMES.length;
  el.hatProgressText.textContent = `${doneCount} / ${total}`;
  el.hatProgressFill.style.width = `${Math.round((doneCount / total) * 100)}%`;

  let ok = 0,
    fix = 0,
    redo = 0,
    todo = 0;
  for (const a of ANIMATIONS) {
    const s = getAnimReview(a.id).status;
    if (s === "ok") ok++;
    else if (s === "fix") fix++;
    else if (s === "redo") redo++;
    else todo++;
  }
  el.reviewSummary.innerHTML = `
    <span class="pill pill-bad">${redo} rifare</span>
    <span class="pill pill-warn">${fix} fix</span>
    <span class="pill pill-ok">${ok} OK</span>
    <span class="pill pill-muted">${todo} todo</span>
  `;

  renderSidebarList();
}

function renderSidebarList() {
  const q = state.sidebarSearch.trim().toLowerCase();
  const filter = state.sidebarFilter;
  el.sidebarList.innerHTML = "";

  if (state.sidebarTab === "animations") {
    const byCategory = new Map();
    for (const anim of ANIMATIONS) {
      if (q && !anim.name.toLowerCase().includes(q) && !anim.id.includes(q) && !anim.frames.some((f) => f.includes(q))) {
        continue;
      }
      const rev = getAnimReview(anim.id);
      const uniqueFrames = [...new Set(anim.frames)];
      const done = uniqueFrames.filter((f) => Boolean(state.hatAnchors[f])).length;

      if (filter === "flagged" && rev.status !== "redo" && rev.status !== "fix") continue;
      if (filter === "todo_review" && rev.status !== "todo") continue;
      if (filter === "hat_missing" && done === uniqueFrames.length) continue;
      if (filter === "hat_done" && done < uniqueFrames.length) continue;

      if (!byCategory.has(anim.category)) byCategory.set(anim.category, []);
      byCategory.get(anim.category).push({ anim, rev, done, total: uniqueFrames.length });
    }

    for (const [cat, items] of byCategory.entries()) {
      const hdr = document.createElement("div");
      hdr.className = "group-header";
      hdr.textContent = cat;
      el.sidebarList.appendChild(hdr);

      for (const { anim, rev, done, total } of items) {
        const btn = document.createElement("button");
        btn.className = `list-item ${anim.id === state.selectedAnimId ? "active" : ""}`;
        const hatClass = done === total ? "done" : done > 0 ? "partial" : "";
        btn.innerHTML = `
          <span class="list-item-left">
            <span class="status-dot dot-${rev.status}"></span>
            <span class="list-item-name">${anim.name}</span>
          </span>
          <span class="list-item-badges">
            <span class="mini-pill ${hatClass}" title="Cappelli configurati su questa animazione">${done}/${total}</span>
          </span>
        `;
        btn.addEventListener("click", () => selectAnimation(anim.id));
        el.sidebarList.appendChild(btn);
      }
    }
  } else {
    // Unique frames mode (all 79 plain sprites)
    for (const group of SPRITE_FAMILIES) {
      const matching = group.frames.filter((name) => {
        if (q && !name.toLowerCase().includes(q) && !group.label.toLowerCase().includes(q)) return false;
        const hasHat = Boolean(state.hatAnchors[name]);
        const hasNote = Boolean((state.review.frames[name] || "").trim());
        if (filter === "flagged" && !hasNote) return false;
        if (filter === "hat_missing" && hasHat) return false;
        if (filter === "hat_done" && !hasHat) return false;
        return true;
      });
      if (!matching.length) continue;

      const hdr = document.createElement("div");
      hdr.className = "group-header";
      hdr.textContent = group.label;
      el.sidebarList.appendChild(hdr);

      for (const name of matching) {
        const t = getHatTransformOrNull(name);
        const hasNote = Boolean((state.review.frames[name] || "").trim());
        const btn = document.createElement("button");
        btn.className = `list-item ${name === state.selectedUniqueFrame ? "active" : ""}`;
        const dotClass = t ? (t.visible ? "dot-ok" : "dot-fix") : "dot-todo";
        btn.innerHTML = `
          <span class="list-item-left">
            <span class="status-dot ${dotClass}"></span>
            <span class="list-item-name"><code>${name}</code></span>
          </span>
          <span class="list-item-badges">
            ${hasNote ? '<span class="mini-pill partial">nota</span>' : ""}
          </span>
        `;
        btn.addEventListener("click", () => selectUniqueFrame(name));
        el.sidebarList.appendChild(btn);
      }
    }
  }
}

// --- Selection & Inspector Sync ---
function selectAnimation(animId) {
  state.selectedAnimId = animId;
  state.fpsOverride = null;
  state.contextPresetIdx = 0;
  state.beforeOverride = null;
  state.afterOverride = null;
  state.cursorIndex = 0;
  state.elapsedInEntryMs = 0;

  syncContextInspector();
  syncReviewInspector();
  syncHatInspector();
  syncFrameNotes();
  buildFilmstrip();
  renderSidebarList();
  renderAll();
}

function selectUniqueFrame(spriteName) {
  state.selectedUniqueFrame = spriteName;
  state.cursorIndex = 0;
  state.elapsedInEntryMs = 0;
  if (state.playing) setPlaying(false);

  syncHatInspector();
  syncFrameNotes();
  buildFilmstrip();
  renderSidebarList();
  renderAll();
}

function syncContextInspector() {
  const isAnimMode = state.sidebarTab === "animations";
  el.contextCard.classList.toggle("hidden", !isAnimMode);
  el.animReviewBlock.classList.toggle("hidden", !isAnimMode);
  // They change a whole animation, and in the frames tab none is on screen.
  el.btnApplyAllAnim.classList.toggle("hidden", !isAnimMode);
  el.btnInterpolateAnim.classList.toggle("hidden", !isAnimMode);
  if (!isAnimMode) return;

  const anim = getSelectedAnimation();
  el.animMetaPill.textContent = `${anim.fps} fps • ${anim.loops ? "loop" : "one-shot"}`;
  el.animNotesText.textContent = anim.notes;
  el.fpsInput.value = String(getEffectiveFps());

  // Populate context presets
  el.contextPresetSelect.innerHTML = "";
  anim.contexts.forEach((c, idx) => {
    const opt = document.createElement("option");
    opt.value = String(idx);
    opt.textContent = c.label;
    el.contextPresetSelect.appendChild(opt);
  });
  el.contextPresetSelect.value = String(state.contextPresetIdx);

  const preset = anim.contexts[state.contextPresetIdx] || anim.contexts[0];
  const beforeArr = state.beforeOverride !== null ? state.beforeOverride : preset?.before || [];
  const afterArr = state.afterOverride !== null ? state.afterOverride : preset?.after || [];

  el.beforeFrameSelect.value = beforeArr.length === 1 ? beforeArr[0] : beforeArr.length === 0 ? "" : "__multi__";
  el.afterFrameSelect.value = afterArr.length === 1 ? afterArr[0] : afterArr.length === 0 ? "" : "__multi__";
  el.contextHoldRange.value = String(state.contextHoldMs);
  el.contextHoldLabel.textContent = `${state.contextHoldMs} ms`;
}

function syncHatInspector() {
  const spriteName = getCurrentSpriteName();
  const existing = getHatTransformOrNull(spriteName);
  const t = existing || DEFAULT_HAT_TRANSFORM;

  el.hatSpriteName.textContent = spriteName;
  if (existing) {
    el.hatStatusPill.textContent = existing.visible ? "Configurato" : "Nascosto";
    el.hatStatusPill.className = existing.visible ? "pill pill-ok" : "pill pill-warn";
  } else {
    el.hatStatusPill.textContent = "Non configurato";
    el.hatStatusPill.className = "pill pill-warn";
  }

  el.layerButtons.querySelectorAll("button").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.layer === t.layer);
  });

  const show = (input, value) => {
    if (input !== fieldBeingTyped) input.value = value;
  };
  el.hatVisible.checked = t.visible;
  el.hatFlipX.checked = t.flipX;
  el.hatSnapGrid.checked = state.snapGrid;
  show(el.hatX, String(round2(t.x)));
  show(el.hatY, String(round2(t.y)));
  show(el.hatRotRange, String(Math.round(t.rotation)));
  show(el.hatRotNum, String(round2(t.rotation)));
  show(el.hatScaleXRange, String(t.scaleX));
  show(el.hatScaleXNum, String(round2(t.scaleX)));
  show(el.hatScaleYRange, String(t.scaleY));
  show(el.hatScaleYNum, String(round2(t.scaleY)));
  show(el.hatSkewRange, String(Math.round(t.skewX)));
  show(el.hatSkewNum, String(round2(t.skewX)));
  show(el.hatClipRange, String(Math.round(t.clipBottom)));
  show(el.hatClipNum, String(round2(t.clipBottom)));
}

function syncReviewInspector() {
  const anim = getSelectedAnimation();
  const rev = getAnimReview(anim.id);
  el.reviewStatusButtons.querySelectorAll("button").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.status === rev.status);
  });
  el.animReviewNotes.value = rev.notes || "";
}

function syncFrameNotes() {
  const spriteName = getCurrentSpriteName();
  el.noteSpriteName.textContent = spriteName;
  el.frameReviewNotes.value = state.review.frames[spriteName] || "";
}

function populateSpriteDropdowns() {
  const selects = [el.beforeFrameSelect, el.afterFrameSelect];
  for (const sel of selects) {
    sel.innerHTML = "";
    const noneOpt = document.createElement("option");
    noneOpt.value = "";
    noneOpt.textContent = "(Nessuno)";
    sel.appendChild(noneOpt);

    const multiOpt = document.createElement("option");
    multiOpt.value = "__multi__";
    multiOpt.textContent = "(Sequenza preset)";
    multiOpt.disabled = true;
    sel.appendChild(multiOpt);

    for (const name of ALL_UNIQUE_FRAMES) {
      const opt = document.createElement("option");
      opt.value = name;
      opt.textContent = name;
      sel.appendChild(opt);
    }
  }
}

function populateHatPresets() {
  el.hatPresetSelect.innerHTML = "";
  for (const hat of state.hats) {
    const opt = document.createElement("option");
    opt.value = hat.id;
    opt.textContent = hat.label;
    el.hatPresetSelect.appendChild(opt);
  }
  el.hatPresetSelect.value = state.activeHatId;
  el.customPivotRow.classList.toggle("hidden", state.activeHatId !== "custom");
}

// --- Event Wiring ---
// The field being typed in. It is left alone until the human is done with it: writing the
// value back after every key would eat a half-typed "-18" or "0.5".
let fieldBeingTyped = null;

function bindNumber(input, apply) {
  input.addEventListener("input", () => {
    // Empty is what a number field says while it holds nothing, or only a minus sign.
    if (input.value.trim() === "") return;
    const num = Number(input.value);
    if (!Number.isFinite(num)) return;
    fieldBeingTyped = input.type === "number" ? input : null;
    try {
      apply(num);
    } finally {
      fieldBeingTyped = null;
    }
  });
  input.addEventListener("blur", syncHatInspector);
}

// Controls of the hat card that do not change the frame on screen.
const NOT_FRAME_EDITS = "#hatPresetSelect, #inputCustomHat, .btn-file, #customPivotRow, #hatSnapGrid, #hatLockScale";
const FRAME_EDIT_KEYS = new Set([
  "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "[", "{", "]", "}",
  "z", "Z", "h", "H", "f", "F", "i", "I", "p", "P",
]);

/** An edit belongs to one frame, so the animation stops on it before the edit begins. */
function pauseToEditFrame(evt) {
  if (!state.playing || !evt.target.closest("input, button, textarea")) return;
  if (!evt.target.closest(NOT_FRAME_EDITS)) setPlaying(false);
}

function bindEvents() {
  // Topbar actions
  el.btnSaveDisk.addEventListener("click", () => saveToDisk());
  el.btnExportHats.addEventListener("click", () => {
    downloadJson("coco-hat-anchors.json", buildHatExportPayload());
    showToast("Esportato coco-hat-anchors.json");
  });
  el.btnExportReview.addEventListener("click", () => {
    downloadJson("coco-animation-review.json", {
      schemaVersion: 1,
      exportedAt: new Date().toISOString(),
      ...state.review,
    });
    showToast("Esportato coco-animation-review.json");
  });
  el.btnCopyReport.addEventListener("click", async () => {
    const md = buildMarkdownReport();
    try {
      await navigator.clipboard.writeText(md);
      showToast("Report Markdown copiato negli appunti!");
    } catch {
      downloadJson("coco-review-report.md", md);
      showToast("Appunti non disponibili: report salvato.");
    }
  });
  el.inputImportJson.addEventListener("change", async (evt) => {
    const file = evt.target.files?.[0];
    if (!file) return;
    try {
      const parsed = JSON.parse(await file.text());
      // Reviews first: they carry a `frames` object too, holding notes, not anchors.
      if (parsed?.animations && typeof parsed.animations === "object") {
        state.review = {
          animations: parsed.animations,
          frames: parsed.frames || {},
        };
        markDirty();
        persistLocal();
        syncReviewInspector();
        syncFrameNotes();
        updateSidebarProgress();
        showToast("Importate note di revisione!");
      } else if (parsed?.frames && typeof parsed.frames === "object") {
        let count = 0;
        for (const [k, v] of Object.entries(parsed.frames)) {
          if (ALL_UNIQUE_FRAMES.includes(k) && v && typeof v === "object") {
            state.hatAnchors[k] = normalizeHatTransform(v);
            count++;
          }
        }
        markDirty();
        persistLocal();
        syncHatInspector();
        updateSidebarProgress();
        refreshFilmstripDots();
        renderAll();
        showToast(`Importati ${count} ancoraggi cappello!`);
      } else {
        showToast("Formato JSON non riconosciuto.");
      }
    } catch (err) {
      showToast(`Errore importazione: ${err.message}`);
    } finally {
      evt.target.value = "";
    }
  });

  // Sidebar tabs & filters
  el.tabAnimations.addEventListener("click", () => {
    state.sidebarTab = "animations";
    el.tabAnimations.classList.add("active");
    el.tabFrames.classList.remove("active");
    state.cursorIndex = 0;
    syncContextInspector();
    syncReviewInspector();
    syncHatInspector();
    syncFrameNotes();
    buildFilmstrip();
    renderSidebarList();
    renderAll();
  });
  el.tabFrames.addEventListener("click", () => {
    state.sidebarTab = "frames";
    el.tabFrames.classList.add("active");
    el.tabAnimations.classList.remove("active");
    if (state.playing) setPlaying(false);
    state.selectedUniqueFrame = getCurrentSpriteName();
    state.cursorIndex = 0;
    syncContextInspector();
    syncHatInspector();
    syncFrameNotes();
    buildFilmstrip();
    renderSidebarList();
    renderAll();
  });
  el.sidebarFilter.addEventListener("change", () => {
    state.sidebarFilter = el.sidebarFilter.value;
    renderSidebarList();
  });
  el.sidebarSearch.addEventListener("input", () => {
    state.sidebarSearch = el.sidebarSearch.value;
    renderSidebarList();
  });

  // Stage toolbar
  el.zoomButtons.addEventListener("click", (evt) => {
    const btn = evt.target.closest("button[data-zoom]");
    if (!btn) return;
    state.zoom = Number(btn.dataset.zoom);
    el.zoomButtons.querySelectorAll("button").forEach((b) => b.classList.toggle("active", b === btn));
    renderStage();
  });
  el.bgSelect.addEventListener("change", () => {
    state.bg = el.bgSelect.value;
    renderAll();
  });

  const wireToggle = (button, key, after) => {
    button.addEventListener("click", () => {
      state[key] = !state[key];
      button.classList.toggle("active", state[key]);
      if (after) after();
      renderAll();
    });
  };
  wireToggle(el.toggleHat, "showHat");
  wireToggle(el.toggleFlipCoco, "flipCoco");
  wireToggle(el.toggleGrid, "showGrid");
  wireToggle(el.toggleGuides, "showGuides");
  wireToggle(el.toggleOnion, "showOnion");
  wireToggle(el.toggleLegacyHat, "showLegacyHat", () => {
    if (state.showLegacyHat) ensureLegacyHatImage(getCurrentSpriteName()).then(() => renderStage());
  });
  wireToggle(el.toggleRealPreview, "showRealPreview", () => {
    el.realPreviewBox.classList.toggle("hidden", !state.showRealPreview);
  });

  // Player controls
  el.playbackModeButtons.addEventListener("click", (evt) => {
    const btn = evt.target.closest("button[data-mode]");
    if (!btn) return;
    state.playbackMode = btn.dataset.mode;
    el.playbackModeButtons.querySelectorAll("button").forEach((b) => b.classList.toggle("active", b === btn));
    state.cursorIndex = 0;
    state.elapsedInEntryMs = 0;
    buildFilmstrip();
    syncHatInspector();
    syncFrameNotes();
    renderAll();
  });
  el.btnPlayPause.addEventListener("click", () => setPlaying(!state.playing));
  el.btnFirst.addEventListener("click", () => {
    if (state.playing) setPlaying(false);
    jumpToIndex(0);
  });
  el.btnPrev.addEventListener("click", () => {
    if (state.playing) setPlaying(false);
    jumpToIndex(state.cursorIndex - 1);
  });
  el.btnNext.addEventListener("click", () => {
    if (state.playing) setPlaying(false);
    jumpToIndex(state.cursorIndex + 1);
  });
  el.btnLast.addEventListener("click", () => {
    if (state.playing) setPlaying(false);
    jumpToIndex(getTimeline().length - 1);
  });
  el.speedButtons.addEventListener("click", (evt) => {
    const btn = evt.target.closest("button[data-speed]");
    if (!btn) return;
    state.speed = Number(btn.dataset.speed);
    el.speedButtons.querySelectorAll("button").forEach((b) => b.classList.toggle("active", b === btn));
  });
  el.fpsInput.addEventListener("change", () => {
    const v = Number(el.fpsInput.value);
    if (Number.isFinite(v) && v >= 0.5 && v <= 60) {
      state.fpsOverride = v;
    }
  });
  el.btnResetFps.addEventListener("click", () => {
    state.fpsOverride = null;
    el.fpsInput.value = String(getSelectedAnimation().fps);
  });

  // Context controls
  el.contextPresetSelect.addEventListener("change", () => {
    state.contextPresetIdx = Number(el.contextPresetSelect.value);
    state.beforeOverride = null;
    state.afterOverride = null;
    state.cursorIndex = 0;
    syncContextInspector();
    buildFilmstrip();
    renderAll();
  });
  el.beforeFrameSelect.addEventListener("change", () => {
    const val = el.beforeFrameSelect.value;
    state.beforeOverride = val ? [val] : [];
    state.cursorIndex = 0;
    buildFilmstrip();
    renderAll();
  });
  el.afterFrameSelect.addEventListener("change", () => {
    const val = el.afterFrameSelect.value;
    state.afterOverride = val ? [val] : [];
    buildFilmstrip();
    renderAll();
  });
  el.contextHoldRange.addEventListener("input", () => {
    state.contextHoldMs = Number(el.contextHoldRange.value);
    el.contextHoldLabel.textContent = `${state.contextHoldMs} ms`;
  });

  // Hat controls
  for (const area of [el.hatSpriteName.closest(".card"), el.frameReviewNotes]) {
    // Captured, so that it has stopped before the control's own handler runs.
    for (const type of ["pointerdown", "focusin", "click", "input"]) {
      area.addEventListener(type, pauseToEditFrame, true);
    }
  }
  el.hatPresetSelect.addEventListener("change", () => {
    state.activeHatId = el.hatPresetSelect.value;
    el.customPivotRow.classList.toggle("hidden", state.activeHatId !== "custom");
    renderAll();
  });
  el.inputCustomHat.addEventListener("change", async (evt) => {
    const file = evt.target.files?.[0];
    if (!file) return;
    try {
      const custom = await loadCustomHatFromFile(file);
      state.hats = state.hats.filter((h) => h.id !== "custom");
      state.hats.push(custom);
      state.activeHatId = "custom";
      el.customPivotRange.value = "0";
      el.customPivotLabel.textContent = "0 px";
      populateHatPresets();
      renderAll();
      showToast(`Caricato cappello custom (${custom.width}×${custom.height} px)`);
    } catch (err) {
      showToast(err.message);
    } finally {
      evt.target.value = "";
    }
  });
  el.customPivotRange.addEventListener("input", () => {
    const custom = state.hats.find((h) => h.id === "custom");
    if (!custom) return;
    custom.pivotOffsetY = Number(el.customPivotRange.value);
    el.customPivotLabel.textContent = `${custom.pivotOffsetY} px`;
    renderAll();
  });

  el.layerButtons.addEventListener("click", (evt) => {
    const btn = evt.target.closest("button[data-layer]");
    if (!btn) return;
    setHatTransform(getCurrentSpriteName(), { layer: btn.dataset.layer });
  });
  el.hatVisible.addEventListener("change", () => {
    setHatTransform(getCurrentSpriteName(), { visible: el.hatVisible.checked });
  });
  el.hatFlipX.addEventListener("change", () => {
    setHatTransform(getCurrentSpriteName(), { flipX: el.hatFlipX.checked });
  });
  el.hatSnapGrid.addEventListener("change", () => {
    state.snapGrid = el.hatSnapGrid.checked;
  });
  bindNumber(el.hatX, (x) => setHatTransform(getCurrentSpriteName(), { x }));
  bindNumber(el.hatY, (y) => setHatTransform(getCurrentSpriteName(), { y }));
  document.querySelectorAll(".nudge-pad button").forEach((btn) => {
    btn.addEventListener("click", () => {
      const [dx, dy] = btn.dataset.nudge.split(",").map(Number);
      const t = getEditableHatTransform(getCurrentSpriteName());
      setHatTransform(getCurrentSpriteName(), { x: t.x + dx, y: t.y + dy });
    });
  });

  const setRotation = (rotation) => setHatTransform(getCurrentSpriteName(), { rotation });
  bindNumber(el.hatRotRange, setRotation);
  bindNumber(el.hatRotNum, setRotation);
  document.querySelectorAll(".quick-angles button").forEach((btn) => {
    btn.addEventListener("click", () => setRotation(Number(btn.dataset.angle)));
  });

  el.hatLockScale.addEventListener("change", () => {
    state.lockScale = el.hatLockScale.checked;
  });
  const setScale = (axis, num) => {
    if (state.lockScale) {
      setHatTransform(getCurrentSpriteName(), { scaleX: num, scaleY: num });
    } else {
      setHatTransform(getCurrentSpriteName(), axis === "x" ? { scaleX: num } : { scaleY: num });
    }
  };
  for (const input of [el.hatScaleXRange, el.hatScaleXNum]) bindNumber(input, (num) => setScale("x", num));
  for (const input of [el.hatScaleYRange, el.hatScaleYNum]) bindNumber(input, (num) => setScale("y", num));

  const setSkew = (skewX) => setHatTransform(getCurrentSpriteName(), { skewX });
  bindNumber(el.hatSkewRange, setSkew);
  bindNumber(el.hatSkewNum, setSkew);

  const setClip = (num) => setHatTransform(getCurrentSpriteName(), { clipBottom: Math.max(0, num) });
  bindNumber(el.hatClipRange, setClip);
  bindNumber(el.hatClipNum, setClip);

  // Quick workflow buttons
  el.btnCopyIdle.addEventListener("click", copyFromIdle);
  el.btnCopyPrev.addEventListener("click", copyFromPrevious);
  el.btnCopyTransform.addEventListener("click", copyCurrentTransform);
  el.btnPasteTransform.addEventListener("click", pasteTransform);
  el.btnApplyAllAnim.addEventListener("click", applyToCurrentAnimation);
  el.btnInterpolateAnim.addEventListener("click", interpolateCurrentAnimation);
  el.btnResetFrameHat.addEventListener("click", () => {
    const name = getCurrentSpriteName();
    delete state.hatAnchors[name];
    markDirty();
    persistLocal();
    syncHatInspector();
    updateSidebarProgress();
    refreshFilmstripDots();
    renderAll();
    showToast(`Configurazione cappello rimossa da ${name}`);
  });

  // Review controls
  el.reviewStatusButtons.addEventListener("click", (evt) => {
    const btn = evt.target.closest("button[data-status]");
    if (!btn) return;
    const anim = getSelectedAnimation();
    const cur = getAnimReview(anim.id);
    state.review.animations[anim.id] = { ...cur, status: btn.dataset.status };
    markDirty();
    persistLocal();
    syncReviewInspector();
    updateSidebarProgress();
  });
  el.animReviewNotes.addEventListener("input", () => {
    const anim = getSelectedAnimation();
    const cur = getAnimReview(anim.id);
    state.review.animations[anim.id] = { ...cur, notes: el.animReviewNotes.value };
    markDirty();
    persistLocal();
  });
  el.frameReviewNotes.addEventListener("input", () => {
    const name = getCurrentSpriteName();
    const txt = el.frameReviewNotes.value;
    if (txt.trim()) state.review.frames[name] = txt;
    else delete state.review.frames[name];
    markDirty();
    persistLocal();
    if (state.sidebarTab === "frames") renderSidebarList();
  });

  // Keyboard shortcuts
  window.addEventListener("keydown", (evt) => {
    const tag = document.activeElement?.tagName;
    const isTyping = tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT";

    if ((evt.metaKey || evt.ctrlKey) && evt.key.toLowerCase() === "s") {
      evt.preventDefault();
      saveToDisk();
      return;
    }

    if (isTyping) return;

    if ((evt.metaKey || evt.ctrlKey) && evt.key.toLowerCase() === "c") {
      evt.preventDefault();
      copyCurrentTransform();
      return;
    }
    if ((evt.metaKey || evt.ctrlKey) && evt.key.toLowerCase() === "v") {
      evt.preventDefault();
      if (state.playing) setPlaying(false);
      pasteTransform();
      return;
    }
    // Cmd+Z, Cmd+P and the like belong to the browser. Not Option: Italian keyboards need it for [ and ].
    if (evt.metaKey || evt.ctrlKey) return;

    if (state.playing && FRAME_EDIT_KEYS.has(evt.key)) setPlaying(false);

    const spriteName = getCurrentSpriteName();
    const step = evt.shiftKey ? 1 : CANVAS.artPixelSize;

    switch (evt.key) {
      case " ":
        evt.preventDefault();
        setPlaying(!state.playing);
        break;
      case ",":
        evt.preventDefault();
        if (state.playing) setPlaying(false);
        jumpToIndex(state.cursorIndex - 1);
        break;
      case ".":
        evt.preventDefault();
        if (state.playing) setPlaying(false);
        jumpToIndex(state.cursorIndex + 1);
        break;
      case "Home":
        evt.preventDefault();
        if (state.playing) setPlaying(false);
        jumpToIndex(0);
        break;
      case "End":
        evt.preventDefault();
        if (state.playing) setPlaying(false);
        jumpToIndex(getTimeline().length - 1);
        break;
      case "ArrowLeft":
        evt.preventDefault();
        nudgeHat(spriteName, state.flipCoco ? step : -step, 0);
        break;
      case "ArrowRight":
        evt.preventDefault();
        nudgeHat(spriteName, state.flipCoco ? -step : step, 0);
        break;
      case "ArrowUp":
        evt.preventDefault();
        nudgeHat(spriteName, 0, -step);
        break;
      case "ArrowDown":
        evt.preventDefault();
        nudgeHat(spriteName, 0, step);
        break;
      case "[":
      case "{": {
        evt.preventDefault();
        const t = getEditableHatTransform(spriteName);
        const delta = evt.shiftKey ? 1 : 5;
        setHatTransform(spriteName, { rotation: t.rotation - delta });
        break;
      }
      case "]":
      case "}": {
        evt.preventDefault();
        const t = getEditableHatTransform(spriteName);
        const delta = evt.shiftKey ? 1 : 5;
        setHatTransform(spriteName, { rotation: t.rotation + delta });
        break;
      }
      case "z":
      case "Z": {
        evt.preventDefault();
        const t = getEditableHatTransform(spriteName);
        setHatTransform(spriteName, { layer: t.layer === "above" ? "below" : "above" });
        break;
      }
      case "h":
      case "H": {
        evt.preventDefault();
        const t = getEditableHatTransform(spriteName);
        setHatTransform(spriteName, { visible: !t.visible });
        break;
      }
      case "f":
      case "F": {
        evt.preventDefault();
        const t = getEditableHatTransform(spriteName);
        setHatTransform(spriteName, { flipX: !t.flipX });
        break;
      }
      case "i":
      case "I":
        evt.preventDefault();
        copyFromIdle();
        break;
      case "p":
      case "P":
        evt.preventDefault();
        copyFromPrevious();
        break;
    }
  });
}

function nudgeHat(spriteName, dx, dy) {
  const t = getEditableHatTransform(spriteName);
  setHatTransform(spriteName, { x: t.x + dx, y: t.y + dy });
}

function copyFromIdle() {
  const src = state.hatAnchors.idle || DEFAULT_HAT_TRANSFORM;
  setHatTransform(getCurrentSpriteName(), { ...src });
  showToast(`Copiato da idle su ${getCurrentSpriteName()}`);
}

function copyFromPrevious() {
  const timeline = getTimeline();
  if (timeline.length <= 1) return;
  const curName = getCurrentSpriteName();
  // Walk backwards to find the nearest distinct configured frame
  for (let offset = 1; offset < timeline.length; offset++) {
    const idx = (state.cursorIndex - offset + timeline.length) % timeline.length;
    const candidate = timeline[idx].sprite;
    if (candidate !== curName && state.hatAnchors[candidate]) {
      setHatTransform(curName, { ...state.hatAnchors[candidate] });
      showToast(`Copiato da ${candidate} su ${curName}`);
      return;
    }
  }
  showToast("Nessun frame precedente configurato in questa timeline.");
}

function copyCurrentTransform() {
  state.clipboardTransform = { ...getEditableHatTransform(getCurrentSpriteName()) };
  showToast(`Trasformazione di ${getCurrentSpriteName()} copiata`);
}

function pasteTransform() {
  if (!state.clipboardTransform) {
    showToast("Nulla negli appunti (usa Copia prima).");
    return;
  }
  setHatTransform(getCurrentSpriteName(), { ...state.clipboardTransform });
  showToast(`Trasformazione incollata su ${getCurrentSpriteName()}`);
}

function applyToCurrentAnimation() {
  const anim = getSelectedAnimation();
  const src = { ...getEditableHatTransform(getCurrentSpriteName()) };
  const unique = [...new Set(anim.frames)];
  for (const name of unique) {
    state.hatAnchors[name] = normalizeHatTransform(src);
  }
  markDirty();
  persistLocal();
  syncHatInspector();
  updateSidebarProgress();
  refreshFilmstripDots();
  renderAll();
  showToast(`Applicato a ${unique.length} frame di "${anim.name}"`);
}

function interpolateCurrentAnimation() {
  const anim = getSelectedAnimation();
  const unique = [...new Set(anim.frames)];
  if (unique.length < 3) {
    showToast("Servono almeno 3 frame unici per interpolare.");
    return;
  }
  const first = state.hatAnchors[unique[0]];
  const last = state.hatAnchors[unique[unique.length - 1]];
  if (!first || !last) {
    showToast(`Configura prima ${unique[0]} e ${unique[unique.length - 1]}.`);
    return;
  }
  // Shortest-angle delta for smooth rotation interpolation
  let dRot = last.rotation - first.rotation;
  while (dRot > 180) dRot -= 360;
  while (dRot < -180) dRot += 360;

  for (let i = 1; i < unique.length - 1; i++) {
    const t = i / (unique.length - 1);
    const lerp = (a, b) => a + (b - a) * t;
    state.hatAnchors[unique[i]] = normalizeHatTransform({
      visible: first.visible,
      layer: first.layer,
      flipX: first.flipX,
      x: snapCoord(lerp(first.x, last.x), false),
      y: snapCoord(lerp(first.y, last.y), false),
      rotation: Math.round(first.rotation + dRot * t),
      scaleX: round2(lerp(first.scaleX, last.scaleX)),
      scaleY: round2(lerp(first.scaleY, last.scaleY)),
      skewX: Math.round(lerp(first.skewX, last.skewX)),
      clipBottom: Math.round(lerp(first.clipBottom, last.clipBottom)),
    });
  }
  markDirty();
  persistLocal();
  syncHatInspector();
  updateSidebarProgress();
  refreshFilmstripDots();
  renderAll();
  showToast(`Interpolati ${unique.length - 2} frame intermedi!`);
}

// --- Bootstrap ---
// Edits that never reached the disk: the human says which version to keep.
function keepsUnsavedEdits() {
  let unsaved = false;
  try {
    unsaved = localStorage.getItem(STORAGE_KEYS.unsaved) !== null;
  } catch {
    // No storage, nothing unsaved
  }
  return unsaved && window.confirm(
    "Ci sono modifiche non salvate su disco.\n\n" +
    "OK: tieni le modifiche e salvale su disco.\n" +
    "Annulla: scartale e usa la versione su disco.");
}

async function init() {
  loadFromLocal();
  populateSpriteDropdowns();
  populateHatPresets();
  bindEvents();

  // Probe local Python server
  try {
    const health = await fetch("/api/health");
    if (health.ok) {
      state.serverAvailable = true;
      el.serverBadge.textContent = "Server connesso";
      el.serverBadge.className = "pill pill-ok";

      const [spritesRes, hatsRes, revRes] = await Promise.all([
        fetch("/api/sprites"),
        fetch("/api/hat-anchors"),
        fetch("/api/review"),
      ]);

      if (spritesRes.ok) {
        const info = await spritesRes.json();
        (info.hat || []).forEach((name) => state.availableLegacyHats.add(name));
      }
      const keepLocal = keepsUnsavedEdits();
      if (hatsRes.ok && !keepLocal) {
        const payload = await hatsRes.json();
        if (payload.exists && payload.data?.frames) {
          state.hatAnchors = {};
          for (const [k, v] of Object.entries(payload.data.frames)) {
            if (ALL_UNIQUE_FRAMES.includes(k)) {
              state.hatAnchors[k] = normalizeHatTransform(v);
            }
          }
        }
      }
      if (revRes.ok && !keepLocal) {
        const payload = await revRes.json();
        if (payload.exists && payload.data) {
          state.review = {
            animations: payload.data.animations || {},
            frames: payload.data.frames || {},
          };
        }
      }
      // A file that could not be read is not overwritten unless asked to with Save.
      state.diskLoaded = hatsRes.ok && revRes.ok;
      if (keepLocal) markDirty();
      else if (state.diskLoaded) markDirty(false);
    }
  } catch {
    state.serverAvailable = false;
    el.serverBadge.textContent = "Solo locale (no server)";
    el.serverBadge.className = "pill pill-warn";
  }

  await preloadAllSprites();

  updateSidebarProgress();
  selectAnimation(ANIMATIONS[0].id);
}

init();
