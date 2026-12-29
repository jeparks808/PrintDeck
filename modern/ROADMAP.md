# Modern PrintDeck roadmap

The goal: everything the iPad 1 app (`legacy/`) does, then more. Each batch is one pull request, tested on the
iPhone against the COSMOS printer.

## Batch 1 — machine control (done, #22)
- [x] Move / Home page: position, jog with steps (X/Y 0.1 · 1 · 10 · 50 mm, Z 0.05 · 0.1 · 1 · 10 mm), home, Z offset,
      preheat PLA / PETG, cool down, motors off, restart firmware.
- [x] Printer touchscreen mirror (port 8091 service, already on the printer).
- [x] Full-screen camera.
- [x] Print finished / failed / cancelled / paused alerts, as a banner and an iOS notification.

## Batch 2 — print control, history and files (done, #23)
- [x] Custom print speed (20–200 % slider), as well as the four presets.
- [x] Lifetime print time (the original firmware's count plus COSMOS's, as on the printer's About page).
- [x] Print history with totals; tap a job to print it again.
- [x] Delete and rename files.
- [x] Upload G-code from the Files app (optionally starting it) — the iPad app can't.

## Batch 3 — seeing the print (done, #24)
- [x] 3D toolpath viewer for files and the running job (SceneKit), coloured by filament, line type or height, with a
      layer slider. Every extrusion is shown (the iPad 1 only manages the outer walls).
- [x] Follows the running job line by line from the printer's position in the file, with a nozzle marker — the iPad
      follows by layer.
- [x] Follow in 3D: solid, lit lines, the current layer in a bright colour, an outline of what's left, and a nozzle that
      moves as the real one does, on time (Klipper's live position matched to the toolpath, with its next moves planned
      ahead; `pdcli <printer> follow` checks both against a running print). With the live camera in a corner, and
      snap-to views: the printer's camera, the front window, bird's eye, overview.

## Full parity list (2 Dec 2026)

Everything the iPad app does that the modern app still lacks, from a feature-by-feature comparison of
`legacy/README.md` and the legacy sources. Ticked as each lands.

### A. Dashboard, camera and pages
- [x] A1. Printer screen and camera together: side by side, screen large with the camera as picture in picture, or
      camera large with the screen as picture in picture; drag the small one to any corner; remembered.
- [x] A2. Camera: pause / resume (tap), and a camera on/off switch that saves Wi-Fi and battery.
- [x] A3. Keep the screen awake while PrintDeck is open (setting, on by default, as on the iPad).
- [x] A4. CANVAS page: a big tile per slot (spool colour, type, brand, hex colour, nozzle range, "feeding the
      nozzle"), plus connected / feeding / auto-refill / loaded state. (Nozzle range and auto-refill come from
      SDCP printers, so they arrive with D1.)
- [x] A5. Temperatures page: average as well as min / max, and quick presets on each heater's graph.
- [x] A6. Bed mesh: screw turns for each corner screw (M3, 0.5 mm per turn) with a Flip switch, relative to the
      highest corner.
- [x] A7. Move / Home: a live camera on the page, status tiles (temperatures, fans, motors, Z offset, speed), the
      light, and the files to print; each axis remembers its own step.
- [x] A8. Files: thumbnails in the list; in a file's details: layers, height, footprint on the bed, upload date and
      when it was last printed.
- [x] A9. Toolpaths cached on the phone (one per viewer), so reopening a file doesn't download it again.
- [x] A10. ••• menu: Reconnect, and Clear local cache (thumbnails, toolpaths, slicer scratch files).
- [x] A11. Print alerts as a full-screen alert with a sound (finished: chime, failed/paused: alarm), as well as the
      notification.
- [x] A12. `printdeck://` links (page, design, slice, mesh) for shortcuts and testing.

### B. Design (CAD) page
- [x] B1. Workplane: the 256 mm plate with a 10 mm grid; tap to select, drag to slide (snapped), orbit, pan, pinch,
      double-tap to fit; Select more.
- [x] B2. Shapes: box, cylinder, sphere, half sphere, cone, pyramid, roof, wedge, tube, torus, box hole and
      cylinder hole.
- [x] B3. Shape options: fillets / chamfers (box, cylinder, tube), sides, frustum top, smoothness; remade in mm on
      resize.
- [x] B4. Library parts: bolt, nut, threaded hole, screw hole, rounded hole, rounded box, round cylinder, gear;
      Edit part… on a placed part.
- [x] B5. Inspector: solid / hole, colour, size, position, lift, turn in steps, duplicate, delete, mirror, drop to
      plate, typed values.
- [x] B6. Move XYZ arrows with a ruler, Rotate rings with the protractor and snapping, Scale handles with %
      boxes and Uniform, Reset rotation, rotation readout.
- [x] B7. Align, Space evenly, Arrange in a grid; Pick shapes… list.
- [x] B8. Group / Ungroup with holes cut (CSG, in the background with progress), results saved with the design.
- [x] B9. Designs: autosave, New / Open / Duplicate / Rename / Delete, undo / redo (40 steps). Same `.pddesign`
      format as the iPad, so designs move between the apps.
- [x] B10. Models…: import STL / OBJ / 3MF (Files app, share sheet, a link), handy models, saved parts; Save part….
- [x] B11. Send to slicer (the solids' union as an STL, with progress, carrying on in the background), then
      Slice it opens it on the Slice page (or share / open it in another slicer).
- [x] B12. Test - house design built in.

### C. Slice page (on the phone)
- [x] C1. Slicing engine on iOS: CuraEngine 15.04 (with PrintDeck's patch) linked into the app as a library,
      since iOS can't run a separate program.
- [x] C2. Model: built-in test shapes, STL / OBJ / 3MF files from the Files app / share sheet / "Open in", swipe to delete.
- [x] C3. Placement: turn, tip, scale, reset; red when it doesn't fit the bed.
- [x] C4. Presets: ElegooSlicer's Centauri Carbon printer / filament / process profiles, Save as…, "(modified)".
- [x] C5. Filament slots (CANVAS): four rows with colour and preset, From CANVAS, print slot, flushing volumes
      with Calculate from colours.
- [x] C6. Settings: every CuraEngine setting under Quality / Strength / Speed / Support / Others, Filament /
      Cooling, Extruder, with Advanced.
- [x] C7. Prepare / Preview tabs, Slice plate with progress by phase, totals; stale marker.
- [x] C8. Print plate / Upload only, ElegooSlicer-style file name, header and 144 × 144 thumbnail; slicing carries
      on in the background with progress on the dashboard.

- [x] C9. The plate in 3D, as in the iPad app and OrcaSlicer: drag the model to move it, twist to turn it, Orca's
      toolbar (Move, Rotate, Scale, Lay on face, Auto-orient, Centre, Reset) with exact X / Y, turn, tips and 45° leans,
      scale % or W / D / H in mm (locked or stretched), fit to the plate; red when off the plate; views (top, front,
      side, fit). Preview gets Orca's vertical layer slider with ▲▼, a slider through the moves of a layer, and a legend.
- [x] C10. Copies on the plate (1–64, in rows with a gap, Fill the plate, Arrange), sliced together. The iPad has one
      model per plate; different models on one plate would be a further step.

### E. Design page: Tinkercad ideas (from the user's Tinkercad screenshots)
- [x] E1. Select tool does everything by hand: white corner handles size the footprint, black edge handles stretch
      one side, the top handle sets the height (opposite side stays, snapped), the cone lifts it (shadow on the
      plate), curved arrows turn it; sizes show beside the box while dragging; tap a handle to type the number.
      Uniform and From centre toggles stand in for Tinkercad's Shift and Alt; a tipped shape keeps its handles
      on the face nearest the plate; the Z ring lies at its base; moving shows how far in X and Y.
      Move / Rotate / Scale stay as the precision tools.
- [x] E2. View controls on the canvas: view from top / front / back / left / right / angled, home, fit the
      selection, zoom in and out.
- [x] E3. Lock a shape (padlock): it can be picked but not moved, sized or turned by hand.
- [x] E4. Hide shapes and Show all (hidden shapes aren't sent to the slicer).
- [x] E5. Shape library by category (basic shapes, hardware, generators, text & models) with search and favourites
      (touch and hold a tile).
- [x] E6. Letters and numbers (text as a shape).
- [x] E7. Workplane: drop a temporary plate on any face and build on it.
- [x] E8. Ruler: place it and read the selection's distance from it, size and lift; tap a number to type it.
- [x] E9. Shape generators: star, heart, twisted prism (vase), spring, bent pipe, each with its settings.
- [x] E10. On-canvas Align and Mirror (dots and arrows on the selection, as in Tinkercad).

### F. AI and print analysis (beyond legacy)
Claude runs from the phone with the user's own API key (typed in the app, kept in the Keychain), or through the
printer's AI relay (port 8092) when it is running. Nothing runs a local model on the Linux PC.
- [x] F1. Describe it, get it (Design): type what you want, Claude builds it from the Design page's own shapes
      (boxes, cylinders, holes…) as an editable group, placed on the plate or the workplane. "Change it" sends the
      current shapes back with a new instruction.
- [x] F2. Slice check (Slice): a geometry report for the placed model (overhangs, bridges, thin walls, tall and
      narrow parts, first-layer contact), with rule-based advice that works offline; "Ask Claude" sends the report and
      settings and returns suggested changes (support type, speeds, walls, adhesion…), each applied with one tap.
- [x] F3. Speeds follow layer height: speeds are capped (and optionally raised) to the hotend's maximum volumetric
      flow for the layer height and line width, per material.
- [x] F4. Smart supports (beta): tree-style supports generated from the overhangs of the mesh, merged into branches,
      with tips that touch the part lightly; Claude can suggest where and how dense.
- [x] F5. Strength test (beta, not to be fully trusted): loads the sliced toolpath layer by layer (real walls and
      infill), applies a push, pull or weight, and shows the weakest layer and a safety factor; layer lines are
      treated as weaker than the lines themselves.
- [x] F6. Will it print? (beta, not to be fully trusted): a success score from the slice (unsupported overhangs,
      tipping, first-layer contact, thin towers, cooling, warping by material), with what to change.
- [x] F7. Design library icons and descriptions match the shapes they add.

### D. Printers and connection
- [x] D1. SDCP (stock and OpenCentauri firmware): websocket status and commands, camera on port 3031, files and
      history, so the app works on a Centauri Carbon without COSMOS. Tested against the simulator; not yet on the real
      printer.
- [x] D2. Find the printer on the network (UDP discovery for SDCP, and Moonraker), as well as typing an address.
- [x] D3. Print options for SDCP printers (plate type, time-lapse, auto levelling), remembered.
- [x] D4. Bed mesh on SDCP printers: the meshbridge helper, pasting a mesh, the last one fetched, and a demo mesh.
- [x] D5. 3D preview while an SDCP printer is busy: wait and retry.
- [x] D6. Smaller gaps found on a second pass through legacy: file pictures from the G-code header (brightened when
      dark), motor driver status on SDCP, and `printdeck://slice?model=&copies=&set=&go=1`.
- [x] D7. Last legacy pieces: your own ElegooSlicer / OrcaSlicer presets imported once ("From ElegooSlicer", made with
      `legacy/tools/import-user-presets.py`, kept out of git), the file list following the printer (a quiet check
      every 10 s), and the speed presets' notes (50 % · quiet …).

## Beyond the iPad app
- [x] Failure detection: Obico's open model (YOLOv2, 202 MB, downloaded once and checksum-checked) run on the phone's
      GPU with Metal; a camera picture every 10 s while printing, scored by Obico's published rules; a warning banner,
      sound and notification, and optional pause when it's sure. Tested on the phone against the simulator
      (`--camera-image`) and on the printer's own camera; not yet during a real failed print.
- [x] Failure detection in the background: the app stays running during a watched print (background audio), with
      the model on the CPU (Accelerate), since iOS refuses GPU work from background apps. Tested on the phone: it
      paused a simulated failure and notified while Settings was in front.
- Upload STL files (G-code upload is in batch 2), and the share sheet.
- Notifications while the app is closed (would need a small push service on the printer, or Live Activities).
- Home screen and Lock Screen widgets with the job's progress.
- Several printers, switched from the dashboard.
