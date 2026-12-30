# Coco — Possibili sviluppi futuri (Animazioni e Reazioni)

Raccolta delle reazioni e degli stati di Coco che oggi usano un solo frame statico, riusano sprite di altre azioni oppure mostrano solo particelle — candidati ideali per nuove animazioni in pixel art disegnate apposta.

---

## Priorità alta (massimo impatto espressivo)

### 1. Sonno (`sleeping` — pisolino e sonno profondo)
- **Oggi**: usa un unico frame statico (`blink_2.png`) con le `Zzz` che salgono (`Sources/Coco/BehaviourDriver.swift`).
- **Idea**: ciclo morbido da pappagallino che dorme davvero — corpo gonfio a pallina e abbassato sulle zampe (oppure testa girata e infilata tra le piume sulla schiena), con respiro lento su e giù (2–4 frame in loop lento + eventuale transizione d'addormentamento).
- **Nota cappelli**: se si sceglie la posa con testa girata sulla schiena, verificare bene l'ancoraggio in `Assets/Hats/hat-anchors.json` (o `layer: "below"` / rotazione dedicata).

### 2. Troppe carezze (`.pettedEnough`)
- **Oggi**: quando viene raggiunto il limite orario delle carezze, Coco emette due croci rosse `.refused` e scappa subito in volo (`AppDelegate.swift`, `endDrag`).
- **Idea**: un breve gesto di fastidio espresso prima di volare via (es. 0,6–1,0 s: piume arruffate, ali leggermente aperte e piccola beccatina/scrollata stizzita «basta!»), poi decollo.

### 3. Cinguettio felice (`chirp`)
- **Oggi**: riusa `petted_0..2` con le note musicali (`BehaviourDriver.swift` / `tools/animation-studio/animations.js`), quindi strizza gli occhi senza aprire il becco.
- **Idea**: animazione di canto dedicata (4–6 frame): testa leggermente alzata, gola gonfia, becco che si apre a ritmo (1–2 trilli) con occhi felici a `^`, ben distinta dalle carezze.

---

## Priorità media (micro-reazioni e pacchetto file)

### 4. Reazioni sul pacchetto di file (`Packet`)
- **Oggi** (`AppDelegate.swift`):
  - **Presa in consegna (`take`)**: emette solo due `.note` restando ferma in `idle`.
  - **File sparito / permesso negato (`locatePacket`, `filesToHandOver`)**: emette solo due croci rosse `.refused` restando ferma in `idle`.
- **Idea**:
  - *Presa in consegna*: piccolo cenno fiero / saltello d'assenso mentre afferra il pacchetto.
  - *File introvabile / errore*: posa perplessa — testa inclinata che guarda a destra e sinistra (o piccola scrollata d'ali) prima di tornare in `idle`.

### 5. Pre-sonno (`drowsy_blink`)
- **Oggi**: con energia `< 30` Coco resta dritta nella posa `idle` con battiti di palpebre lunghi (`blink_1`/`blink_2`) e `Zzz` sporadiche.
- **Idea**: posa intermedia leggermente accasciata con ali rilassate e palpebre pesanti, così la stanchezza si nota anche mentre sta ferma (non solo quando rifiuta di giocare).

### 6. Cerca briciole (`foraging`)
- **Oggi**: quando ha fame (`isHungry`), sia a terra che sul bordo della finestra riusa `peck_0..7`, che però ha i semini disegnati sul terreno.
- **Idea**: variante senza semini (oppure 4–5 frame in cui esplora e becchetta il pavimento/bordo finestra a vuoto cercando cibo).

### 7. Umore triste (`sad`)
- **Oggi**: un solo frame statico (`sad.png`, postura identica a `idle` con palpebra leggermente abbassata) e i battiti di palpebre tornano ai `blink_0..3` normali.
- **Idea**: postura leggermente più chiusa/ricurva con una piccola sequenza dedicata di `sad_blink` (o un sospiro periodico), coerente con l'umore basso.

---

## Nuove funzionalità

### 8. Visite su un altro Mac (`MultipeerConnectivity`)
- **Idea**: far volare temporaneamente Coco dal proprio Mac a quello di un'altra persona vicina (con Coco installata) usando **`MultipeerConnectivity`** — lo stesso strato Bluetooth + Wi-Fi peer-to-peer su cui si basa AirDrop, senza server esterni, senza account e senza file in `Download`.
- **Esperienza d'uso**:
  1. Dal menu di Coco si sceglie **"Manda in visita…"** e compaiono i Mac vicini con Coco attiva.
  2. L'altra persona riceve una piccola conferma di invito; una volta accettato, Coco **vola fuori dal bordo dello schermo** del proprietario (sul cui Mac resta in stato "in visita") ed **entra in volo sul desktop dell'amico** con il suo piumaggio, il suo cappello e il suo stato attuale.
  3. L'amico può interagire con la Coco ospite (carezze, cibo, giochi) — e se ha già una propria Coco, le due possono convivere sul desktop.
  4. Al termine della visita (o cliccando **"Richiama a casa"** / **"Rimanda a casa"**), Coco vola via dal Mac ospite e rientra in volo sul Mac originale riportando i progressi accumulati (affetto, fame, energia).
- **Sicurezza e fallback**:
  - Se l'amico chiude il Mac, esce dalla portata o la connessione cade, il Mac proprietario rileva la disconnessione (o scadenza di un timer massimo) e fa **rientrare automaticamente Coco a casa** senza perdere mai lo stato salvato.
  - Richiede l'autorizzazione di rete locale su macOS (`NSLocalNetworkUsageDescription` + `NSBonjourServices` in `Info.plist`).

---

## Note tecniche per l'integrazione di nuove animazioni

Per ogni nuova animazione, seguire la stessa pipeline usata per `tired_0..5` e `full_0..5`:

1. **Generazione & pulizia**: partire dai fogli ad alta risoluzione in `Assets/Sheets/` (`idle.png`, `blink.png`, `stretch.png`, `fluff.png`, `perch_preen.png`) su sfondo `#FF00FF`, riportare sulla griglia `2×2` esatta (`208×168`, offset `(1, 0)`), bloccare i piedi a `y = 141`, evitare sclere bianche sugli occhi e mantenere la palette compatibile con `Plumage.swift` (verde, blu, viola, gialla, bianca).
2. **Anteprima nel browser**: preparare sempre una pagina autonoma in `build/` a `1×` reale (`1,25 pt/px`) e `3×` ingrandita prima di toccare `Assets/` o il codice Swift.
3. **Integrazione**:
   - copiare gli sprite approvati in `Assets/Sprites/`;
   - caricarli in `loadSprites()` (`Sources/Coco/AppDelegate.swift`) e aggiungerli a `BehaviourDriver.SpriteSet`;
   - aggiornare il catalogo in `tools/animation-studio/animations.js`;
   - aggiungere gli ancoraggi cappelli in `Assets/Hats/hat-anchors.json` e `tools/animation-studio/data/hat-anchors.json`;
   - aggiungere test in `Tests/CocoTests/` ed eseguire `scripts/test.sh` (e solo dopo approvazione, `scripts/build-app.sh`).
