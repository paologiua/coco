# 17 — The packet

Type: task
Status: resolved

## Question

The human drags a file onto Coco, she holds it in her beak, and they take it back whenever they like. Only a reference is kept: the original stays where it is until they take it back.

## Design

- **Reference.** `Packet` keeps a bookmark and the path of each file, in `state.json`. Bookmarks survive a rename or a move. They are resolved only when the human reaches for the packet, so that macOS never asks about a protected folder at launch.
- **Noticing a file on its way.** Her own window cannot take a drop while she is pinned: macOS never offers a drag to a window in the SkyLight overlay Space. `FileCatcher` is an ordinary invisible window instead. While something is dragged near her, a small patch of it follows the pointer; if macOS says it is a file, the window covers her and takes the drop. The drag pasteboard's change count was tried first and does not move between drags.
- **Operations.** Dropping on her answers `copy`, for the plus on the pointer, though nothing is copied; else `generic`, else `link`; never `move`, which can make the source delete its own file. Dragging out offers `copy`, `move` and `generic`: Finder moves the file on the same disk, as from one of its own windows. `link` is left out because Finder prefers it and leaves an alias. The drag also carries `com.apple.finder.node`, as Finder's own do: dropped back in the same folder, the file is then left alone instead of duplicated. Its icon does not move to the drop point; no marker or operation tried made Finder do that for another application's drag.
- **Permission.** A file dropped on her is hers to read but not to pass on: from Downloads, Desktop or Documents the drag out silently carries nothing unless she may use the folder. `FolderAccess` reads the folder when the file is dropped, which makes macOS ask. If the answer is no, dragging the packet shows the file in Finder. macOS remembers the answer for whoever signed the app, so `build-app.sh` signs every build with the same self-signed certificate.
- **No answer.** An application that is stuck never reports the end of a drag. Two seconds after the button is up she stops waiting and keeps the packet.
- **Taking it back.** Dragging the packet takes the files; dragging anywhere else on her still carries Coco. If nothing accepts the drop, or it is dropped back on her, she keeps it: the catcher covers her for the whole drag, or the file would go to whatever lies under her. Clicking the packet shows the files in Finder. A double or a right click on it makes her let go. The menu says nothing of it: the human did not want a row there.
- **Where it hangs.** From the hat's anchors, which already follow her head in every frame. Head turned back (preening) is the one pose that does not work, so she does not preen with it.

## Checked on screen

macOS 27, pinned over every Space: a file from Downloads was given to her, permission was granted, and dragging the packet to the Desktop moved it, more than once. Not checked: a refused permission, other disks, applications other than Finder.
