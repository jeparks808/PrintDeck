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

## Batch 3 — seeing the print (this batch)
- [x] 3D toolpath viewer for files and the running job (SceneKit), coloured by filament, line type or height, with a
      layer slider. Every extrusion is shown (the iPad 1 only manages the outer walls).
- [x] Follows the running job line by line from the printer's position in the file, with a nozzle marker — the iPad
      follows by layer.

## Batch 4 — designing and slicing
- [ ] Design (CAD) page with the iPad's shapes and the `.pddesign` format, so designs move between the two apps.
- [ ] Slicing: CuraEngine can't run as a separate program on iOS, so it would have to be linked in as a library, or
      sliced on the printer / another computer. Needs a decision before work starts.
- [ ] AI models from a prompt (Claude in the cloud, or a local model on another device), sharing the printer relay
      being built for the iPad (branch `legacy-ai-models`).

## Batch 5 — other printers
- [ ] SDCP printers (stock Elegoo firmware) and discovery on the network (needs Apple's multicast entitlement).
- [ ] Print options before starting a file (plate side, time-lapse, levelling). Only SDCP printers use them; COSMOS
      starts prints without them, which is why they aren't in batch 2.

## Beyond the iPad app
- Upload STL files (G-code upload is in batch 2), and the share sheet.
- Notifications while the app is closed (would need a small push service on the printer, or Live Activities).
- Home screen and Lock Screen widgets with the job's progress.
- Several printers, switched from the dashboard.
