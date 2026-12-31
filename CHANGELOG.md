# Changelog

## Unreleased
- Fix: an ExifTool crash, or a photo ExifTool skipped, could end in a green light. The run now stops with red before anything is uploaded or deleted, and the log names the files
- Fix: `.HIF` photos (camera HEIF) are now uploaded
- A photo or video of a type that isn't uploaded now ends in red instead of green. Everything else on the card is still uploaded and verified, but nothing is deleted. Camera previews (`.THM`, `.LRV`) don't count
- Fix: a `--dry-run` that failed left the card mounted
- Fix: after a power cut, `sd-uploader status` and `logs` could show an older run as the last one (the clock is behind until it syncs). They now pick the most recently written log, and a run never reuses an existing log name
- Docs: "Keeping it up to date": automatic security updates for the system, deliberate updates for SD Uploader
- CI: every pull request that passes the tests gets an installable preview build, to try on a Pi before merging

## 1.0.0 – 2026-11-01
First public release.

- Upload a camera card to Dropbox when it's inserted, sorted into date folders from each file's EXIF date
- Verify every file by its Dropbox content hash before calling a card done
- Delete exactly the verified files from the card (`DELETE=dry-run` by default)
- Never overwrites: identical files are skipped, name clashes get `_2`, `_3`, …
- Status light: three GPIO LEDs, the Pi's onboard LED, or none
- `sd-uploader` command: `setup`, `status`, `logs`, `run`, `test-leds`
- Guided Dropbox connection, App-folder access recommended
- Handles a full Dropbox, no internet, a card pulled out mid-run, and power cuts
- End-to-end test on FAT32 and exFAT card images, run in CI
