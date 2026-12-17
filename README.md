<div align="center">

<img src="ios-app/AppIcon.xcassets/AppIcon.appiconset/icon-1024.png" alt="LegoMarveliOS App Icon" width="128" style="border-radius: 28px;" />

# LegoMarveliOS

**Static recompilation and iOS runtime that turns your own Xbox 360 copy of LEGO Marvel Super Heroes into a native ARM64 iPhone / iPad app — Direct Metal, up to 120 FPS ProMotion, and custom LEGO-styled touch controls.**

![Platform](https://img.shields.io/badge/platform-iOS%2018%2B%20%2F%20iOS%2026%20Metal-black)
![CPU](https://img.shields.io/badge/CPU-native%20ARM64-blue)
![Graphics](https://img.shields.io/badge/graphics-Direct%20Metal%20%2B%20Vulkan-orange)
![Frame Rate](https://img.shields.io/badge/FPS-30%20%2F%2060%20%2F%20120%20ProMotion-brightgreen)
![Controls](https://img.shields.io/badge/controls-LEGO%20Touch%20%2B%20Gamepad-yellow)

<br/>

<img src="docs/gameplay-120fps.jpg" alt="LEGO Marvel Super Heroes running on iPhone at 113 FPS (14% CPU, 74% GPU, 0.99 GB RAM, Heat Normal) with LEGO-styled touch controls" width="820" />

<br/>

<img src="docs/gameplay-nyc.jpg" alt="Iron Man and Hulk in New York City with custom LEGO stud and brick touch controls on iPhone" width="820" />

</div>

The PowerPC code of `default.xex` (`Marvel.master.pe`) is statically translated to C++ ahead of time with [ReXGlue](https://github.com/rexglue/rexglue-sdk) (`v0.13.1`) and compiled directly to native ARM64 with `-O2`. There is no CPU interpreter, no JIT, and no jailbreak required. Graphics render directly to Apple **Metal** through the [XeniOS](https://github.com/xenios-jp/XeniOS) renderer (with automatic Vulkan/MoltenVK fallback).

**No game files, game code, or assets are included in this source repository.** To build and run the app, you must supply your own legally owned Xbox 360 disc image (`.iso`) or extracted game files.

*Unofficial. Not affiliated with or endorsed by TT Games, Warner Bros. Interactive Entertainment, LEGO, or Marvel.*

---

## Performance & Features

- **Up to 120 FPS ProMotion:** Verified on iPhone at **113 FPS · 14% CPU · 74% GPU · 0.99 GB RAM · Heat Normal** (and **30 FPS · 12% CPU · 27% GPU** in 30 FPS mode). Includes `CADisableMinimumFrameDurationOnPhone`, a 120 Hz `CADisplayLink` booster, and an in-game **30 / 60 / 120 / Max** FPS toggle in Settings.
- **Direct Metal + Prebuilt Shaders:** Uses `librexgpu-xenos-metal.dylib` (XeniOS `0761cac`) with `--gpu.xenos.store_shaders=true` and `--metal_prebuild_stored_pipelines=true` so recorded shaders prebuild behind a **Preparing shaders** progress screen before gameplay starts.
- **True Fullscreen HOR+ Widescreen Mod (`game_fixes.cpp`):** Hooks `NuGetScreenAspectRatio` (`sub_82575940`) and `NuCameraUpdateAspect` (`sub_825334C8`) to render native iPhone ultrawide aspect ratios (e.g. `19.5:9`) with expanded horizontal FOV and **zero image stretching**. Switch live between **16:9**, **Wide (True Fullscreen)**, and **Stretch** from the top bar.
- **Optional Arabic Localization (`ios-app/arabic_lang.h` + `scripts/patch_arabic_gamedat.ps1`):**
  - **App UI:** Auto-detects iPhone system language (English for English/international users, Arabic for Arabic users) with a manual **Auto / العربية / English** toggle in Settings.
  - **Optional In-Game Arabic Mod:** Arabic players who own the PC Arabic localization can optionally patch their extracted Xbox 360 `GAME.DAT` (and restore original English anytime with `-Restore`) using [`scripts/patch_arabic_gamedat.ps1`](scripts/patch_arabic_gamedat.ps1):
    ```powershell
    # Apply optional in-game Arabic mod (creates reversible ~500 KB backup first)
    powershell -ExecutionPolicy Bypass -File scripts/patch_arabic_gamedat.ps1 `
      -GameDatPath "C:\path\to\ExtractedX360\GAME.DAT" `
      -SteamGameDatPath "C:\Program Files (x86)\Steam\steamapps\common\LEGO Marvel Super Heroes\GAME.DAT"

    # Restore exact original English GAME.DAT anytime
    powershell -ExecutionPolicy Bypass -File scripts/patch_arabic_gamedat.ps1 `
      -GameDatPath "C:\path\to\ExtractedX360\GAME.DAT" -Restore
    ```
- **Thermal & Frame-Pacing Hooks (`game_fixes.cpp`):**
  - `sub_83092890`: Replaces the Xbox 360 D3D `db16cyc` GPU spin-wait loop with `sched_yield` / `nanosleep` to eliminate 100% CPU core spin and phone overheating.
  - `sub_8308A700`: Caches disconnected `XInputGetState` slots (players 2–4) for 500 ms.
  - `sub_83098D20`: Promotes the `VdSwap` render thread to `QOS_CLASS_USER_INTERACTIVE`.
- **Native Low-Latency Audio:** Custom `AVAudioSession` / `RemoteIO` driver (`ios-app/remoteio.mm`).

---

## Verified Disc Revision

| Field | Value |
| --- | --- |
| Game | LEGO Marvel Super Heroes (Xbox 360) |
| Original PE | `Marvel.master.pe` |
| Title ID | `57520835` |
| Media ID | `2B718CEF` |
| Version | `0.0.0.2` |
| Executable | `default.xex` (`8,454,144` bytes) |
| SHA-256 | `45b33d741d4aeada130f3896e629183e80c5e3a2def9dfdfe7a08825e51d851a` |
| `setjmp` / `longjmp` | `0x830E1300` / `0x830E0FE0` |

---

## Build from Source

### Prerequisites
- A Mac with **Xcode 26+** (iOS 26 SDK + `MetalToolchain` for Direct Metal; Xcode 16+ works for Vulkan/MoltenVK)
- `cmake`, `ninja`, `python3`, `git`
- Your own Xbox 360 `.iso` (or extracted `default.xex`) matching the verified revision above

### One-Command macOS Build
```bash
xcodebuild -downloadComponent MetalToolchain   # once, for Direct Metal on Xcode 26+
chmod +x build-ios-ipa.sh build-metal-driver.sh metal-driver/build-ios.sh
BUILD_METAL=1 ./build-ios-ipa.sh /path/to/LegoMarvel.iso
```

*(To build without iOS 26 SDK using Vulkan/MoltenVK, pass `BUILD_METAL=0`.)*

The unsigned app package is created at:
```text
local/LegoMarvel-iOS-unsigned.ipa
```

### Build via GitHub Actions (No Mac Needed)
1. Fork or clone this repository as **Private**.
2. Place your `default.xex` at `assets/default.xex` (or set a private `LEGOMARVEL_XEX_URL` repository secret).
3. Open **Actions → Build LEGO Marvel iOS IPA → Run workflow** and download `LegoMarvel-iOS-unsigned.ipa` from the workflow artifacts.

---

## Install and Add the Game Files

You need an iPhone or iPad running **iOS 26+** (for Direct Metal) or **iOS 18+** (for Vulkan/MoltenVK), a sideloading tool, and your own LEGO Marvel Super Heroes Xbox 360 `.iso` (or extracted game folder).

1. Sign and install `LegoMarvel-iOS-unsigned.ipa` with **SideStore**, **AltStore**, **Sideloadly**, **Feather**, or **TrollStore**. Keep the *Increased Memory Limit* entitlement if your signing certificate supports it.
2. Open the app once so iOS creates its **Files** directory, then close it.
3. Open the iOS **Files** app → **On My iPhone (or iPad) → LEGO Marvel**, and copy either your `.iso` **or** extracted game folder into it:

   ```text
   LEGO Marvel/
     LegoMarvel.iso              <- any *.iso filename is auto-detected
   ```
   *(Or extracted folder:)*
   ```text
   LEGO Marvel/
     LegoMarvel/
       default.xex
       GAME.DAT / GAME0.DAT ...
   ```

4. Launch **LEGO Marvel**!

---

## Controls

The app includes custom **LEGO-styled touch controls** drawn natively with CoreGraphics:

- **A / B / X / Y:** Glossy 3D circular **LEGO Stud** buttons (Green `A`, Red `B`, Blue `X`, Yellow `Y`)
- **D-Pad:** Glossy **LEGO Brick** directional arrows with embossed corner studs
- **LB / RB / LT / RT / L3 / R3 / View / Menu:** Glossy 2×1 **LEGO Brick** buttons
- **Move & Look Sticks:** Analog sticks with glossy yellow **LEGO Stud** knobs
- **Layout:** Tap **Layout** in the top bar to drag any button or stick anywhere on screen; tap **Reset** to restore defaults
- **Settings (⚙️):** Switch Frame Rate (**30 / 60 / 120 / Max**), Render Resolution (**1× / 2×**), FXAA, Background Shader Compilation, Performance HUD, and Share/Import Recorded Shaders
- **Fit / Fill:** Toggle aspect ratio framing

Touch controls automatically hide when a physical Bluetooth controller connects and reappear when disconnected.

---

## Troubleshooting

- **App opens to a black screen / exits immediately:** Make sure your `.iso` (or extracted folder containing `default.xex` and `.DAT` files) is placed inside **On My iPhone → LEGO Marvel**.
- **Phone gets warm at 120 FPS:** Open **⚙️ Settings → Frame Rate (Next Launch)** and choose **60** or **30**, then fully close and reopen the app.
- **Icon didn't update after reinstalling:** Move your `.iso` temporarily out of the app's folder in Files, uninstall the old build, reinstall the new `.ipa`, and move the `.iso` back.

*Please do not attach game files, `.xex` binaries, generated C++, or prebuilt IPAs to GitHub issues.*

---

## Repository Layout

| Path | Contents |
| --- | --- |
| `legomarvel_manifest.toml`, `disc-manifest.json` | ReXGlue recompilation manifest (`setjmp`/`longjmp`) and verified SHA-256 hash |
| `stage.py`, `fix_generated.py`, `tools/` | Disc/XEX verification, staging, `vexptefp` codegen fix, and shader store merger |
| `game_fixes.cpp`, `renderer_options.h` | Thermal spin-wait fix (`sub_83092890`), XInput cache, QoS, and 120 FPS Metal options |
| `ios-cpu/` | CMake build for the 492 recompiled ARM64 C++ translation units |
| `ios-app/` | iOS app shell, LEGO touch overlay, Settings UI, RemoteIO audio, AppIcon catalog |
| `metal-driver/` | Direct Metal ReXGlue driver wrapping XeniOS (`0761cac`) + renderer patches |
| `runtime-patches/` | 17 iOS runtime patches for ReXGlue `v0.13.1` |
| `build-ios-ipa.sh`, `build-metal-driver.sh` | One-command macOS Direct Metal + unsigned `.ipa` build scripts |
| `.github/workflows/build-ios.yml` | GitHub Actions workflow for cloud macOS `.ipa` builds |

---

## Credits & Third-Party Licenses

- **[ReXGlue SDK](https://github.com/rexglue/rexglue-sdk)** — Xbox 360 static recompilation toolkit and runtime (`third-party/ReXGlue-LICENSE`)
- **[XeniOS](https://github.com/xenios-jp/XeniOS)** — Direct Metal Xenos graphics renderer (`third-party/XeniOS-LICENSE`)
- **[ibuhs / NativeiOSPorts](https://github.com/ibuhs/NativeiOSPorts)** — iOS runtime patches, Metal driver shim, and iOS app shell architecture
