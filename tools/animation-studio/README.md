# Coco Animation & Hat Studio

Strumento web locale (senza dipendenze esterne) per:
1. **Rivedere tutte le animazioni di Coco** in movimento, frame per frame, a dimensioni reali (`1.25 pt/px`), in loop oppure inserite nel contesto reale (*stato prima → animazione → stato dopo*).
2. **Posizionare i cappelli su ogni frame** in modo parametrico (coordinate, rotazione, layer sopra/sotto, scala, inclinazione, clip inferiore) ed esportare un singolo file JSON (`hat-anchors.json`) riutilizzabile da tutti i cappelli con la stessa base.

---

## Avvio rapido

Dalla root del progetto:

```bash
python3 tools/animation-studio/serve.py --open
```

Se sulla macchina `xcode-select` punta a Xcode non configurato, usa i Command Line Tools:

```bash
DEVELOPER_DIR=/Library/Developer/CommandLineTools python3 tools/animation-studio/serve.py --open
```

Il server si avvia su **`http://127.0.0.1:8765/`** (puoi cambiare porta con `--port 9000`).

### Cosa fa il server (`serve.py`)
- Serve i file statici dello studio (`index.html`, `app.js`, `animations.js`, `hats.js`, `style.css`).
- Serve gli sprite live direttamente da `Assets/Sprites/` su `/sprites/<nome>.png` con `Cache-Control: no-store` (quindi ogni modifica agli sprite si vede subito ricaricando).
- Salva automaticamente lo stato di lavoro in `tools/animation-studio/data/`, poco dopo ogni modifica (se restano modifiche non salvate, alla riapertura lo Studio chiede quale versione tenere):
  - `hat-anchors.json` — posizioni/trasformazioni dei cappelli per ogni frame
  - `review.json` — stato di revisione (`OK` / `Da rifare`) e note per ogni animazione

---

## Eye Studio (`/eyes.html`)

Mostra l'occhio di tutti gli sprite raggruppato per forma, e permette di ritoccarlo pixel per pixel, copiarlo da uno sprite all'altro e applicarlo a più sprite insieme. La bozza resta nel browser; gli sprite in `Assets/Sprites/` non vengono mai modificati. **Esporta ritoccati** scarica uno ZIP con i PNG da copiare in `Assets/Sprites/`.

---

## Come usare lo Studio

### 1. Revisione delle animazioni (pannello sinistro e centrale)
- **Elenco animazioni**: raggruppa tutte le clip reali definite in `Sources/Coco/BehaviourDriver.swift` con i rispettivi FPS, più la vista **"Tutti i frame"** per ispezionare gli sprite uno per uno.
- **Modalità di riproduzione**:
  - **Loop**: ripete solo i frame della clip selezionata.
  - **Contesto 1× / Contesto Loop**: antepone i frame dello stato precedente (`Prima`) e accoda quelli dello stato successivo (`Dopo`), scegliendo tra i preset reali del gioco (es. `fly_0 → perch_land → idle`, `idle → peck → idle`, `wary_0 → run → idle`).
- **Controlli**:
  - `Spazio`: Play / Pausa
  - `←` / `→` (o click nella filmstrip): avanti/indietro di un frame
  - Velocità: `0.25×`, `0.5×`, `1×`, `1.5×`
  - **1× reale**: anteprima affiancata alla dimensione esatta con cui Coco appare sullo schermo macOS (`1.25 pt/px`)
  - **Sfondo**: scuro, chiaro, scacchiera, barra finestra (con linea di appoggio a `y = 142`)
  - **Onion skin**: mostra il frame precedente in trasparenza per controllare continuità e salto dei piedi
  - **Mostra `_hat` originale**: sovrappone lo sprite `_hat` storico come riferimento visivo
- **Note di revisione**: per ogni animazione puoi impostare lo stato (*Da rivedere*, *OK*, *Da rifare*), scrivere note e copiare il report completo in Markdown.

### 2. Posizionamento dei cappelli (pannello destro e canvas)
Tutti i cappelli built-in (*Party Hat*, *Santa Hat*, *Corona*, *Berretto*) condividono la stessa base simmetrica da **13 art pixel** (`26` canvas px) con **pivot in basso al centro `(0.5, 1.0)`**, cioè il punto esatto in cui la base del cappello poggia sulla testa di Coco.

Puoi modificare il cappello sul frame corrente direttamente sul canvas o dagli slider:
- **Drag sul canvas**: sposta `(x, y)` in coordinate canvas (`208 × 168`, origine in alto a sinistra, Coco rivolta a destra).
- **Maniglia circolare sopra il cappello** (o `Q`/`E`): ruota in gradi (`rotation`, negativo = inclinato indietro/sinistra, positivo = inclinato in avanti/destra).
- **Layer (`Sopra` / `Sotto`)**: disegna il cappello davanti allo sprite oppure dietro (utile quando un'ala o la testa coprono parte del cappello).
- **Scala (`scaleX`, `scaleY`)**, **Flip orizzontale (`flipX`)**, **Skew (`skewX`)**, **Clip base (`clipBottom`)**: per adattare il cappello a prospettive o tagliare leggermente la base dietro la fronte.
- **Visibile (`visible`)**: nasconde il cappello su eventuali frame dove non deve apparire.
- **Copia rapida**: pulsanti per copiare la trasformazione dal frame precedente, dal frame `idle`, o su tutti i frame della stessa famiglia/animazione.
- **Carica PNG custom**: permette di testare un nuovo cappello PNG al volo senza modificare codice.

---

## Formato di `hat-anchors.json` e integrazione nell'app

Lo Studio salva automaticamente in `tools/animation-studio/data/hat-anchors.json` e permette di esportare/importare il file tramite i pulsanti **Esporta JSON** / **Importa JSON**.

```json
{
  "schemaVersion": 1,
  "canvas": { "width": 208, "height": 168, "artPixelSize": 2, "floorMargin": 26, "facing": "right", "origin": "top-left" },
  "hatPivot": { "x": 0.5, "y": 1 },
  "frames": {
    "idle": {
      "visible": true,
      "layer": "above",
      "x": 130,
      "y": 78,
      "rotation": -18,
      "flipX": false,
      "scaleX": 0.68,
      "scaleY": 0.68,
      "skewX": 0,
      "clipBottom": 0
    }
  }
}
```

### Come applicare nuove modifiche all'app Coco
1. Modifica gli ancoraggi nello Studio (oppure esporta `coco-hat-anchors.json`).
2. Copia il JSON in **`Assets/Hats/hat-anchors.json`** (che viene copiato dentro `Coco.app/Contents/Resources/Hats/` da `scripts/build-app.sh`).
3. Ricompila l'app:
   ```bash
   ./scripts/build-app.sh
   ```

### Come aggiungere un nuovo cappello
1. Disegna il PNG su griglia 2× (2 canvas px = 1 art px) con **base larga 26 canvas px (13 art px)** centrata orizzontalmente e poggiata sul bordo inferiore dell'immagine (pivot `(0.5, 1.0)`).
2. Salvalo in `Assets/Hats/<id>.png` e aggiungilo a `HatKind` in `Sources/Coco/Hats.swift` (e opzionalmente a `tools/animation-studio/hats.js` per provarlo nello Studio).
3. Non serve rifare il posizionamento frame per frame: usa automaticamente tutti i 77 ancoraggi di `Assets/Hats/hat-anchors.json`.

---

## Struttura dei file

| File | Ruolo |
|---|---|
| `tools/animation-studio/serve.py` | Server HTTP locale zero-dipendenze + API salvataggio JSON |
| `tools/animation-studio/index.html` | Interfaccia 3 colonne dello Studio |
| `tools/animation-studio/style.css` | Stili dark UI e griglie pixel-art (`image-rendering: pixelated`) |
| `tools/animation-studio/animations.js` | Catalogo delle animazioni, FPS e preset di contesto |
| `tools/animation-studio/hats.js` | Cappelli pixel-art built-in, caricamento PNG custom e compositore canvas |
| `tools/animation-studio/app.js` | Player, gizmo interattivo drag/rotate, onion skin, note e import/export |
| `tools/animation-studio/data/hat-anchors.json` | Ancoraggi salvati nello Studio |
| `tools/animation-studio/data/review.json` | Note di revisione animazioni |
