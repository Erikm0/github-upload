# LocSim for iPhone

A VPN-style location switcher that runs on the iPhone: pick a country, tap it, and you appear there. It also has **Save my location** and **Show saved spot** buttons.

It is a fork of [Locus](https://github.com/ChrisMack32/Locus) 1.0.3 (MIT) with a new **Connect** tab. The original Locus map stays in the second tab.

**Full guide: [../docs/05-iphone-app.md](../docs/05-iphone-app.md)**. It covers how it works, what "no PC" means for each iOS version, building with GitHub Actions, sideloading, pairing, and limitations.

Status: syntax-checked only, not yet compiled or tested on a device. Find My support is unverified.

Quick reference:

```bash
python tools/build_countries.py
```
regenerates `Locus/Resources/Countries.json` from `tools/countries_data.py`.

```bash
python tools/verify_countries_online.py
```
checks every city against OpenStreetMap (about 4 minutes).

```bash
python tools/swift_syntax_check.py
```
syntax-checks the Swift sources without a Mac (`pip install tree-sitter tree-sitter-swift`).

The cloud build is `.github/workflows/ios-build.yml` (in the repository root).

`Vendor/idevice/libidevice_ffi.a` is not stored here (95 MB). The build downloads it from upstream commit `bd0c1c39509ddc76ffe2c295624df903132b556f` and verifies SHA-256 `05e6f58f082ee9f866a60763debe9b016e003005d424ac227b8d459686a2b575`.
