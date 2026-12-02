# Modern PrintDeck roadmap

The goal: everything the iPad 1 app (`legacy/`) does, then more. Each batch is one pull request, tested on the
iPhone against the COSMOS printer.

## Batch 1 — machine control (this batch)
- [x] Move / Home page: position, jog with steps (X/Y 0.1 · 1 · 10 · 50 mm, Z 0.05 · 0.1 · 1 · 10 mm), home, Z offset,
      preheat PLA / PETG, cool down, motors off, restart firmware.
- [x] Printer touchscreen mirror (port 8091 service, already on the printer).
- [x] Full-screen camera.
- [x] Print finished / failed / cancelled / paused alerts, as a banner and an iOS notification.

## Batch 2 — print control and history
- [ ] Custom print speed (slider or number), as well as the four presets.
- [ ] Print options before starting a file (as on the iPad).
- [ ] Lifetime print time and a print history list (Moonraker's job history).
- [ ] Delete and rename files.

## Batch 3 — seeing the print
- [ ] 3D toolpath viewer for files and the running job (Metal or SceneKit; far faster than the iPad 1's).

## Batch 4 — designing and slicing
- [ ] Design (CAD) page with the iPad's shapes and the `.pddesign` format, so designs move between the two apps.
- [ ] Slicing: CuraEngine can't run as a separate program on iOS, so it would have to be linked in as a library, or
      sliced on the printer / another computer. Needs a decision before work starts.
- [ ] AI models from a prompt (Claude in the cloud, or a local model on another device), sharing the printer relay
      being built for the iPad (branch `legacy-ai-models`).

## Batch 5 — other printers
- [ ] SDCP printers (stock Elegoo firmware) and discovery on the network (needs Apple's multicast entitlement).

## Beyond the iPad app
- Upload G-code or STL files from the Files app and share sheet.
- Notifications while the app is closed (would need a small push service on the printer, or Live Activities).
- Home screen and Lock Screen widgets with the job's progress.
- Several printers, switched from the dashboard.
