# PrintDeck for current iPhones and iPads

> This is **modern PrintDeck**, in `modern/`. The original, full-featured iPad 1 app is **legacy PrintDeck**, in
> [`legacy/`](../legacy/README.md). They are separate apps with no shared code; the
> [main README](../README.md#two-apps-legacy-and-modern) compares them.

> **Work in progress: stage 1 (monitor and control).** A new SwiftUI app for iOS / iPadOS 17 and later. It's built on
> **Linux** with [xtool](https://github.com/xtool-org/xtool); no Mac is needed.

It talks to Klipper printers through **Moonraker**, such as the Centauri Carbon running OpenCentauri **COSMOS**, and to
the Centauri Carbon on Elegoo's own firmware (stock or OpenCentauri patched) through **SDCP**, its websocket protocol.
It finds out which one answers at an address by itself. SDCP is tested against the simulator (`sim/printdeck_sim.py`)
so far, not yet on the real printer.

## What works so far
- **Connect** by typing the printer's address, or **Find printers on this Wi-Fi**: Elegoo printers answer SDCP's UDP
  discovery and Moonraker printers answer on port 80 or 7125. (iOS only lets apps broadcast with a special entitlement,
  so PrintDeck asks every address on the local network instead.)
- **Elegoo firmware (SDCP):** status, camera, CANVAS slots (with nozzle ranges and auto-refill), files with pictures
  and details, history, upload with progress, print, pause / resume / stop, temperatures, fans, speed, light, jog and
  home, and the motor drivers' status. Before every print, **Print options** offers the printer's own start-screen
  choices (plate type, time-lapse, level the bed first), remembered. Pages hide what the firmware can't do (Z offset,
  motors off, restart, rename, the printer screen mirror).
- **Dashboard:** the live camera (MJPEG), the current job with progress, layer, elapsed time, time left and finish
  time, Pause / Resume / Cancel (Cancel asks first), and nozzle / bed / chamber temperatures with a one-minute graph.
  Tap the nozzle or bed to set a target. There are also the part, aux and case fans, the case light, and print speed
  presets.
- **Temperatures:** a page with a graph per heater and a colour key, styled like the iPad app.
- **CANVAS:** a card with the filament slots and their spool colours.
- **Bed mesh:** the probed mesh in 2D and 3D, drawn on the Centauri Carbon's real plate with Front / Back / Left /
  Right marked. On Elegoo's firmware, which can't send its mesh, it comes from the meshbridge helper on the printer
  (`legacy/tools/install-meshbridge.sh`), a pasted mesh (a `[bed_mesh]` block, `BED_MESH_OUTPUT` or JSON), or the last
  one fetched; there's also a demo mesh. It reloads by itself after the printer levels the bed.
- **Files:** the printer's G-code, with the slicer details and thumbnail, and **Print this file** (it asks first).
  When the printer has no picture of a file (Elegoo's firmware only keeps pictures of files it has printed), the one the
  slicer put in the G-code header is used; pictures of dark filament are brightened, and all are cached on the phone.
- **Move / Home:** the head's position and which axes are homed, jog X / Y / Z with a choice of step, Home All / X / Y / Z,
  Z offset in 0.02 mm steps (also during a print), Preheat PLA or PETG, Cool down, Motors off, and Restart firmware
  when Klipper is down. The same commands the iPad app sends.
- **Printer screen:** the printer's own touchscreen, which you can tap and scroll, through PrintDeck's screen mirror
  service on the printer (`tools/screen-mirror/install.sh <printer-ip>`).
- **Camera:** tap the camera card for a full-screen view (pinch to zoom, double-tap to reset), with the case light switch.
- **Print history:** every job with its time, filament and result, lifetime print time and totals; tap a job to
  print it again. The dashboard shows the lifetime figure under the job.
- **Files:** swipe a file to rename or delete it, and upload G-code from the Files app (and print it straight away).
- **Speed:** a 20–200 % slider next to the four presets.
- **3D toolpath:** "View in 3D" on the job card and in a file's details. Drag to turn, pinch to zoom, two fingers to
  move; colour by filament, line type or height; the slider steps through the layers. For the running job (**Follow in
  3D**) printed lines are solid and lit, the layer being printed is in a bright colour, what's left is a light outline
  (it can be hidden), and the nozzle moves as the real one does: Klipper's live position, matched to the toolpath, and
  between and beyond its reports the next moves worked out as Klipper does (G-code speeds, print speed, acceleration
  and corner limits), so it stays on time (on Elegoo's firmware it follows by layer). The live camera sits in a
  corner: tap it to swap, drag it, or pick another layout. It looks from where the printer's own camera sits, so the
  two match; the buttons below snap to the front window, a bird's eye view or an overview. Large files take a while to
  download from the printer (about 3 MB/s).
- **Print alerts:** a banner and a notification when a print finishes, fails, is cancelled or pauses (while the app is
  open).
- **Models in:** STL, OBJ and 3MF, from Files, the share sheet or a link, to the Design page or the slicer. A 3MF (from Claude
  3D Builds, ElegooSlicer, OrcaSlicer or a CAD program) comes in as everything on its plate, in one piece and without its
  colours; modifiers and support blockers are left out. A second file with the same name is kept beside the first.
- **AI (Claude):** on the Design page, *Describe it* turns a sentence into an editable model made of the page's own
  shapes (and *Change it* revises it). On the Slice page, the Check tab gives advice from rules and from Claude, applied
  with one tap. Claude is asked from the phone with your own API key (typed in AI settings and kept in the Keychain),
  or through the printer's AI relay (`tools/ai-relay`). No language model runs on the phone or on your computer.
- **Failure detection:** failure detection by [Obico](https://github.com/TheSpaghettiDetective/obico-server/tree/release/ml_api).
  Turn it on in ••• → Failure detection and download the model once (202 MB, from Obico's GitHub release, checked
  against its published SHA-256). While a print runs, it looks at a camera picture every 10 s with Obico's model, run
  on the phone's GPU (Metal Performance Shaders Graph, 0.03 s a picture), and scores the print by Obico's rules: the first 30 pictures are never judged, scores are smoothed, and the camera's normal level is
  subtracted. You get a banner with the picture and the boxes, a sound and a notification; it can also pause the print
  when it's sure (off by default). *Looks fine* teaches it that camera's normal level. Nothing leaves the phone.
  **In the background** it keeps watching until the print ends (*Keep watching in the background*, on by default).
  PrintDeck stays running by playing silence through iOS's background-audio mode, mixed with other audio. The model
  runs on the CPU there, because iOS refuses GPU work from background apps: PrintDeckCore's `DarknetCPU` with
  Accelerate takes 0.13 s a picture, and its output matches the GPU's to 0.00002. The app lets go after 10 minutes
  without an answer from the printer, and swiping it away stops it. If Elegoo's camera has gone off (after a printer
  restart), it is switched back on.
  `printdeck://failurewatch?image=<url>` runs the model on any picture as a test. The simulator's `--camera-image`
  shows a picture of your choice as the camera (copy another over it mid-print to stage a failure).
- **Your slicer presets:** the user presets saved in ElegooSlicer and OrcaSlicer on the build computer join the app's
  own presets once (marked "From ElegooSlicer"). Make them with
  `python3 legacy/tools/import-user-presets.py --out modern/Sources/PrintDeck/Imported/ImportedPresets.plist` before
  building; the file stays out of git (see `Sources/PrintDeck/Imported/README.md`).
- **Slice copies:** the Copies tool puts up to 64 copies of the model on the plate, in rows with a gap you choose,
  moved, turned and scaled together; **Fill the plate** picks the most that fit.
- **Slice extras:** speeds follow the layer height (capped to the hotend's flow), smart tree-style supports (beta),
  and two beta checks of a slice: *Will it print?* and a *Strength test*. Both are estimates, not to be fully trusted.

See [ROADMAP.md](ROADMAP.md) for what's next.

## Layout
- `Sources/PrintDeckCore`: printer communication and models (`PrinterClient` with `MoonrakerClient` and `SDCPClient`,
  `PrinterDiscovery`, `PrinterSnapshot`, MJPEG splitter, the slicer and design code).
  It has no UI, and it builds and is tested on Linux.
- `Sources/PrintDeck`: the SwiftUI app (iOS only; wrapped in `#if os(iOS)` so the package builds on Linux).
- `Sources/pdcli`: a command-line check against a printer: status, files, history, `discover`, and (only against the
  simulator on 127.0.0.1) `exercise`, which runs every command.
- `Tests/PrintDeckCoreTests`: tests using replies saved from a real Centauri Carbon running COSMOS, and SDCP replies
  in the shape the printer sends.

## Building on Linux
One-time setup: install Swift 6.4 (for example with [swiftly](https://www.swift.org/install/linux/)) and
[xtool](https://xtool.sh/documentation/xtooldocs/installation-linux), then run `xtool setup` (sign in to Apple and point
it at `Xcode.xip`).

```bash
cd modern
swift test                                    # core tests, on Linux
swift run pdcli 192.168.0.185                 # read the printer's status
swift run pdcli discover                      # find printers on the network
xtool dev                                     # build, sign and install on the connected iPhone / iPad
```

The first install on a device needs **Developer Mode** turned on (Settings → Privacy & Security). With a free Apple
account, the app has to be reinstalled every 7 days. With a paid Apple Developer Program membership it lasts a year,
and `xtool dev` registers a new device with the team the first time it's plugged in.

## Trying changes on the phone from Linux
There's no iOS Simulator on Linux, so quick try-and-look happens on the real iPhone over USB:
[`tools/phone/phone.sh`](../tools/phone/phone.sh) installs a debug build, starts and quits the app, opens pages, taps
buttons and segments, steps steppers, types into text fields, scrolls, takes screenshots and reads the app's log.

```bash
tools/phone/phone.sh setup                       # once: pymobiledevice3 in a Python venv, developer disk image
tools/phone/phone.sh install                     # build and install a debug build (about a minute)
tools/phone/phone.sh launch                      # start (or restart) the app; `quit` closes it
tools/phone/phone.sh open "printdeck://page?name=slice"
tools/phone/phone.sh elements                    # what's on screen, with labels and frames
tools/phone/phone.sh tap "Slice plate"           # or: tap X Y (points)
tools/phone/phone.sh tap "Search shapes"; tools/phone/phone.sh type "cylinder"
tools/phone/phone.sh shot screen.png
```

Taps, typing and pages go through `DevRemote` ([`Sources/PrintDeck/DevRemote.swift`](Sources/PrintDeck/DevRemote.swift)),
a small control that only **debug** builds contain. It listens on the phone's loopback address (port 17990), so only a
computer on USB can reach it; the script forwards it through usbmuxd. Drags, pinches and two-finger twists (the 3D
views) aren't covered: check those by hand.
