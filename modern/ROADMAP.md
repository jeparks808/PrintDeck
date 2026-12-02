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
- [x] B10. Models…: import STL / OBJ (Files app, share sheet, a link), handy models, saved parts; Save part….
- [x] B11. Send to slicer (the solids' union as an STL, with progress, carrying on in the background). Until the
      Slice page (C) lands, it offers the STL to share / open in another slicer.
- [x] B12. Test - house design built in.

### C. Slice page (on the phone)
- [ ] C1. Slicing engine on iOS: CuraEngine 15.04 (with PrintDeck's patch) linked into the app as a library,
      since iOS can't run a separate program.
- [ ] C2. Model: built-in test shapes, STLs from the Files app / share sheet / "Open in", swipe to delete.
- [ ] C3. Placement: turn, tip, scale, reset; red when it doesn't fit the bed.
- [ ] C4. Presets: ElegooSlicer's Centauri Carbon printer / filament / process profiles, Save as…, "(modified)".
- [ ] C5. Filament slots (CANVAS): four rows with colour and preset, From CANVAS, print slot, flushing volumes
      with Calculate from colours.
- [ ] C6. Settings: every CuraEngine setting under Quality / Strength / Speed / Support / Others, Filament /
      Cooling, Extruder, with Advanced.
- [ ] C7. Prepare / Preview tabs, Slice plate with progress by phase, totals; stale marker.
- [ ] C8. Print plate / Upload only, ElegooSlicer-style file name, header and 144 × 144 thumbnail; slicing carries
      on in the background with progress on the dashboard.

### D. Printers and connection
- [ ] D1. SDCP (stock and OpenCentauri firmware): websocket status and commands, camera on port 3031, files and
      history, so the app works on a Centauri Carbon without COSMOS.
- [ ] D2. Find the printer on the network (UDP discovery for SDCP, and Moonraker), as well as typing an address.
- [ ] D3. Print options for SDCP printers (plate type, time-lapse, auto levelling), remembered.
- [ ] D4. Bed mesh on SDCP printers: the meshbridge helper and pasting a mesh.
- [ ] D5. 3D preview while an SDCP printer is busy: wait and retry.

## Beyond the iPad app
- Upload STL files (G-code upload is in batch 2), and the share sheet.
- Notifications while the app is closed (would need a small push service on the printer, or Live Activities).
- Home screen and Lock Screen widgets with the job's progress.
- Several printers, switched from the dashboard.
