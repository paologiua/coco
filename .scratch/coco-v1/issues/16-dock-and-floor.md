# 16 — The bottom of the screen, and the Dock

Type: task
Status: resolved

## Question

Coco's floor was the top of the Dock's strip across the whole width of the screen, whether or not there was a Dock under her. She should reach the real bottom edge, sit on the Dock as she does on a window, and never stop in front of it: if it appears over her, she flies off.

## Answer

**Reading the Dock.** Its window covers the whole display, so its bounds are useless, but it is in the window list only while the Dock is showing. The bar comes from `CoreDockGetRect`: private, no permission, about 45 µs, resolved with `dlsym`. Recorded on macOS 27:

| Situation | `CoreDockGetRect` | Layer-20 Dock window |
|---|---|---|
| Normal | the bar, live as applications open | present |
| Full-screen Space | unchanged | absent |
| Auto-hide, tucked away | height 0 | absent |
| Auto-hide, showing | height 0 | present |
| Mission Control | unchanged | replaced by layer 27 |

An auto-hiding Dock therefore scales the last height seen (90 pt for 64 pt icons if there was none) by the icon size from `CoreDockGetTileSize`. That the bar grows in proportion is an estimate, measured at one size only. If the symbol goes missing, the strip below `visibleFrame` counts as the Dock, which is the old floor.

**Decided with the human**, after trying a few versions on screen:

- The Dock replaces the ground. With one she sits on it and never on the bottom edge, not even beside it; without one the bottom edge is hers. (The first version used the ground beside the Dock, and walked past it.)
- About 60% of her time standing on something, 40% in the air. `BehaviourDriver.nextPlace` makes that choice each time she is done with a spot; the lengths of stay are set so that the time divides the same way.
- Pauses in mid-air are at least 120 pt above the Dock or the ground, so that they never look like missing it.
- Strolling, hopping, pecking for crumbs and running from the cursor are not only for the ground: she does them along the top of the Dock and of windows too, on the part that is safe to stand on.
- Sad, she stays 1.6 times as long everywhere, so she still moves less (ticket 13) and the time still divides 60/40.
- On the Dock she only minds losing her footing, not the Dock getting wider.

**Shape of it.** `AppDelegate.currentHabitat()` runs down to the screen's edge; food, hoop and berry still use `visibleFrame`. The Dock is a `Perch` with `isApplicationWindow == false`. She takes off from it rather than tumbling.

**Not covered.** An auto-hiding Dock on the left or right is ignored. macOS 15 and several displays have not been tried.
