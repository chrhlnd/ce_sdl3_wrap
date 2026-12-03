# `ce_sdl3_wrap` — Safe Linear SDL3 Wrapper & 3D Robotron in C Extended (`ce`)

A reusable, zero-cost **SDL3 + SDL3 GPU API** linear-type wrapper written in **[C Extended (`ce`)](https://github.com/chrhlnd/c_extended)**, stress-tested by a playable **3D Robotron** arcade game spanning a **9-screen (3×3 sector)** arena with a live 2D tactical minimap overlay.

## Highlights
- **Linear SDL3 Wrapper (`src/sdl3/`)**:
  - 100% pure linear `SdlCtx`, `SdlWindow<Unclaimed, Claimed>`, `GpuDevice`, `GpuBuffer`, `GpuTexture`, `GpuPipeline`, `GpuShader`, and `SdlAudio` using CE's `borrow` parameters, v0.2.14 explicit `linear` locals/fields/params/returns, and `borrow(dev)` **dependent linear resources** (zero `*Owner`/`*Ref`/`*View` aliasing anywhere, statically enforced parent-child LIFO teardown order and owner-matched destructors)
  - Pure consume-and-return `GpuCmdBuf` -> `GpuRenderPass` / `GpuCopyPass` -> `GpuCmdBuf` using `clone()` sacrifice and thin private raw-C descriptor shims
  - `GpuTransferBuf<Unmapped, Mapped>` returning `borrow []uint8_t` spans tied to `GpuDevice`
  - Opt-in `compact` structs with narrow `bool`/`uint8_t` flags and explicit `&compact` references (keeping GPU/HLSL ABI structs unadorned)
  - Triple-buffered `MAILBOX` swapchain (with `VSYNC` fallback) and 200 FPS `SDL_DelayPrecise` pacing; `--gpu-debug`, `--invuln`, `--profile`, and `--smoke` CLI flags
  - Encapsulated `linear struct File<Read, Write>` with wildcard `file_close(File<_>)` in `src/io/file.ce`
- **3D Robotron (`src/game/`)**:
  - 96×54 (3×3 sector) 3D arena with procedural flat-shaded 3D meshes (Player, Grunts, indestructible knockback Hulks, Electrodes, Spheroids, Enforcers, Humans, 3D burst particles)
  - Default **3/4 Oblique View** + toggleable **Follow Mode** (`C` / `Tab`, persisted in `%USERPROFILE%\.cerobotron\settings.ini`)
  - Live **2D tactical minimap overlay** showing all 9 sectors, camera viewport box, and color-coded entities
  - Classic death sequence (hit pause -> explosion -> recenter & reform), 2.5s fade-to-black wave transitions, on-screen frustum bullet culling with active shot cap
  - **Attract Mode** with 1/4-speed auto-play underneath a persistent **Top-10 High Score Board** (`%USERPROFILE%\.cerobotron\scores.txt`) and an on-screen 7×4 Latin letter picker (`WASD`+`Enter` or Mouse)

## Controls
- **Move**: `W A S D` (`Left Shift` halves walk speed)
- **Aim & Fire**: Mouse cursor + Left Click (or Arrow keys for 8-way twin-stick in 3/4 view)
- **Toggle Camera (3/4 ↔ Follow)**: `C` or `Tab`
- **Pause (in-game)**: `P`
- **Help / Controls**: `F1`
- **Volume Down / Up**: `-` / `+` (saved in `%USERPROFILE%\.cerobotron\settings.ini`)
- **Start / Pick Letter**: `Space` / `Enter` or Left Click
- **Restart / Quit**: `R` / `Esc`

## Docs
- [Technical Design Document](docs/TDD.md)
- [Game Design Document](docs/GDD.md)
- [CE Pattern Notes](docs/patterns.md)

## Building (Windows x64)
Requires `ce.exe` (C Extended SDK), MinGW-W64 `gcc`, and SDL3 MinGW x64 vendored under `third_party/SDL3/`.

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
.\build\robotron.exe
```
