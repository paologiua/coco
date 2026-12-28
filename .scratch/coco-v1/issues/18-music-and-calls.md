# 18 — Music and calls

Type: task
Status: resolved

## Question

Coco reacts by herself to what the Mac is doing: she dances when music plays, and keeps out of the way during a video call. No permission may be asked for. Either can be turned off in Settings.

## Design

- **Reading.** `SystemActivity` asks once a second, off the main thread: CoreAudio whether the default output is running, CoreMediaIO whether any camera is. Each has its own setting, and what is off is not asked about at all.
- **Music.** Three seconds of sound before she believes it, so alerts go by; she stops as soon as the device does. The output also runs during a call, so a process that records and plays at the same time rules the music out, whatever the camera setting.
- **Limit.** An application may keep the output open after a pause, or play silence. She then goes on until it lets go: hearing the difference would need permission to record audio.
- **Dancing.** Bouts of 4 to 8 seconds with 16 to 32 between them, only when standing still, so the rest of her life goes on during hours of music.
- **Call.** `keepsQuiet` in the driver is Focus or a call, so she perches, startles in place and changes Space as in Focus. A game already under way is left to finish. Focus ending during a call is not celebrated.
