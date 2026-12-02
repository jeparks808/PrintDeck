# Changelog

Each release's .deb is attached to its [GitHub release](https://github.com/jeparks808/PrintDeck/releases) and published
to the Cydia source. The README's [Install](README.md#install) section lists the ways to put it on an iPad.

Entries before the move to `legacy/` use the old paths from the repository root (for example `tools/make-profiles.py`
is now `legacy/tools/make-profiles.py`).

## Unreleased
- **Easier installs.** PrintDeck has a Cydia source: add `https://jeparks808.github.io/PrintDeck/` in Cydia and
  install it from there, with updates in the Changes tab (the iPad needs TLSFix for today's HTTPS).
  `legacy/tools/install-on-ipad.sh <ipad-address>` installs the newest release from a Linux or macOS computer in one
  command, with no TLSFix needed. The README has a new Install section.

## 0.3.0 (2 Dec 2026)
- The app's own version number is now 0.3.0. It had said 0.1.0 since the first release.
- **Send to slicer and slicing carry on in the background.** Go back to the dashboard while a design is being
  combined or a plate is being sliced or uploaded: the Design card and the Files card show small progress bars,
  and the Slice page opens by itself when the model is ready and again when slicing ends. The Design page shows
  Send to slicer's progress on a bar too (it had only a spinner).
- `tools/install-test-models.sh` installs a small test design (a house of basic shapes) on the iPad.
- **Resume after Pause works on COSMOS for prints sliced on the iPad.** COSMOS's `RESUME` reheats the nozzle to the
  temperature its `START_PRINT` macro saves, which the iPad's start G-code never set, so Resume reheated to 0° and
  stopped with "Extruder not hot enough to kick". The start G-code now saves the nozzle temperature for it. Re-slice
  files made with an earlier build.
- **Tested on the real printer on COSMOS:** temperatures, fans, print speed, Move / Home (homing, jogging, Z offset,
  preheat, cool down, motors off), the light, printing, live layer progress, and Pause / Resume / Stop. The README's
  testing notes list them.
- **Prints sliced on the iPad home the printer on COSMOS.** The start G-code wrote `G28 ;home`, and COSMOS's homing
  macro reads the comment as the axes to home, so it homed none of them. The heaters warmed up, then the print ended
  with "Must home axis first". The start G-code now has a plain `G28`. Re-slice files made with an earlier build.
- **Printing from PrintDeck is confirmed on the real printer (OpenCentauri firmware).** Files sliced on the iPad
  and started with **Print plate** printed on 22 and 23 Nov 2026, with the full five-field start command.
  Pause/resume/stop, the auto bed levelling and time-lapse options, and starting from a CANVAS slot other than 1
  have since been checked on real prints too. The README lists them all as tested on the real printer.
- The README notes that these checks were on OpenCentauri, and that real-printer testing on COSMOS is in progress.
- **Printer touchscreen on the Camera page (COSMOS).** **Touchscreen** shows the printer's own screen, live, beside
  the camera, and taps and drags on it reach the printer. It needs PrintDeck's small mirror service on the printer:
  `tools/screen-mirror/install.sh <printer-ip>`.
- **Larger touchscreen on the Camera page.** The touchscreen fills the page with the camera in a small window in one
  corner, like picture in picture on FaceTime. Drag the camera to another corner; **Side by side** switches back.
  Swipes on the touchscreen no longer risk closing the page.
- **Lifetime print time can't be edited any more.** On COSMOS, PrintDeck reads the stock firmware's total from the
  printer (`/board-resource/sysconf.cfg`, which Moonraker serves) and adds COSMOS's own print time. The
  ••• → Lifetime print time… entry is gone, and a total typed in earlier is no longer used.
- **The Files list follows the printer on COSMOS.** Files added, deleted or renamed on the printer (Mainsail, its
  touchscreen, another app) show up within a second, instead of only after reconnecting.

## 0.2.2 (23 Nov 2026)
- Release builds no longer carry the builder's own slicer presets (`Resources/ImportedPresets.plist`, made by
  `tools/import-user-presets.py`). That file is now kept out of git, and `make package FINALPACKAGE=1` leaves it out.
  Use the script to import your own ElegooSlicer and OrcaSlicer presets into a build of your own.
- The README has a work-in-progress note, OpenCentauri's default SSH login, a License section (AGPL-3.0) and a
  Contributors list.

## 0.2.1 (23 Nov 2026)
- **Bed mesh drawn to scale on the real plate.** The view shows the Centauri Carbon's plate outline and its 256 mm
  printable square, and places the probed area where the printer probed it. There is one grid line and one dot per
  probe point, and a dashed line marks the probed footprint. The panel lists the probe count, spacing and X/Y range.
- The mesh view opens from the front-left, as you stand at the printer. Overlapping parts of the surface are drawn
  far-first, and the demo mesh spans 20–246 mm like a real one.
- [docs/FEATURES.md](../docs/FEATURES.md): what PrintDeck adds over the printer's web page and ElegooSlicer, with
  screenshots.

## 0.2.0 (23 Nov 2026)
- **Slice** STL files on the iPad (CuraEngine 15.04 with gyroid infill), using ElegooSlicer's stock Centauri Carbon
  profiles and your own presets.
  - **Four CANVAS filament slots**, with **From CANVAS** to copy the loaded spools and a **Flushing volumes** editor
    that uses ElegooSlicer's colour rule.
  - **Print options**: plate type, time-lapse and auto bed levelling.
  - The printer's screen shows thumbnails of G-code sliced on the iPad.
- **Design**: a Tinkercad-style modeller with parametric bolts, nuts, threaded holes and gears; Move, Rotate and
  Scale tools; hole cutting by grouping, which runs in the background with a progress bar; and **handy models**.
- **Bed mesh** in 3D with corner-screw tramming hints. `tools/install-meshbridge.sh` installs the helper on the
  printer and starts it at every boot.
- **CANVAS** card and page, **COSMOS** (Klipper + Moonraker) support, **Clear local cache**, and a clearer 3D
  preview while the printer is busy.

## 0.1.0 (19 Nov 2026)
- The first build: a live panel for the Centauri Carbon over SDCP. It shows the camera, the job's progress,
  temperatures with graphs, and fans. It controls pause/resume/stop, temperatures, fans, print speed and the light,
  and it can start prints from the printer's files. A full-screen alert with a sound appears when a print finishes,
  fails or pauses.
