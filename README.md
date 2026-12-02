# PrintDeck

> **Work in progress.** PrintDeck is used every day with a real Centauri Carbon, but it is an ongoing project. Don't
> treat a feature as working unless its README says it was checked on the real printer. Use it at your own risk, and
> keep an eye on prints started from it.

A live panel for the **Elegoo Centauri Carbon** 3D printer: camera, job progress, temperatures, fans, print control
and files. It works with stock or OpenCentauri firmware and with OpenCentauri **COSMOS** (Klipper + Moonraker).

## Two apps: legacy and modern
PrintDeck is two separate apps in one repository. They share a name, the printer and the docs, but no code.

- **[Legacy PrintDeck](legacy/README.md)** (`legacy/`) is the original, full-featured app for the **iPad 1** (iOS
  5.1.1, jailbroken). It does everything: the live panel, slicing on the iPad, a 3D Design page and the bed mesh.
- **[Modern PrintDeck](modern/README.md)** (`modern/`) is a new SwiftUI app for **current iPhones and iPads** (iOS
  17 and later). It's at stage 1: watching and controlling a printer running COSMOS. Slicing, design and the rest
  come over from the legacy app step by step.

| | Legacy (`legacy/`) | Modern (`modern/`) |
|---|---|---|
| **Devices** | iPad 1 only | iPhone and iPad, iOS / iPadOS 17 or later |
| **Built with** | Objective-C, UIKit and OpenGL ES, using [Theos](https://theos.dev) on Linux | Swift 6 and SwiftUI, using [xtool](https://github.com/xtool-org/xtool) on Linux (no Mac needed) |
| **Installed by** | Cydia on a jailbroken iPad (add the PrintDeck source), or one command from a computer; see [Install](legacy/README.md#install) | signing with an Apple developer account and installing over USB (`xtool dev`) |
| **Printer firmware** | stock and OpenCentauri (Elegoo's SDCP) and COSMOS (Moonraker), detected automatically | the same, detected automatically (SDCP tested against the simulator so far) |
| **Live panel** | camera, job, temperatures, fans, light, print speed, pause / resume / stop | the same |
| **Files** | list, details, 3D toolpath view, print with the printer's print options | the same, plus upload, rename and delete |
| **CANVAS** (multi-colour unit) | slots, spool colours, use in the slicer | the same |
| **Bed mesh** | 2D and 3D, on the real plate | the same (on Elegoo firmware: helper, paste, last fetched) |
| **Move / Home, preheat** | yes | yes |
| **Slicer on the device** | yes (CuraEngine 15.04 with ElegooSlicer / Orca presets) | yes, the same engine and presets, with a 3D plate, copies and AI checks |
| **3D Design page** | yes | yes, with Tinkercad-style tools and Describe it (Claude) |
| **Printer touchscreen** (COSMOS) | yes, on the Camera page | yes |
| **Failure detection** | no | yes: [Obico](https://github.com/TheSpaghettiDetective/obico-server/tree/release/ml_api)'s model watches the camera on the phone, also in the background; it warns, and can pause |
| **Downloads** | the Cydia source `https://jeparks808.github.io/PrintDeck/`, and `.deb` files on the [Releases](https://github.com/jeparks808/PrintDeck/releases) page | none yet: build it yourself |
| **Changes** | [legacy/CHANGELOG.md](legacy/CHANGELOG.md) | the commit history of `modern/` |

Which one to use: on an iPad 1, legacy. On anything newer, modern. Modern's SDCP support (stock and OpenCentauri
firmware) has so far been tested against the simulator only; legacy's has been used on the real printer.

## Shared by both

- [`docs/`](docs/): [COSMOS](docs/COSMOS.md) (what changes on Klipper firmware, backups and rollback) and
  [FEATURES](docs/FEATURES.md) (what PrintDeck adds over the printer's web page and ElegooSlicer, with screenshots).
- [`sim/`](sim/): virtual printers for testing without the real one. `printdeck_sim.py` speaks SDCP,
  `cosmos_sim.py` is Klipper + Moonraker, and `cosmos_check.py` walks PrintDeck's features against either the
  simulator or a real COSMOS printer.
- [`tools/`](tools/): printer-side helpers: `backup-printer.sh` (a full backup before a firmware change) and
  `screen-mirror/` (shows the printer's touchscreen in PrintDeck).

## Logging in to the printer over SSH
OpenCentauri firmware runs an SSH server. Its default login is user **`root`**, password **`OpenCentauri`**
(case sensitive). Change it with `passwd` once you're in. OpenCentauri also leaves an unauthenticated root shell on
TCP 4567, so anyone on the Wi-Fi can take over the printer until you change the password and turn that shell off.

## License
PrintDeck is free software under the **GNU Affero General Public License v3.0**; see [LICENSE](LICENSE). That covers
both apps, `sim/`, `tools/` and `legacy/meshbridge/`. CuraEngine (`legacy/engine/CuraEngine`) is also AGPL-3.0,
from Ultimaker. Failure detection by [Obico](https://github.com/TheSpaghettiDetective/obico-server/tree/release/ml_api):
the modern app downloads Obico's model (AGPL-3.0) on first use; it isn't stored in this repository. The bundled handy models and slicer profiles keep their own authors' terms (see
[legacy/README.md](legacy/README.md#credits)).

## Contributors
- [jeparks808](https://github.com/jeparks808): creator and maintainer. Owns the project, its design and direction,
  and tests everything on the real printer and iPad.
- [Claude](https://github.com/claude) (Anthropic's AI, through Claude Code): co-wrote the code, the reverse
  engineering and the docs. It is credited on every commit as a co-author.
