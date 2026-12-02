# Imported slicer presets

`ImportedPresets.plist` here (not in git) holds the user presets saved in ElegooSlicer and OrcaSlicer on the build
computer, translated into PrintDeck's slicing settings. The app adds them to its own user presets once ("From
ElegooSlicer" / "From OrcaSlicer"); one you delete in the app stays deleted. Make or refresh it, then rebuild:

```bash
python3 legacy/tools/import-user-presets.py --out modern/Sources/PrintDeck/Imported/ImportedPresets.plist
```
