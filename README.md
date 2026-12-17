<div align="center">

<img src="ios-app/AppIcon.xcassets/AppIcon.appiconset/icon-1024.png" alt="LegoMarveliOS App Icon" width="128" style="border-radius: 28px;" />

# LegoMarveliOS

**LEGO Marvel Super Heroes (Xbox 360) statically recompiled to native ARM64 for iOS, rendered directly with Metal, up to 120 FPS with LEGO-styled touch controls.**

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

An experimental **static recompilation** of the Xbox 360 release of **LEGO Marvel Super Heroes (2013)** built with [ReXGlue](https://github.com/rexglue/rexglue-sdk) (`v0.13.1`) and rendered directly with Apple **Metal** through the [XeniOS](https://github.com/xenios-jp/XeniOS) renderer (with automatic Vulkan/MoltenVK fallback). No CPU emulation, no JIT, and no jailbreak required.

> [!IMPORTANT]
> This repository contains **only** the build recipe, iOS app shell, LEGO touch control overlay, Metal driver glue, game-specific hooks, and runtime patches. **It contains no game code, no assets, and no pre-built `.ipa`.** You must supply your own legally owned Xbox 360 disc image or `default.xex`.

---

## Highlights

- **Native ARM64 Execution:** `default.xex` (`Marvel.master.pe`, Title ID `57520835`) is statically recompiled ahead-of-time into 492 C++ translation units compiled with `-O2`, with `setjmp` (`0x830E1300`) / `longjmp` (`0x830E0FE0`) wired and `vexptefp` exponent clamping fixed.
- **Direct Metal Rendering (`librexgpu-xenos-metal.dylib`):** Renders directly to Apple Metal via XeniOS (`0761cac`) with prebuilt shader store support (**Preparing shaders** screen on launch) and persistent disk caching. Verified on iPhone at **113 FPS · 14% CPU · 74% GPU · 0.99 GB RAM · Heat Normal** (and **30 FPS · 12% CPU · 27% GPU** in 30 FPS mode).
- **Up to 120 FPS (ProMotion):** Includes `CADisableMinimumFrameDurationOnPhone`, a 120 Hz `CADisplayLink` ProMotion booster, unlocked guest vblank option, and an in-game **30 / 60 / 120 / Max** FPS selector in Settings.
- **Thermal & Pacing Hooks (`game_fixes.cpp`):**
  - `sub_83092890`: Replaces the Xbox 360 D3D `db16cyc` GPU spin-wait loop with `sched_yield` / `nanosleep` to eliminate 100% CPU core spin and overheating.
  - `sub_8308A700`: Caches disconnected `XInputGetState` slots (players 2–4) for 500 ms.
  - `sub_83098D20`: Promotes the `VdSwap` render thread to `QOS_CLASS_USER_INTERACTIVE`.
- **LEGO-Styled Touch Controls (`ios-app/game_overlay.mm`):**
  - Glossy 3D LEGO round stud buttons for **A / B / X / Y**
  - Glossy LEGO brick directional **D-Pad** arrows
  - Matching LEGO 2×1 brick buttons for **LB / RB / LT / RT / L3 / R3 / View / Menu**
  - LEGO stud analog sticks + interactive **Layout** drag-and-drop editor + auto-hide when a physical Bluetooth controller connects.
- **Low-Latency iOS Audio:** Custom `AVAudioSession` / `RemoteIO` driver (`ios-app/remoteio.mm`).

---

## Verified Disc Revision

| Field | Value |
| --- | --- |
| Game | LEGO Marvel Super Heroes (Xbox 360) |
| Original PE | `Marvel.master.pe` |
| Title ID | `57520835` |
| Media ID | `2B718CEF` |
| Version | `0.0.0.2` |
| Executable | `default.xex` (8,454,144 bytes) |
| SHA-256 | `45b33d741d4aeada130f3896e629183e80c5e3a2def9dfdfe7a08825e51d851a` |

---

## Build on macOS

### Prerequisites
- macOS with **Xcode 26+** (iOS 26 SDK + `MetalToolchain` for Direct Metal; Xcode 16+ works for Vulkan/MoltenVK)
- `cmake`, `ninja`, `python3`, `git`
- Your legally owned LEGO Marvel Super Heroes Xbox 360 `.iso` or extracted `default.xex`

### One-Command Build
```bash
xcodebuild -downloadComponent MetalToolchain   # once, for Direct Metal on Xcode 26+
chmod +x build-ios-ipa.sh build-metal-driver.sh metal-driver/build-ios.sh
BUILD_METAL=1 ./build-ios-ipa.sh /path/to/LegoMarvel.iso
```

*(For Vulkan/MoltenVK without iOS 26 SDK, run `BUILD_METAL=0 ./build-ios-ipa.sh /path/to/LegoMarvel.iso`.)*

The unsigned IPA is created at:
```text
local/LegoMarvel-iOS-unsigned.ipa
```

### Build via GitHub Actions
A workflow is included in `.github/workflows/build-ios.yml`. In a **private** fork/repo, place your `default.xex` at `assets/default.xex` (or configure `LEGOMARVEL_XEX_URL` as a repository secret) and trigger **Build LEGO Marvel iOS IPA** from the Actions tab.

---

## Install & Run on iPhone

1. Sign and sideload `local/LegoMarvel-iOS-unsigned.ipa` using **SideStore**, **AltStore**, **Sideloadly**, **Feather**, or **TrollStore**.
2. Open the iOS **Files** app → **On My iPhone** → **LEGO Marvel**.
3. Copy your `LegoMarvel.iso` (any `.iso` filename) or extracted game folder into this directory.
4. Launch **LEGO Marvel**. Tap **Layout** to customize touch button positions, or **⚙️ Settings** to switch between **30 / 60 / 120 / Max FPS**, resolution, and shader options.

---

## Credits & Third-Party Licenses

- **[ReXGlue SDK](https://github.com/rexglue/rexglue-sdk)** — Xbox 360 static recompilation toolkit and runtime (`third-party/ReXGlue-LICENSE`).
- **[XeniOS](https://github.com/xenios-jp/XeniOS)** — Direct Metal Xenos graphics renderer (`third-party/XeniOS-LICENSE`).
- **[ibuhs / NativeiOSPorts](https://github.com/ibuhs/NativeiOSPorts)** — iOS runtime patches, Metal driver shim, and iOS app shell architecture this port builds upon.
