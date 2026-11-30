# Technical Design Document — `ce_sdl3_wrap` (SDL3 Linear Wrapper + 3D Robotron)

> **Status:** Living Draft (v0.1) — to be refined as we build and test against `ce`.

## 1. Goals & Dual Purpose
1. **Reusable Safe SDL3 Wrapper (`src/sdl3/`)**: Wrap SDL3's C API in **C Extended (`ce`)** using linear types, compile-time typestate, `defer`/`cancel`, spans (`[]T`), and module encapsulation so resource leaks, use-after-destroy, and invalid API call sequences become compile-time errors with zero runtime overhead.
2. **Real-World CE Stress Test**: Build a complete 3D Robotron game on top of the wrapper to discover:
   - Compiler/typechecker edge cases or missing ergonomics in `ce`.
   - Practical idioms and **pattern suggestions** worth adding back to the `ce` SDK documentation.

---

## 2. Toolchain & Dependencies
- **CE Compiler**: `E:\projects\c_extended\build\sdk\bin\ce.exe` (transpiles `.ce` -> C99 with `#line` directives)
- **C99 Compiler**: MinGW-W64 `gcc` 15.2.0 (`x86_64-ucrt-posix-seh`)
- **Platform Library**: **SDL3** (MinGW x64 prebuilt dev release vendored in `third_party/SDL3/`)
- **3D Graphics API**: **SDL3 GPU API (`SDL_gpu.h`)**
  - *Why SDL3 GPU API?* It ships directly inside SDL3 (no external OpenGL loader like GLAD needed), targets D3D12/Vulkan natively on Windows, and its explicit command buffers, render/copy passes, and mapped transfer buffers are an ideal testbed for CE's linear typestate system.
  - *Shader Pipeline*: Keep shaders minimal (1 lit 3D mesh shader pair + 1 2D colored overlay shader pair). Compile offline to SPIR-V / DXIL bytecode arrays (e.g., via `dxc` or `glslc` if available, or precompiled headers). *(Fallback: if shader tooling adds friction on this machine, we can re-evaluate SDL3 + OpenGL 3.3 Core.)*

---

## 3. Proposed Repository Layout
```text
ce_sdl3_wrap/
├── docs/
│   ├── TDD.md               # This document
│   └── GDD.md               # Game Design Document
├── third_party/
│   └── SDL3/                # Vendored SDL3 MinGW headers, import lib, and SDL3.dll
├── shaders/                 # Source shaders + compiled C byte-array headers
├── src/
│   ├── sdl3/                # Reusable CE linear wrapper modules
│   │   ├── sdl_core.ce      # SdlCtx (SDL_Init / SDL_Quit), timing, events
│   │   ├── sdl_window.ce    # SdlWindow<Unclaimed, Claimed>
│   │   └── sdl_gpu.ce       # GpuDevice, GpuCmdBuf, GpuRenderPass, GpuCopyPass, Buffers, Pipelines
│   ├── math/
│   │   └── math3d.ce        # Vec2, Vec3, Vec4, Mat4, perspective/ortho/lookAt
│   └── game/
│       ├── meshes.ce        # Procedural 3D mesh generators (vertices/indices -> []Vertex)
│       ├── camera.ce        # 3/4 view & Follow camera controllers
│       ├── world.ce         # 3x3 sector arena, entities, collisions, wave spawner
│       ├── minimap.ce       # 2D minimap geometry & overlay rendering
│       └── main.ce          # Entry point (`boundary int main`), game loop
└── build.ps1                # Helper script invoking `ce.exe build` with SDL3 include/lib flags
```

---

## 4. CE Linear Wrapper Architecture (`src/sdl3/`)

### 4.1 Encapsulation Rules
Using CE's module system (`import "sdl_gpu.ce";`), all primitive `linear struct` definitions live inside `src/sdl3/*.ce`. Game code can hold, move, and pass SDL3 handles by value, but **cannot** access raw `SDL_*` pointers, forge handles, call `transition()`, or call `forget()`.

### 4.2 Planned Linear Types & Typestates

| Type | States | Enforced Invariants |
| :--- | :--- | :--- |
| `SdlCtx` | *(unparameterized)* | Must call `sdl_quit(ctx)`. Guaranteed via `defer sdl_quit(ctx);`. |
| `SdlWindow<Unclaimed, Claimed>` | `Unclaimed`, `Claimed` | Cannot destroy a window while claimed by a GPU device; must release from device first. |
| `GpuDevice` | *(or Owner + Handle)* | Must destroy via `gpu_destroy_device`. See Section 4.3 for ergonomics experiment. |
| `GpuCmdBuf<Recording>` | `Recording` | Acquired per frame; must end in `gpu_submit(cb)` or `gpu_cancel(cb)`. Ideal for `defer(cancel_cb) gpu_cancel(cb);` + `cancel(cancel_cb);`. |
| `GpuRenderPass` | *(unparameterized)* | Created by consuming `GpuCmdBuf<Recording>`; `gpu_end_render_pass(rp)` returns `GpuCmdBuf<Recording>`. Prevents unclosed passes, nested passes, or submitting mid-pass! |
| `GpuCopyPass` | *(unparameterized)* | Same consume-and-return discipline as `GpuRenderPass` for buffer/texture uploads. |
| `GpuTransferBuf<Unmapped, Mapped>` | `Unmapped`, `Mapped` | Can only write to mapped span in `Mapped` state; can only submit copy or release in `Unmapped` state. |
| `GpuBuffer` / `GpuTexture` / `GpuPipeline` / `GpuShader` | *(unparameterized)* | Must be explicitly released via `gpu_release_*` before device shutdown. |

### 4.3 Ergonomics Experiment: Pure Consume-and-Return vs. Linear Owner + Non-Linear Handle
CE's SDK README highlights two patterns:
1. **Pure Consume-and-Return** (`rp = gpu_draw_indexed(rp, ...)`): Maximum compile-time safety (e.g., `GpuRenderPass` cannot be used after `gpu_end_render_pass`).
2. **Linear Owner + Non-Linear Handle** (`GpuDeviceOwner` + `SDL_GPUDevice *` or opaque `GpuDeviceRef`): Avoids threading `GpuDevice` through every single resource creation/release/draw call while `defer gpu_destroy_device(owner);` still guarantees cleanup.

**Plan:**
- Use **Linear Owner + Non-Linear Handle** (or opaque `GpuDeviceRef`) for `GpuDevice` so creating/destroying 20 meshes and pipelines doesn't require threading `device` through every struct and function.
- Use **Pure Consume-and-Return** for `GpuCmdBuf`, `GpuRenderPass`, `GpuCopyPass`, and `GpuTransferBuf<Unmapped, Mapped>` where strict state sequencing is the whole point.
- Evaluate whether threading `GpuRenderPass` across draw calls feels clean or noisy—and record findings in Section 7!

### 4.4 Safe Data Uploads with Spans (`[]T`)
All mesh/uniform upload functions accept CE bounds-checked spans (`const []Vertex`, `const []uint16_t`, `const []uint8_t`) instead of raw `(const void *ptr, size_t size)` pairs, eliminating byte-size calculation mismatches at the wrapper boundary.

### 4.5 Composite Linear Asset Structs
Game-level GPU resources are grouped into contagiously linear structs:
```c
struct GpuMesh {
    GpuBuffer vb;
    GpuBuffer ib;
    uint32_t  index_count;
};

struct GameMeshes {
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
Because CE tracks per-field linear ownership, `destroy_game_meshes(GameMeshes m)` is statically verified to release every single buffer without leaking any field.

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

## 6. Milestones
- **Phase 0 — Toolchain & SDL3 Setup**: Download/vendor SDL3 MinGW x64 dev package; verify `ce.exe build` compiles and links a minimal SDL3 window on Windows.
- **Phase 1 — `src/sdl3/` Core Wrapper**: Implement `sdl_core.ce`, `sdl_window.ce`, `sdl_gpu.ce` with linear types/typestates; render a solid cleared frame with clean `defer` teardown.
- **Phase 2 — 3D Pipeline & Camera**: Shaders, depth buffer, `math3d.ce`, procedural meshes, 3×3 arena floor/walls, 3/4 view + Follow camera toggle.
- **Phase 3 — Robotron Gameplay**: Player movement & firing, enemy AI (Grunts, Hulks, Spheroids, Enforcers, Electrodes, Humans), collision detection, waves, lives/score.
- **Phase 4 — 2D Minimap & Polish**: Dynamic 2D overlay pipeline, live minimap with viewport indicator, HUD elements, hit feedback.
- **Phase 5 — CE Evaluation & SDK Feedback**: Review friction points, compiler gaps, and draft concrete pattern suggestions for the CE SDK.

---

## 7. CE Robustness & SDK Pattern Investigation Log
*(To be updated continuously as we hit real compiler behavior and design trade-offs.)*

### Hypotheses to Test
- [ ] **C Header Interop**: How smoothly does `ce` handle `#include <SDL3/SDL.h>` with `extern type`, C macros (`SDL_INIT_VIDEO`), and C99 designated initializers on SDL3 structs?
- [ ] **Error-Handling Nesting**: Does `defer` + early return eliminate the nested `switch` pyramid seen in `winsock_demo.ce` when initializing 5+ sequential SDL3 resources?
- [ ] **Linear Pass Threading**: How ergonomic is threading `GpuRenderPass` across dozens of `draw_mesh` calls inside loops?
- [ ] **Parent-Child Lifetime Ordering**: How cleanly can we prevent destroying `GpuDevice` while a `GpuBuffer` or `SdlWindow<Claimed>` is still alive?
- [ ] **Resize / Recreation Loops**: Releasing and recreating a linear `GpuTexture` (depth buffer) on window resize inside the main loop without triggering loop-consume-mismatch errors.
- [ ] **Static/Dynamic Linear Collections**: Whether `vec_demo.ce`'s concrete linear container pattern is needed for dynamic GPU resources, or if static composite structs suffice.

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
