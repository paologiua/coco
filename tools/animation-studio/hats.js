// Procedural 2x-grid pixel-art test hats + custom PNG loader + shared runtime compositor.
//
// Convention:
//   Every hat asset uses bottom-center (0.5, 1.0) as its pivot (0, 0) in local space,
//   representing the exact point where the hat base rests on Coco's crown.

import { CANVAS } from "./animations.js";

const ART = CANVAS.artPixelSize; // 2 canvas px per art pixel

function buildPixelHat({ id, label, palette, rows }) {
  const artH = rows.length;
  const artW = Math.max(...rows.map((r) => r.length));
  const canvas = document.createElement("canvas");
  canvas.width = artW * ART;
  canvas.height = artH * ART;
  const ctx = canvas.getContext("2d");
  ctx.imageSmoothingEnabled = false;

  for (let y = 0; y < artH; y++) {
    const row = rows[y];
    for (let x = 0; x < row.length; x++) {
      const ch = row[x];
      const color = palette[ch];
      if (!color) continue;
      ctx.fillStyle = color;
      ctx.fillRect(x * ART, y * ART, ART, ART);
    }
  }

  return {
    id,
    label,
    image: canvas,
    width: canvas.width,
    height: canvas.height,
    pivotOffsetY: 0,
  };
}

// All 4 built-in hats share the exact same base width:
//   13 art pixels wide (26 canvas px), centered on column 6,
//   with a 13-art-px rim and an 11-art-px rounded bottom outline (.kkkkkkkkkkk.).

// 1. Party Hat — striped blue/white cone with red pompom (inspired by Coco's birthday hat)
const PARTY_HAT_DEF = {
  id: "party",
  label: "Party Hat (compleanno)",
  palette: {
    k: "#171a14", // dark pixel outline matching Coco
    r: "#e53b3b", // pompom red
    R: "#ff786b", // pompom highlight
    d: "#a62228", // pompom shade
    b: "#2e78e8", // stripe blue
    B: "#5ea0ff", // stripe light blue
    s: "#1c4ea8", // stripe shadow blue
    w: "#f6f8fc", // white stripe
    g: "#cfd9ea", // shaded white stripe
  },
  rows: [
    ".....kkk.....",
    "....kRRrk....",
    "....krrdk....",
    ".....kkk.....",
    ".....kbk.....",
    "....kBbwk....",
    "....kBwwk....",
    "...kBwwbgk...",
    "...kwwbbbk...",
    "..kwBbbbbsk..",
    "..kBbbbwwgk..",
    ".kBbbwwbbbsk.",
    ".kbbwwbbbbsk.",
    "kbbwwbbbbwssk",
    "kwwwwwwwwwggk",
    ".kkkkkkkkkkk.",
  ],
};

// 2. Santa Hat — symmetric red hat with fluffy white trim and centered pompom
const SANTA_HAT_DEF = {
  id: "santa",
  label: "Santa Hat (simmetrico)",
  palette: {
    k: "#171a14",
    r: "#d92b36",
    R: "#f45258",
    d: "#9c1926",
    w: "#fafbff",
    g: "#d2dae8",
  },
  rows: [
    ".....kkk.....",
    "....kwwwk....",
    "....kwgwk....",
    ".....kkk.....",
    "....krrrk....",
    "...kRrrrrk...",
    "...kRrrrdk...",
    "..kRrrrrrdk..",
    "..kRrrrrrdk..",
    ".kRrrrrrrrdk.",
    ".kRrrrrrrrdk.",
    ".kwwwwwwwwwk.",
    "kwwwwwwwwwwwk",
    "kggwwwwwwwggk",
    ".kkkkkkkkkkk.",
  ],
};

// 3. Golden Crown — 3-pointed crown sharing the exact same 13-art-px base
const CROWN_HAT_DEF = {
  id: "crown",
  label: "Corona",
  palette: {
    k: "#171a14",
    y: "#f5c431",
    Y: "#ffe67a",
    o: "#c98b18",
    r: "#e53b44",
    c: "#35b8e8",
  },
  rows: [
    ".....kkk.....",
    ".kk..kYk..kk.",
    "kYYk.kYk.kYYk",
    "kYykkYyykkyok",
    "kYyyyyyyyyyok",
    "kYycyyryycyok",
    "kyyyyyryyyyok",
    "kYyyyyyyyyyok",
    "koooooooooook",
    ".kkkkkkkkkkk.",
  ],
};

// 4. Beanie — cozy snug hat sharing the exact same 13-art-px base
const BEANIE_HAT_DEF = {
  id: "beanie",
  label: "Berretto",
  palette: {
    k: "#171a14",
    t: "#2fa39b",
    T: "#58c9be",
    d: "#1c6d6b",
    c: "#f06a56",
    C: "#ff9480",
    m: "#b84336",
  },
  rows: [
    ".....kkk.....",
    "....kCCck....",
    ".....kkk.....",
    "...kkTTTkk...",
    "..kTTtttddk..",
    ".kTTtttttddk.",
    ".kTttttttddk.",
    ".kCccccccmmk.",
    "kTtdTtdTtdTdk",
    "kTtdTtdTtdTdk",
    ".kkkkkkkkkkk.",
  ],
};

// 5. Top Hat — charcoal cylinder with crimson ribbon and gold buckle
const TOPHAT_DEF = {
  id: "tophat",
  label: "Cilindro (Top Hat)",
  palette: {
    k: "#171a14",
    d: "#303547",
    H: "#5d6685",
    h: "#444b63",
    s: "#1f222e",
    r: "#d92b3a",
    R: "#f55661",
    q: "#961a26",
    Y: "#ffe67a",
    y: "#f5c431",
    o: "#c98b18",
  },
  rows: [
    "...kkkkkkkkkkk...",
    "..kHHhhhhdddssk..",
    "..kHhdddddddssk..",
    "...kHddddddssk...",
    "...kHddddddssk...",
    "...kHddddddssk...",
    "...kHddddddssk...",
    "...kHddddddssk...",
    "...kRrrYyyrrqk...",
    "...kRrrYoyrrqk...",
    ".kkkRrrrrrrrqkkk.",
    "kHHhhddddddddsssk",
    "kddsssssssssssssk",
    ".kkkkkkkkkkkkkkk.",
  ],
};

// 6. Wizard Hat — royal purple cone with wide brim, gold band and center star
const WIZARD_HAT_DEF = {
  id: "wizard",
  label: "Mago (Wizard Hat)",
  palette: {
    k: "#171a14",
    p: "#5338a8",
    P: "#8264de",
    d: "#342073",
    Y: "#ffe67a",
    y: "#f5c431",
    o: "#c98b18",
  },
  rows: [
    ".......kkk.......",
    ".......kPk.......",
    "......kPppk......",
    "......kPppk......",
    ".....kPpppdk.....",
    ".....kPpppdk.....",
    "....kPppYppdk....",
    "....kPpYyypdk....",
    "...kPpppYpppdk...",
    "...kPpppppppdk...",
    "..kPpppppppppdk..",
    "..kYYyyyyyyyook..",
    ".kkPpppppppppdkk.",
    "kPPpppppppppppddk",
    ".kdddddddddddddk.",
    "..kkkkkkkkkkkkk..",
  ],
};

// 7. Chef Hat — fluffy 3-puff white toque with subtle red band stripe
const CHEF_HAT_DEF = {
  id: "chef",
  label: "Chef (Chef Hat)",
  palette: {
    k: "#171a14",
    W: "#ffffff",
    w: "#eef2fa",
    g: "#c6d0e3",
    s: "#9aa8c2",
    r: "#d9323e",
    R: "#f55c67",
    q: "#9c1e28",
  },
  rows: [
    ".....kkkkk.....",
    "..kkkWWWWWkkk..",
    ".kWWwWWwwwWWwk.",
    "kWWwwWwwwwwwwgk",
    "kWwwgWwwwgwwwgk",
    "kWwwgwwwwgwwwgk",
    "kWwwgwwwwgwwwgk",
    ".kWwgwwwwgwwgk.",
    "..kssggggggsk..",
    "..kWwwwwwwwgk..",
    ".kWwwwwwwwwwgk.",
    ".kRrrrrrrrrrqk.",
    ".kWwwwwwwwwwgk.",
    "..kkkkkkkkkkk..",
  ],
};

// 8. Pirate Hat — symmetric bicorne with gold rim and centered mini skull
const PIRATE_HAT_DEF = {
  id: "pirate",
  label: "Pirata (Pirate Hat)",
  palette: {
    k: "#171a14",
    b: "#2c3142",
    B: "#4a526e",
    d: "#1a1d29",
    Y: "#ffe67a",
    y: "#f5c431",
    o: "#c98b18",
    W: "#fafbff",
    w: "#d2dae8",
  },
  rows: [
    "......kkkkkkk......",
    "....kkYYyyyookk....",
    "kk.kYBBbbbbbddok.kk",
    "kYkkYbbbWWWbbbokkok",
    "kYBbbbbWkWkWbbbbdok",
    ".kYBbbbbwWwbbbbdok.",
    ".kBbbbbbbbbbbbbddk.",
    "..kBbbbbbbbbbbddk..",
    "...kBbbbbbbbbddk...",
    "...kdddddddddddk...",
    "....kkkkkkkkkkk....",
  ],
};

// 9. Viking Helmet — steel dome with curved ivory horns and bronze band
const VIKING_HAT_DEF = {
  id: "viking",
  label: "Vichingo (Viking)",
  palette: {
    k: "#171a14",
    S: "#b4c3d9",
    s: "#7a889e",
    d: "#515d70",
    W: "#faf4e1",
    w: "#e3d6b8",
    g: "#bfb08e",
    Y: "#ffe270",
    y: "#d99e26",
    o: "#9e6b14",
  },
  rows: [
    ".......kkkkk.......",
    ".kk...kSSYSSk...kk.",
    "kWWk.kSSsYssdk.kWWk",
    "kWwk.kSssYssdk.kwwk",
    "kWwk.kSssYssdk.kwwk",
    ".kWwkkSssYssdkkwwk.",
    ".kWwwkSssYssdkwwgk.",
    "..kggkSssYssdkggk..",
    "...kkSsssYsssdkk...",
    "...kSssssYssssdk...",
    "...kYoYyYoYyYoYk...",
    "...koooooooooook...",
    "....kkkkkkkkkkk....",
  ],
};

// 10. Cowboy Hat — warm saddle-brown Western hat with pinched crown and upturned brim
const COWBOY_HAT_DEF = {
  id: "cowboy",
  label: "Cowboy (Cowboy Hat)",
  palette: {
    k: "#171a14",
    B: "#cf8646",
    b: "#9e5928",
    d: "#6e3916",
    c: "#472310",
    Y: "#ffe67a",
    y: "#f5c431",
  },
  rows: [
    ".....kkk...kkk.....",
    "....kBBbkkkbBBk....",
    "....kBBbbdbbbdk....",
    "....kBbbbbbbbdk....",
    "....kBbbbbbbbdk....",
    "kk..kcccYyyccck..kk",
    "kBkkBccccyccccdkkdk",
    "kBBbbbbbbbbbbbbbddk",
    ".kBbbbbbbbbbbbbbdk.",
    "..kdddddddddddddk..",
    "...kkkkkkkkkkkkk...",
  ],
};

// 11. Propeller Cap — symmetric multicolor cap with silver top propeller
const PROPELLER_HAT_DEF = {
  id: "propeller",
  label: "Elica (Propeller)",
  palette: {
    k: "#171a14",
    S: "#ffffff",
    s: "#aebcd1",
    g: "#6e7b91",
    R: "#ff6359",
    r: "#d92b36",
    q: "#a61d28",
    Y: "#ffe866",
    y: "#ebba21",
    B: "#4fa0ff",
    b: "#2664bd",
    n: "#1c4587",
    W: "#f6f8fc",
    c: "#cfd9ea",
  },
  rows: [
    ".....kkk.....",
    ".kkkkkRkkkkk.",
    "kSSssgRgssSSk",
    ".kkkkkgkkkkk.",
    ".....kgk.....",
    "...kkkgkkk...",
    "..kRRYYYrrk..",
    ".kBBRYYYrrbk.",
    ".kBBRYYYrrbk.",
    "kBBBRYYYrrbbk",
    "kBBbrYyyrqbbk",
    "kbbbrYyyrqnnk",
    "kWWWWWWWWWWck",
    ".kkkkkkkkkkk.",
  ],
};

// 12. Mushroom Cap — red toadstool cap with symmetric white spots and cream gills
const MUSHROOM_HAT_DEF = {
  id: "mushroom",
  label: "Fungo (Mushroom)",
  palette: {
    k: "#171a14",
    R: "#f5534e",
    r: "#d42a32",
    d: "#961824",
    W: "#ffffff",
    w: "#e8edf5",
    c: "#f7ebd2",
    g: "#ccb68f",
  },
  rows: [
    ".....kkkkkkk.....",
    "...kkRRrrrddkk...",
    "..kRRrrWWWrrddk..",
    ".kRRrrrWwWrrrddk.",
    "kRRrrrrrrrrrrrddk",
    "kRWWrrrrrrrrrWWdk",
    "kRWwrrrrrrrrrwWdk",
    "kRrrrrrrrrrrrrddk",
    ".krrrrrrrrrrrrdk.",
    "..kccgccgccgcck..",
    "..kggcggcggcggk..",
    "...kkkkkkkkkkk...",
  ],
};

export function createBuiltInHats() {
  return [
    buildPixelHat(PARTY_HAT_DEF),
    buildPixelHat(SANTA_HAT_DEF),
    buildPixelHat(CROWN_HAT_DEF),
    buildPixelHat(BEANIE_HAT_DEF),
    buildPixelHat(TOPHAT_DEF),
    buildPixelHat(WIZARD_HAT_DEF),
    buildPixelHat(CHEF_HAT_DEF),
    buildPixelHat(PIRATE_HAT_DEF),
    buildPixelHat(VIKING_HAT_DEF),
    buildPixelHat(COWBOY_HAT_DEF),
    buildPixelHat(PROPELLER_HAT_DEF),
    buildPixelHat(MUSHROOM_HAT_DEF),
  ];
}

export function loadCustomHatFromFile(file) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onerror = () => reject(new Error("Impossibile leggere il file PNG."));
    reader.onload = () => {
      const img = new Image();
      img.onerror = () => reject(new Error("Il file selezionato non è un'immagine valida."));
      img.onload = () => {
        resolve({
          id: "custom",
          label: `Custom: ${file.name}`,
          image: img,
          width: img.naturalWidth,
          height: img.naturalHeight,
          pivotOffsetY: 0,
        });
      };
      img.src = reader.result;
    };
    reader.readAsDataURL(file);
  });
}

export const DEFAULT_HAT_TRANSFORM = {
  visible: true,
  layer: "above",
  x: 126,
  y: 78,
  rotation: -6,
  flipX: false,
  scaleX: 1,
  scaleY: 1,
  skewX: 0,
  clipBottom: 0,
};

export function normalizeHatTransform(raw) {
  if (!raw || typeof raw !== "object") return { ...DEFAULT_HAT_TRANSFORM };
  return {
    visible: raw.visible !== false,
    layer: raw.layer === "below" ? "below" : "above",
    x: Number.isFinite(Number(raw.x)) ? Number(raw.x) : DEFAULT_HAT_TRANSFORM.x,
    y: Number.isFinite(Number(raw.y)) ? Number(raw.y) : DEFAULT_HAT_TRANSFORM.y,
    rotation: Number.isFinite(Number(raw.rotation)) ? Number(raw.rotation) : 0,
    flipX: Boolean(raw.flipX),
    scaleX: Number.isFinite(Number(raw.scaleX)) ? Number(raw.scaleX) : 1,
    scaleY: Number.isFinite(Number(raw.scaleY)) ? Number(raw.scaleY) : 1,
    skewX: Number.isFinite(Number(raw.skewX)) ? Number(raw.skewX) : 0,
    clipBottom: Number.isFinite(Number(raw.clipBottom)) ? Math.max(0, Number(raw.clipBottom)) : 0,
  };
}

/**
 * Draws a hat onto a 208x168 canvas-pixel context (origin top-left, facing right).
 * Mirrors the exact CoreGraphics transform order we will use in Swift:
 *   translate(x, y) -> rotate(deg) -> skewX(deg) -> scale(flipX ? -scaleX : scaleX, scaleY)
 *   -> clip bottom `clipBottom` px in hat-local coordinates -> draw with pivot (0.5, 1.0).
 */
export function drawHatLayer(ctx, hatAsset, transform, alpha = 1.0) {
  if (!hatAsset || !transform || !transform.visible) return;

  const w = hatAsset.width;
  const h = hatAsset.height;
  const pivotOffsetY = hatAsset.pivotOffsetY || 0;
  const clipBottom = Math.max(0, Math.min(h - 2, transform.clipBottom || 0));

  ctx.save();
  ctx.imageSmoothingEnabled = false;
  if (alpha < 1) ctx.globalAlpha *= alpha;

  ctx.translate(transform.x, transform.y);
  if (transform.rotation) {
    ctx.rotate((transform.rotation * Math.PI) / 180);
  }
  if (transform.skewX) {
    ctx.transform(1, 0, Math.tan((transform.skewX * Math.PI) / 180), 1, 0, 0);
  }
  const sx = (transform.flipX ? -1 : 1) * (transform.scaleX ?? 1);
  const sy = transform.scaleY ?? 1;
  if (sx !== 1 || sy !== 1) {
    ctx.scale(sx, sy);
  }

  // Hat local rect spans x in [-w/2, +w/2], y in [-h + pivotOffsetY, pivotOffsetY].
  // Trimming `clipBottom` clips from the bottom upward without shifting the top of the hat.
  const topY = -h + pivotOffsetY;
  const visibleH = h - clipBottom;
  if (clipBottom > 0) {
    ctx.beginPath();
    ctx.rect(-w / 2 - 1, topY - 1, w + 2, visibleH + 1);
    ctx.clip();
  }
  ctx.drawImage(hatAsset.image, -w / 2, topY, w, h);
  ctx.restore();
}
