# Coco — domain glossary

A macOS desktop pet: a pixel-art budgerigar who lives on the screen.

## Coco

The bird herself. One instance, always present while the app runs. She is a *companion*, not a chore: nothing she does is designed to induce guilt, and she cannot sicken or die.

## Need

A quantity that falls on its own while Coco is actively on screen and is raised by an **Action**. Coco has exactly three:

- **Hunger** — empties in **5 hours** of active screen time, raised **one bar segment at a time** by feeding
  (+10) and in smaller bites by **Toss Berry** (+8 caught mid-air, +5 pecked off the floor).
  She picks at food all day the way a bird does; a beakful is not a meal.
- **Affection** — empties in **3 hours** of active screen time, the fastest thing in the model. Raised by
  playing (+60), by **Toss Berry** (+14 mid-air catch, +5 ground peck), and by petting
  (+8 a touch, up to 60 per rolling window).
- **Energy** — empties in **8 hours awake**, restored only by sleeping.
  Sitting still is the cheap case — **flying costs three times as much**, charged as it
  happens, so a bird that has spent the afternoon in the air is genuinely tired. Playing
  costs 20 outright on top of the flying the game itself makes her do; **Toss Berry**
  costs 4 per mid-air catch (2 per ground peck) on top of flight.

All three Needs — along with sleep state, Focus countdown, and behaviour timers — **freeze completely** whenever the Mac is in standby, powered off, screen-locked/display-asleep, or while Coco is hidden or still unhatched.

Needs measure *what Coco lacks attention in*, not what she deserves. A Need at its floor changes how she looks and moves; it never changes whether she is there.

## Mood

Coco's visible emotional state, **derived from Hunger and Affection only** — deliberately *not* from Energy, which governs sleep instead. Mood is the **lowest** of the two, not their average, so that the menubar silhouette is actionable: if Mood is low, something specific is wrong and the menu names it.

Mood has four levels: **Happy**, **Content**, **Meh**, **Sad**. Sad is the floor.

## Action

Something the human does *to* Coco that raises a Need.

- **Feed**, **Play**, **Toss Berry**, **Sleep** — invoked from the menubar.
- **Petting** — invoked by clicking Coco directly (held down, she is picked up instead); the only Action reachable without the menu.

An Action Coco does not currently want is **refused in character** — she turns her head
away — never greyed out. That holds while there is a Coco on screen to do the refusing.
**Unhatched, hidden or asleep she cannot answer at all**, and those menu items are
disabled: not because she would say no, but because there is nobody there to say it. Left
live they did nothing whatsoever when clicked, which is worse than either.

Unhatched is the strongest of the three. Petting goes with it, and so does Hide: until she
is out of the egg there is no bird on screen to click, to drag, or to put away. A first
launch is an egg and a single click on it, and that click is the only one the app answers.

Nothing is running behind it either — the loop starts when she does, and her state stays frozen until she hatches.

## Behaviour

What Coco is doing right now: resting, walking, flying, eating, playing, sleeping, being dragged, being petted, celebrating. Exactly one at a time. Behaviour is chosen by Coco (autonomously, or in response to her Needs) or forced by the human (dragging, an Action).

## Music and Calls

Two things the Mac does that Coco notices by herself. She only knows that a device is in use, never
what it plays or sees, so macOS asks for no permission.

- **Music** is any sound that has been playing for a few seconds. Standing still, she **dances** to it
  in bouts, with notes, and stops as soon as it does. She does not dance when sad, drowsy or in Focus.
  An application that also has the microphone open is a conversation, not Music. It can be turned off in Settings.
- A **Call** is a camera being on. She behaves as in Focus, without the countdown: settled on a Perch or in a
  corner, neither flying about nor dancing. Focus ending during a Call is not celebrated. It can be turned off in Settings.

## Ground, Perch, Dock

Where Coco stops. About 60% of her time she is standing on something, and the other 40% she is in
the air, where she also pauses, always well up: never just short of what is below her.

- A **Perch** is a ledge: the top edge of a window, or of the **Dock**. She sits, preens,
  strolls, hops, looks for crumbs and nibbles corners on both alike. A window that moves drops her; the Dock may widen under her
  as applications open, and she only leaves when she loses her footing.
  She never flies from a Perch straight back to the same one: she goes to another, or stops elsewhere
  first, in the air or on the Ground. With no other Perch she may also just stay longer.
- The **Ground** is the bottom edge of the screen, and exists only where there is no Dock. The two
  stand in for each other: with a Dock she sits on it and never on the Ground, not even beside it.

She may fly past the Dock but never stops below its top. If it appears while she is on the Ground,
awake or asleep, she flies off.

## Packet

Files Coco looks after: the human drops them on her, she carries them in her beak wherever she goes,
and they are dragged back out of it. The Packet is only a **reference**. While she
has them the originals are never copied, moved, opened or deleted, and are still found after being renamed or moved. There is
one Packet; more files dropped on her go into the same one. It survives a restart, and a disk that is
not connected: she forgets files by herself only once they are deleted or in the Trash.

Taking a file back is like dragging it from a Finder window: on the same disk it is moved. From
Downloads, Desktop and Documents this needs macOS's permission for the folder, asked when the file is
given to her. Without it, dragging the Packet shows the file in Finder instead.

Letting go of the Packet, with a double or right click on it, forgets the reference and nothing else. A file held out to
her, or a hand coming for the Packet, does not startle her. While she carries it she does not preen,
nibble or look for crumbs; she puts it down beside her to eat and to sleep.

## Nap and Deep Sleep

Two different sleeps, distinguished by what wakes her.

- A **Nap** is triggered by the machine going idle. Any human activity ends it.
- **Deep Sleep** is triggered by Energy running out. Human activity does *not* end it; she sleeps until Energy is substantially restored. She can be dragged awake, and then stays up for about five minutes, drowsy, before exhaustion can claim her again. **Sleep** from the menu is a Deep Sleep with a timer on it, and it ends when that timer says so.

The distinction exists so that Energy can actually recover: a sleep that any mouse movement interrupts is a sleep that never happens.

They also **recover at different rates**, which is the lever that decides how often Coco is seen asleep. Deep Sleep fills her in half an hour, so an episode lasts about twelve minutes — long enough to watch, short enough not to be a lock-out, and Feed and Play are both refused throughout. A Nap is worth far less: at the Deep Sleep rate a lunch break would refill her, she would never fall below the threshold again, and the sleeping pose, the perching and the startle would only ever happen with nobody watching.

## Standby, Shutdown & Pause

Whenever the Mac goes into standby, powers off, locks or puts its display to sleep, or while Coco is hidden or unhatched, **nothing changes**: Needs, Mood, Sleep state, Focus countdown, petting window, and every autonomous behaviour timer freeze in place and resume seamlessly from the exact same point when you return.

The greeting that used to mark a long absence is gone, along with every other speech
bubble: the welcome, the reunion and the birthday line. Coco says things by doing them
now — she hatches out of an egg the first time, and hands over a letter on her birthday.

## Birthday

A date the human configures; 29 February is kept on the 28th in years without one. On that day Coco enters **Party State**, which **overrides Mood entirely** — she is festive regardless of her Needs — and shows a personal message once, on the first launch of the day.

## Changelog

A card in Coco's own words, shown **once** after an update that has something to tell, and gone for good when
it is closed. It waits while she is hidden or the screen is locked. A new Coco never shows it: nothing has changed for
whoever meets her now.

## Party State

The birthday appearance: the **Hat** worn over every frame, a festive resting animation, and confetti when she is clicked. It outranks every Mood but yields to sleep.

## Plumage

The colour of Coco's feathers: green, blue, violet, yellow or white. A new Coco gets one **at random**, and
nobody knows which until she is out of the egg; the menu bar shows her green until then. Starting over is a new
egg, so it draws again. A Coco from before there was a choice stays green. It can be changed in Settings at any time.

Only the green one is drawn. The others are dyed from her Frames as they are shown, by hue: greens become the
body, yellows the face and the edges of the wing feathers. Beak, feet, cheeks, eggshell and **Hat** keep their colours.

## Sprite, Frame, Hat

A **Sprite** is one 192x144 image of Coco, drawn at one point per pixel — the size
she is shown at, with no magnification. She was stored at 48 pixels and doubled on
screen, which discarded seven eighths of what the sheets hold and then made every
surviving pixel twice as coarse; that, and not the conversion, was what made her look
grainy. There is one size and no setting for it. A **Frame** is one Sprite in an animation
sequence. Coco is drawn facing right and mirrored when she faces left, so a Frame is
never drawn twice.

Frames arrive as large drawn sheets and are brought in by `scripts/import-sheets.py`,
which normalises them: the sheets are drawn at different scales — nearly 1.9x between
the widest and narrowest — so each is scaled by the bird's *standing height* rather than
by its bounding box, and every frame in a sheet is anchored on the **tail tip and the
ground line** so the frames register against each other. The tail is the anchor because
the feet are not reliable: with her head down at the ground, the lowest pixels are her
beak.

The **Hat** is drawn *into* the Frames: every Sprite has a hatted twin, and Party State
swaps the whole set. It was briefly an overlay stamped on at a computed anchor, and
before that at one fixed anchor per pose family; both are gone. The twins are now drawn
as part of the art itself, so nothing is positioned at runtime and the hat sits on her
head in every pose because it was painted there. A Frame with no hatted twin simply goes
bare-headed.
