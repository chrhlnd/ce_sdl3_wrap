# Technical Design Document — `ce_sdl3_wrap` (SDL3 Linear Wrapper + 3D Robotron)

> **Status:** Current (`v0.3.0`) — reflects the shipped `ce` linear wrapper, `borrow`-based architecture, and 3D Robotron implementation.

## 1. Goals & Dual Purpose
1. **Reusable Safe SDL3 Wrapper (`src/sdl3/`)**: Wrap SDL3's C API in **C Extended (`ce`)** using linear types, compile-time typestate, `defer`/`cancel`, spans (`[]T`), and module encapsulation so resource leaks, use-after-destroy, and invalid API call sequences become compile-time errors with zero runtime overhead.
2. **Real-World CE Stress Test**: Build a complete 3D Robotron game on top of the wrapper to discover:
   - Compiler/typechecker edge cases or missing ergonomics in `ce`.
   - Practical idioms and **pattern suggestions** worth adding back to the `ce` SDK documentation.

---

## 2. Toolchain & Dependencies
- **CE Compiler**: `E:\projects\c_extended\build\sdk\bin\ce.exe` (transpiles `.ce` -> C99 with `#line` directives)
- **C99 Compiler**: MinGW-W64 `gcc` 15.2.0 (`x86_64-ucrt-posix-seh`), compiled with `-Wall -Wextra -Werror -O2`
- **Platform Library**: **SDL3 3.4.20** (MinGW x64 prebuilt dev release vendored in `third_party/SDL3/`)
- **3D Graphics API**: **SDL3 GPU API (`SDL_gpu.h`)** targeting Direct3D 12 on Windows
  - *Why SDL3 GPU API?* Ships directly inside SDL3 (no external OpenGL loader needed), targets D3D12/Vulkan natively, and its explicit command buffers, render/copy passes, and mapped transfer buffers are an ideal testbed for CE's linear typestate and `borrow` system.
  - *Shader Pipeline*: Two HLSL SM 6.0 shader pairs (`mesh3d` lit 3D + `overlay2d` 2D HUD/minimap), compiled offline via vendored standalone **DXC 1.9** (`third_party/dxc/`, `shaders/compile_shaders.ps1`) with `-Zpc` (column-major matrices) into DXIL C byte-array headers (`shaders/*_dxil.h`).
- **Audio**: **SDL3 `SDL_AudioStream`** (`src/sdl3/sdl_audio.ce`), 44.1 kHz mono `float32` 16-voice polyphonic retro arcade synthesizer.

---

## 3. Repository Layout
```text
ce_sdl3_wrap/
├── docs/
│   ├── TDD.md               # This document
│   ├── GDD.md               # Game Design Document
│   └── patterns.md          # Distilled CE SDK patterns & compiler feedback
├── third_party/             # Gitignored vendored dependencies
│   ├── SDL3/                # SDL3 3.4.20 MinGW x64 headers, import lib, and SDL3.dll
│   └── dxc/                 # Standalone DXC 1.9 HLSL -> DXIL compiler
├── shaders/                 # HLSL source shaders, compile_shaders.ps1, and *_dxil.h headers
├── src/
│   ├── io/
│   │   └── file.ce          # Encapsulated linear File<Read, Write> wrapper over FILE*
│   ├── sdl3/                # Reusable CE linear wrapper modules (100% zero-aliasing)
│   │   ├── sdl_core.ce      # SdlCtx (SDL_Init/SDL_Quit), timing, SdlInputState
│   │   ├── sdl_gpu.ce       # SdlWindow<Unclaimed, Claimed>, GpuDevice, GpuCmdBuf,
│   │   │                    # GpuRenderPass, GpuCopyPass, GpuTransferBuf<Unmapped, Mapped>,
│   │   │                    # GpuBuffer, GpuTexture, GpuShader, GpuPipeline
│   │   └── sdl_audio.ce     # Linear SdlAudio + 16-voice retro synth mixer
│   ├── math/
│   │   └── math3d.ce        # Column-major Vec2/Vec3/Vec4/Mat4, perspective/lookAt/inverse
│   └── game/
│       ├── meshes.ce        # Procedural flat-shaded 3D meshes + contagiously linear GameMeshes
│       ├── camera.ce        # Exact-lock 3/4 Oblique View & Mouse-Look Follow camera
│       ├── world.ce         # 3x3 sector arena, 5 enemy types, humans, particles, attract AI
│       ├── minimap.ce       # 2D tactical minimap, 7-seg score, Top-10 attract, initials picker, pause & F1 help
│       ├── scores.ce        # Top-10 high-score persistence (%USERPROFILE%\.cerobotron\scores.txt)
│       ├── settings.ce      # View mode & volume persistence (%USERPROFILE%\.cerobotron\settings.ini)
│       └── main.ce          # Flat entry point (`boundary int main`), LIFO defer chain, game loop
└── build.ps1                # Invokes `ce.exe build` with SDL3 flags, copies SDL3.dll, optional -RunSmoke
```

---

## 4. CE Linear Wrapper Architecture (`src/sdl3/` & `src/io/`)

### 4.1 Encapsulation Rules
Using CE's module system (`import "../sdl3/sdl_gpu.ce";`), all primitive `linear struct` definitions live inside `src/sdl3/*.ce` and `src/io/file.ce`. Application code holds, moves, and borrows handles by value, and **cannot** access raw `SDL_*` / `FILE *` pointers, forge handles, call `transition()`, or call `forget()`.

### 4.2 Linear Types & Typestates

| Type | States | Enforced Invariants |
| :--- | :--- | :--- |
| `SdlCtx` | *(unparameterized)* | Must call `sdl_quit(ctx)`. Guaranteed via `defer sdl_quit(ctx);`. |
| `SdlWindow<Unclaimed, Claimed>` | `Unclaimed`, `Claimed` | Cannot destroy a window while claimed by a GPU device; must call `gpu_release_window(dev, win)` first (`Claimed` -> `Unclaimed`). |
| `GpuDevice` | *(unparameterized)* | Pure linear owner; passed as `borrow GpuDevice` to all resource ops and destroyed via `gpu_destroy_device(dev)` in LIFO `defer` order after all children are released. |
| `GpuCmdBuf` | *(unparameterized)* | Acquired per frame; must end in `gpu_submit_cmd_buf(cb)` or `gpu_cancel_cmd_buf(cb)`. |
| `GpuRenderPass` | *(unparameterized)* | Created by consuming `GpuCmdBuf`; `gpu_end_render_pass(rp)` returns `GpuCmdBuf`. Draw/bind calls take `borrow GpuRenderPass`. Statically prevents unclosed passes, nested passes, or submitting mid-pass. |
| `GpuCopyPass` | *(unparameterized)* | Same consume-and-return discipline as `GpuRenderPass` for buffer/texture uploads. |
| `GpuTransferBuf<Unmapped, Mapped>` | `Unmapped`, `Mapped` | `gpu_map_transfer_buf` transitions `Unmapped` -> `Mapped` and yields a bounds-checked `[]uint8_t` span; `gpu_unmap_transfer_buf` transitions `Mapped` -> `Unmapped`; `gpu_release_transfer_buf` requires `Unmapped`. |
| `GpuBuffer` / `GpuTexture` / `GpuPipeline` / `GpuShader` | *(unparameterized)* | Pure linear resources; bound/queried via `borrow` and explicitly released via `gpu_release_*` before device shutdown. |
| `SdlAudio` | *(unparameterized)* | Pure linear wrapper over `SDL_AudioStream`; playback/pumping take `borrow SdlAudio`, teardown via `defer sdl_audio_destroy(audio);`. |
| `File<Read, Write>` | `Read`, `Write` | Read/write functions enforce mode at compile time; `file_close(File<_>)` accepts either state. |

### 4.3 Ownership & Borrowing Model (Finalized in `v0.3.0`)
This project evaluated three generations of CE ownership patterns:
1. **v0.1–v0.2.1 (`Owner + Ref` aliasing):** `GpuDeviceOwner` + `GpuDeviceRef` and `GpuMeshOwner` + `GpuMeshView` worked, but required duplicate handle types and could not statically enforce parent-child teardown ordering.
2. **v0.2.2–v0.2.3 (Pure consume-and-return + LIFO `defer` + `defer return`):** Eliminated parent aliasing (`GpuDevice`, `SdlAudio`) and statically verified teardown ordering, but still required threading `dev` back through every `Ok`/`Error` return and keeping `*Ref` views for draw-loop assets.
3. **v0.3.0 (100% Pure Linear + `borrow` Parameters — Current):**
   - **Zero aliasing:** Every `*Ref`, `*Owner`, and `*View` type was removed across the entire codebase.
   - **Non-consuming operations take `borrow`:** `borrow GpuDevice`, `borrow SdlWindow<_>`, `borrow GpuBuffer`, `borrow GpuTexture`, `borrow GpuPipeline`, `borrow GpuRenderPass`, `borrow GameMeshes`, `borrow GpuMesh`, and `borrow SdlAudio` allow direct read/bind/create/destroy calls without consuming or re-threading the owner.
   - **Consuming operations stay strict:** Destruction (`gpu_destroy_device`, `gpu_release_*`), typestate transitions (`Unclaimed` <-> `Claimed`, `Unmapped` <-> `Mapped`), and scoped pass tokens (`GpuCmdBuf` -> `GpuRenderPass` -> `GpuCmdBuf`) still consume and return linearly.
   - **Minimal `FrameState`:** Because `dev`, `win`, `audio`, `pipelines`, and `meshes` live in `main()` with LIFO `defer`s and are passed as `borrow`, `struct FrameState` only holds the 2 linear handles mutated/swapped across frames (`GpuTexture depth` and `GpuTransferBuf<Unmapped> overlay_tb`).

### 4.4 Safe Data Uploads with Spans (`[]T`)
All mesh/uniform upload functions accept CE bounds-checked spans (`const []Vertex3D`, `const []uint16_t`, `const []uint8_t`, `const []Vertex2D`) instead of raw `(const void *ptr, size_t size)` pairs, eliminating byte-size calculation mismatches at the wrapper boundary.

### 4.5 Composite Linear Asset Structs
Game-level GPU resources are grouped into contagiously linear structs with zero `Owner`/`View` duplication:
```c
struct GpuMesh {
    GpuBuffer vb;
    GpuBuffer ib;
    uint32_t  index_count;
};

struct GameMeshes {
    GpuMesh arena;
    GpuMesh player;
    GpuMesh grunt;
    GpuMesh hulk;
    GpuMesh spheroid;
    GpuMesh enforcer;
    GpuMesh electrode;
    GpuMesh human;
    GpuMesh bullet;
};
```
Draw calls borrow `borrow GameMeshes meshes` (passing `meshes.grunt` directly as `borrow GpuMesh`), while `destroy_game_meshes(borrow GpuDevice dev, GameMeshes m)` is statically verified by CE's per-field linear tracking to release every single vertex and index buffer without leaking any field.

---

## 5. Rendering Architecture

### 5.1 3D World Pass
- **Coordinate System**: Right-handed Y-up; playable arena lies on the `XZ` plane (`Y = 0` floor).
- **Depth Buffer**: `SDL_GPU_TEXTUREFORMAT_D32_FLOAT` (or `D24_UNORM`), recreated on window resize.
- **Vertex Format (3D)**: `{ float pos[3]; float normal[3]; float color[4]; }` (40 bytes) — flat-shaded faceted look using per-face normals and vertex colors (zero texture loading needed for v1).
- **Uniforms**:
  - Frame UBO: `mat4 view_proj`, `vec3 light_dir`, `float time`
  - Draw Push Constants: `mat4 model`, `vec4 tint_color`
- **Scene Elements**:
  - Arena floor plane + 3×3 sector grid lines + outer perimeter walls.
  - Procedural 3D meshes for player, enemies, humans, electrodes, projectiles, and simple burst/hit particles.

### 5.2 2D Minimap & HUD Overlay Pass
- **Projection**: 2D orthographic (`[0, width] x [0, height]`), depth test disabled, alpha blending enabled.
- **Vertex Format (2D)**: `{ float pos[2]; float color[4]; }` (24 bytes) — streamed into a dynamic per-frame vertex buffer via `GpuTransferBuf<Unmapped, Mapped>`.
- **Minimap Contents**:
  - Semi-transparent dark backdrop in screen corner.
  - 3×3 sector grid lines + arena border.
  - Live camera frustum / viewport footprint rectangle.
  - Color-coded markers for player, enemies, electrodes, and humans.

---

## 6. Milestones (Completed)
- **Phase 0 — Toolchain & SDL3 Setup (`v0.1.0`)**: Vendored SDL3 3.4.20 MinGW x64 and DXC 1.9; verified `ce.exe build` + D3D12 smoke test.
- **Phase 1 — `src/sdl3/` Core Wrapper (`v0.1.0`)**: Implemented `sdl_core.ce` and `sdl_gpu.ce` with linear types/typestates and LIFO `defer` teardown.
- **Phase 2 — 3D Pipeline & Camera (`v0.1.0`)**: Compiled HLSL SM 6.0 shaders to DXIL, built `math3d.ce`, 9 procedural flat-shaded 3D meshes, depth-buffer swap-on-resize, and exact-lock 3/4 Oblique + Mouse-Look Follow cameras.
- **Phase 3 — Robotron Gameplay (`v0.1.0`)**: Implemented full Robotron loop in `world.ce` (5 enemy types, humans, particles, death & wave-clear transitions, attract AI, Top-10 scores & settings via linear `File<Read, Write>`).
- **Phase 4 — 2D Minimap, Audio & Polish (`v0.1.0`–`v0.2.0`)**: Dynamic 2D overlay pipeline (`minimap.ce` — tactical minimap, 7-seg score, Top-10 attract screen, 7×4 initials picker, `P` pause, `F1` help, volume toast) and linear 16-voice retro synth audio (`sdl_audio.ce`).
- **Phase 5 — CE Evaluation, Compiler Enhancements & `borrow` Refactor (`v0.2.1`–`v0.3.0`)**: Filed and verified `chrhlnd/c_extended` issues `#1`–`#8`, refactored to flat destructuring, LIFO `defer`, `defer return`, and finally 100% zero-aliasing `borrow` parameters in `v0.3.0`.

---

## 7. CE Robustness & SDK Pattern Investigation Log

### Hypotheses Tested
- [x] **C Header Interop**: Smooth — `#include <SDL3/SDL.h>` works cleanly with `extern type` and `extern` declarations; C macros and struct field accesses pass through directly.
- [x] **Error-Handling Nesting**: Solved via CE's flat destructuring `Variant(x) = expr else { case ... };` (`#3`) + 1-variant omission (`#4`) + exit-point LIFO `defer` (`#5`), flattening `main()` from 12 levels to 1.
- [x] **Linear Pass Threading**: Initially threaded `rp = draw(rp, ...)` cleanly; in `v0.3.0`, `borrow GpuRenderPass` removed even the `rp =` reassignment boilerplate while keeping `gpu_begin_render_pass` / `gpu_end_render_pass` strictly consume-and-return.
- [x] **Parent-Child Lifetime Ordering**: Statically enforced via pure linear `GpuDevice` / `SdlAudio` + exit-point LIFO `defer` + `borrow` parameters (no `*Owner`/`*Ref` aliasing).
- [x] **Resize / Recreation Loops**: Cleanly solved by allocating the replacement `GpuTexture` first, then releasing the old one and reassigning inside the `Ok` arm so loop invariance holds on error.
- [x] **Static/Dynamic Linear Collections**: Static contagiously linear composite structs (`GameMeshes`, `FrameState`) sufficed for all game assets without needing dynamic linear vectors.

### Findings Log
- **Phase 0 — C Header & Macro Interop (Smooth)**: `#include <SDL3/SDL.h>` works cleanly in `.ce` files. Only `extern type SDL_*;` and `extern <fn>(...);` declarations are required; C macros (`SDL_INIT_VIDEO`, `SDL_GPU_SHADERFORMAT_DXIL`, `SDL_EVENT_QUIT`, `SDLK_ESCAPE`) and struct field accesses (`ev.key.key`) pass through to C99 without extra boilerplate.
- **Phase 0 — CE Codegen Finding (`-Werror=implicit-fallthrough` in nested `choice` `switch` + `defer`)**:
  - *Symptom*: When an outer `case Ok(x): { defer cleanup(x); switch (inner) { ... /* all arms return */ } }` has no trailing `break;`, CE emits the block-exit `defer` call at the end of the `case` block right before `default: CE_UNREACHABLE();` without a `break;`. GCC 15 with `-Wall -Wextra -Werror` fails with `-Werror=implicit-fallthrough=`.
  - *Workaround*: Add an explicit `break;` at the end of the outer `case` block (or decompose sequential init steps into helper functions).
  - *Resolution*: **Fixed & Verified** in [chrhlnd/c_extended#1](https://github.com/chrhlnd/c_extended/issues/1) — removed the workaround `break;` statements from `src/game/main.ce` and confirmed clean build under GCC 15 `-Wall -Wextra -Werror`.
- **Phase 0 — GPU Driver & Shader Tooling**: SDL3 3.4.20 selected the `direct3d12` GPU driver on this Windows machine. No shader compiler (`dxc`/`glslc`) is currently on `PATH`, so for Phase 2 we can vendor a standalone `dxc.exe` under `third_party/` to compile HLSL -> DXIL (and SPIR-V if desired) into C byte-array headers.
- **Phase 1 — CE Bug Found (Subdirectory `import` paths in `ce build`)**:
  - *Symptom*: `import "../sdl3/sdl_core.ce";` is parsed and typechecked cleanly by `ce`, and `ce build` flattens all generated `.c`/`.h` files into `.ce_tmp/` (e.g. `.ce_tmp/sdl_core.h`), **but** emits `#include "../sdl3/sdl_core.h"` verbatim into `.ce_tmp/main.c`, causing `gcc` to fail with `No such file or directory`.
  - *Resolution*: **Fixed & Verified** in [chrhlnd/c_extended#2](https://github.com/chrhlnd/c_extended/issues/2) — restored `src/sdl3/` and `src/game/` layout with `import "../sdl3/sdl_core.ce";` and confirmed clean build + 5-frame D3D12 smoke test.
- **Phase 1 — SDK Patterns Captured**: Started [patterns.md](file:///E:/projects/ce_sdl3_wrap/docs/patterns.md) with 5 initial candidate patterns (co-located coupled typestate modules, scoped pass tokens, `defer` vs. threaded transitions, flattening `main()` with loop helpers, and typestate + span buffer mapping).
- **Phase 1 — Verified Working**: `SdlWindow<Unclaimed, Claimed>`, typestate polymorphism (`SdlWindow<?s>`), `GpuDeviceOwner` + `GpuDevice` (Linear Owner + Handle), `GpuCmdBuf` -> `GpuRenderPass` -> `GpuCmdBuf` consume-and-return, and `GpuTransferBuf<Unmapped, Mapped>` returning `[]uint8_t` spans all compiled cleanly under GCC 15 `-Wall -Wextra -Werror` and rendered 5 live D3D12 frames.
- **Phase 2 — Verified Working (Zero CE Compiler Issues)**:
  - Vendored standalone DXC 1.9 (`third_party/dxc/`) and compiled all 4 HLSL shaders (`mesh3d` + `overlay2d`) to DXIL C byte-array headers via `shaders/compile_shaders.ps1`.
  - Built 5 modules across 3 subdirectories (`src/sdl3/`, `src/math/`, `src/game/`), 9 procedural flat-shaded 3D meshes, depth-texture swap-on-resize, dual 3/4 + Follow cameras, and rendered 5 live 3D D3D12 frames cleanly.
  - Added 5 new patterns to [patterns.md](file:///E:/projects/ce_sdl3_wrap/docs/patterns.md): Owner/View Split, Transactional `defer(dN)`+`cancel(dN)` multi-asset loader, Reusing `<fn>.Result` across sibling builders, Linear Resource Swap-on-Resize, and Pass-Token Draw Threading.
- **Phase 3 — Verified Working (Full Robotron Gameplay)**:
  - Implemented `src/game/world.ce` (Grunts, indestructible knockback Hulks, Electrodes, Spheroids spawning Enforcers, Humans rescue combo, twin-blaster bolts, Enforcer sparks, 3D burst particles, wave escalation, lives/score/extra-lives, 3/4 view mouse ray-picking via `mat4_inverse`).
  - Added Pattern #11 to [patterns.md](file:///E:/projects/ce_sdl3_wrap/docs/patterns.md): use `enum` rather than `#define` for cross-module integer constants because `ce` exports `enum` declarations into generated `.h` headers while `#define` stays in `.c`.
- **Phase 4 — Verified Working (2D Minimap & HUD Overlay)**:
  - Implemented `src/game/minimap.ce` (top-right 3×3 sector tactical minimap with live camera viewport rectangle, color-coded entity dots, player heading tick, top-left lives + target-progress HUD, and Follow Mode center reticle).
  - Added `gpu_cmd_upload_dynamic` in `src/sdl3/sdl_gpu.ce` (persistent `GpuTransferBuf<Unmapped, Mapped>` + `GpuCopyPass` -> `GpuRenderPass` sequentially on one `GpuCmdBuf`) and `struct FrameState` per-field linear bundle in `src/game/main.ce`.
  - Added Patterns #12–#13 plus an ergonomics note on sequential initialization `switch` nesting to [patterns.md](file:///E:/projects/ce_sdl3_wrap/docs/patterns.md).
- **CE Enhancement Verified (`chrhlnd/c_extended#3` — Flat `Variant(x) = expr else { case ... };`)**:
  - Refactored `main()`, `render_frame()`, `build_all_game_meshes()`, `mesh_upload()`, `gpu_upload_buffer_bytes()`, and `gpu_cmd_upload_dynamic()` to use flat destructuring `else` + `defer`/`cancel`.
  - Flattened `main()` from 12 levels to 1 and `build_all_game_meshes()` from 9 levels to 1; verified 0-field (`Ok()`), 1-variant (`else {}`), and 3-variant (`Acquired | Minimized | Error`) forms all compile cleanly under GCC 15 `-Wall -Wextra -Werror` and pass `.\build.ps1 -RunSmoke`.
- **CE Enhancements Verified (`chrhlnd/c_extended#4` & `#5` — Pure Consume-and-Return + Exit-Point LIFO `defer`)**:
  - Eliminated `GpuDeviceOwner` and `SdlAudioOwner` aliasing completely — both `GpuDevice` and `SdlAudio` are now pure `linear struct`s with statically enforced parent-child teardown order.
  - Verified 1-variant destructuring without `else {}` (`Ok(dev, win, swap_fmt) = gpu_swapchain_format(dev, win);`), consumed-local re-binding (`Ok(dev, p3, p3_ref) = ...`), same-struct typestate re-binding (`SdlWindow<Claimed>` <-> `SdlWindow<Unclaimed>`), and 10-deep exit-point LIFO `defer` chains (`defer Ok(dev, win) = gpu_release_window(dev, win);`, `defer dev = gpu_release_pipeline(dev, p3);`).
  - Verified that CE's exit-point LIFO checker accurately catches returning a linear variable `dev` while a `defer` still uses `dev` (because `return` evaluates before function-scope `defer`s); wrapping temporary child defers in `do { ... break; } while (0);` runs the LIFO defers cleanly *before* `return Error { .dev = dev, ... };`.
- **CE Enhancement Verified (`chrhlnd/c_extended#6` — `defer return <expr>;`)**:
  - Refactored `gpu_create_pipeline_3d`, `gpu_create_pipeline_2d`, `gpu_upload_buffer_bytes`, `mesh_upload`, and `build_all_game_meshes` to use `defer return <expr>;`, removing all `do { ... break; } while (0);` wrappers and `err_msg` temporaries. Compiled cleanly on the first try under GCC 15 `-Wall -Wextra -Werror` and passed `.\build.ps1 -RunSmoke`.
- **CE Local `borrow` Feature Verified (100% Zero Aliasing Across Entire Codebase)**:
  - Removed **every** remaining `*Ref` / `*Owner` / `*View` alias type (`GpuBufferRef`, `GpuTextureRef`, `GpuPipelineRef`, `GpuMeshOwner`/`GpuMeshView`, `GameMeshesOwner`/`GameMeshesView`) using `borrow` parameters (`borrow GpuDevice`, `borrow SdlWindow<_>`, `borrow GpuBuffer`, `borrow GpuTexture`, `borrow GpuPipeline`, `borrow GpuRenderPass`, `borrow GameMeshes`, `borrow GpuMesh`, `borrow SdlAudio`).
  - `FrameState` shrunk to just the 2 per-frame mutable handles (`depth`, `overlay_tb`), and all 11 GPU/Window/Audio/File resource types are now 100% linear with zero raw pointer aliasing. Compiled with zero warnings on the first try under GCC 15 `-Wall -Wextra -Werror` and passed `.\build.ps1 -RunSmoke`.
  - Also verified against the follow-up `ce.exe` update rejecting mixed `borrow` + consumed arguments of the same variable in a single call, and opened [chrhlnd/c_extended#8](https://github.com/chrhlnd/c_extended/issues/8) to align the SDK README with `borrow`-first guidance.
