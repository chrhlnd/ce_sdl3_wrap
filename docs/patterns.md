# CE Pattern Suggestions (Candidate Additions for the `ce` SDK)

> **Status:** Living notes collected while wrapping SDL3 and building 3D Robotron in `ce`. We will review and refine these later for possible inclusion in the `ce` SDK documentation/examples.

---

## 1. Co-Locating Coupled Typestate Resources in One Module
**Context:** Wrapping C APIs where two resources participate in a joint state transition (e.g., `SDL_ClaimWindowForGPUDevice(device, window)` transitions `SdlWindow<Unclaimed>` -> `SdlWindow<Claimed>`).

**Why it matters:** In `ce`, primitive `linear struct` fields, construction, `transition()`, and `forget()` are private to their defining `.ce` file. If `SdlWindow<Unclaimed, Claimed>` and `GpuDevice` are split across separate files, `sdl_gpu.ce` cannot read `win.ptr` or call `transition(win, SdlWindow<Claimed>)`.

**Pattern:** Place resources that share low-level C-handle state transitions in the same `.ce` module (e.g., `sdl_gpu.ce` owns both `SdlWindow<Unclaimed, Claimed>` and `GpuDevice`), while keeping unrelated subsystems (`SdlCtx`, timing, input in `sdl_core.ce`) separate.

---

## 2. Scoped Pass Token (Consume-and-Return Nested Lifetimes)
**Context:** C APIs with strict `Begin*` / `End*` pairs tied to a parent handle (e.g., `SDL_BeginGPURenderPass(cmdbuf)` / `SDL_EndGPURenderPass(rp)`, or `BeginCopyPass` / `EndCopyPass`).

**Pattern:** Have `begin_pass(Parent p)` **consume** the parent linear handle (storing its raw pointer inside the pass token and calling `forget(p)`), and have `end_pass(PassToken t)` destroy the pass token and **return** a fresh `Parent` handle:

```c
linear struct GpuCmdBuf     { SDL_GPUCommandBuffer *ptr; };
linear struct GpuRenderPass { SDL_GPUCommandBuffer *cb_ptr; SDL_GPURenderPass *rp_ptr; };

// Consumes GpuCmdBuf -> prevents submitting or starting a second pass while active
linear choice {
    Ok    { GpuRenderPass rp; };
    Error { GpuCmdBuf cb; const char *msg; };
}
gpu_begin_render_pass(GpuCmdBuf cb, ...);

// Returns GpuCmdBuf back -> statically forces EndRenderPass before Submit
GpuCmdBuf gpu_end_render_pass(GpuRenderPass rp);
```

**Guarantees (zero runtime cost):**
- Cannot forget to call `EndRenderPass`.
- Cannot nest two render passes or a copy pass inside a render pass.
- Cannot submit or cancel the command buffer while a pass is open.

---

## 3. When to Use `defer(name)` / `cancel(name)` vs. Explicit Arm Cleanup
**Context:** Choosing between `defer` and explicit cleanup in `choice` `switch` arms.

**Rule of thumb:**
- Use **`defer`** (or `defer(rb)` + `cancel(rb)`) for **stationary** linear owners that live across a scope without being moved/rebound on every call (e.g., `SdlCtx`, `GpuDeviceOwner`, or a database `Tx` where operations take a non-linear handle or borrow-like helper).
- Use **explicit cleanup in `Error` arms** for **threaded** linear handles that are consumed and returned through a chain of fallible functions (e.g., `GpuCmdBuf` -> `gpu_acquire_swapchain(cb, win)` -> `gpu_begin_render_pass(cb2, ...)`), because moving `cb` into the first call invalidates any `defer` referencing the original `cb` binding.

---

## 4. Separating Frame/Loop Helpers to Flatten `main()` Initialization
**Context:** Initializing 4–6 sequential C resources (`SdlCtx`, `SdlWindow`, `GpuDevice`, `Claimed` window, pipelines, meshes) can create a deep `switch` pyramid in `main()`.

**Pattern:** Keep `main()` focused purely on resource acquisition/teardown (`defer` + `switch`) and factor the main loop and per-frame rendering into dedicated `linear choice`-returning functions (`run_app_loop`, `render_frame`) that take and return the active linear handles (`SdlWindow<Claimed>`).

---

## 5. Safe C-Buffer Mapping via Typestate + Spans (`[]uint8_t`)
**Context:** GPU transfer/staging buffers (`SDL_MapGPUTransferBuffer` / `SDL_UnmapGPUTransferBuffer`) where writing to an unmapped buffer or releasing a mapped buffer is UB.

**Pattern:** Pair a two-state `linear struct GpuTransferBuf<Unmapped, Mapped>` with a bounds-checked `[]uint8_t` span returned by `map`:
- `gpu_map_transfer_buf(dev, GpuTransferBuf<Unmapped>)` -> `Ok { GpuTransferBuf<Mapped> tb; []uint8_t bytes; }`
- `gpu_unmap_transfer_buf(dev, GpuTransferBuf<Mapped>)` -> `GpuTransferBuf<Unmapped>`
- `gpu_release_transfer_buf(dev, GpuTransferBuf<Unmapped>)` — statically rejects releasing a mapped buffer!

*(Note: Watch for pointer-aliasing/escape of the `[]uint8_t` span after `unmap` — CE prevents double-map/release-while-mapped, while span lifetime after `unmap` remains a programmer discipline unless scoped in a helper.)*

---

## 6. Owner / View Split for Shared Read-Only Resources
**Context:** A single GPU mesh (`GpuMesh`), pipeline (`GpuPipeline`), or depth texture (`GpuTexture`) is created once, bound/drawn 50+ times per frame, and destroyed once at shutdown.

**Pattern:** Return **both** a `linear` owner (for guaranteed teardown) and a plain non-linear `*Ref` view (for binding/drawing) from creation functions:

```c
linear choice {
    Ok    { GpuBuffer owner; GpuBufferRef ref; };
    Error { const char *msg; };
}
gpu_create_vertex_buffer(GpuDevice dev, uint32_t size);
```

Group owners into a contagiously linear composite struct (`struct GameMeshesOwner`) cleaned up via `defer destroy_game_meshes(dev, meshes_owner);`, and pass the plain `GameMeshesView` into render functions.

---

## 7. Transactional Multi-Resource Init via `defer(dN)` + `cancel(dN)`
**Context:** Loading N sequential fallible resources (e.g. 9 GPU meshes in `build_all_game_meshes`) where failing on step 7 must destroy resources 0–6 cleanly.

**Pattern:** Immediately register a named `defer(dN) destroy(rN);` after each step succeeds. Every `Error` arm becomes a one-liner `return Error { .msg = msg };` (CE automatically emits LIFO cleanup for all prior resources). On final success, `cancel(dN)` each defer and move all owners into the returned composite struct — zero runtime flags and zero duplicated cleanup.

---

## 8. Reusing `<fn>.Result` Across Sibling Builders
**Context:** Many builder functions (`build_mesh_player`, `build_mesh_grunt`, ...) all delegate to a shared fallible helper (`mesh_upload`).

**Why it matters:** Anonymous `linear choice { ... } fn(...)` generates a distinct nominal type `<fn>.Result`, so `return mesh_upload(dev, &mb);` fails with a type mismatch if each builder declares its own anonymous `choice`.

**Pattern:** Declare sibling builders to return `mesh_upload.Result` directly (or a shared named `choice`), enabling direct tail-return delegation with zero wrapper boilerplate.

---

## 9. Linear Resource Swap-on-Resize Inside Loops
**Context:** Recreating a linear `GpuTexture` (depth buffer) when the window resizes inside the main render loop without violating CE's loop linear-state invariance.

**Pattern:** Create the new resource first; only on `Ok(new_owner, new_ref)`, destroy the old owner and immediately re-assign the variable (`gpu_release_texture(dev, depth_owner); depth_owner = new_owner;`). If creation fails, the old owner remains live and intact for error propagation.

---

## 10. Pass-Token Threading for Draw Calls
**Context:** Recording many draw calls inside a `GpuRenderPass`.

**Pattern:** Write small `GpuRenderPass draw_mesh_3d(GpuRenderPass rp, ...)` helpers that thread `rp` by value (`rp = draw_mesh_3d(rp, ...)`). Paired with Owner/View splits for meshes and pipelines, this stays concise while statically guaranteeing no draw call can ever occur outside an active render pass.

---

## 11. Use `enum` (Not `#define`) for Cross-Module Constants
**Context:** Exporting array capacities (`MAX_ENEMIES`) or tag constants (`ENEMY_GRUNT`) from a `.ce` module so importing modules can reference them in struct definitions and loops.

**Why it matters:** `#define` preprocessor directives live in the emitted `.c` file and are not exported into the generated module `.h` header.

**Pattern:** Declare cross-module integer constants using `enum { MAX_ENEMIES = 128, ... };` (which `ce` exports directly into the generated `.h` header) and use small accessor functions (or a shared C header) for float constants.

---

## 12. Contagiously Linear State Bundle (`FrameState`) for Render Loops
**Context:** A per-frame render loop needs to mutate or thread several independent linear resources (`SdlWindow<Claimed>`, resizable `GpuTexture depth_owner`, persistent `GpuTransferBuf<Unmapped> overlay_tb`).

**Pattern:** Bundle them into one contagiously linear `struct FrameState` and pass/return a single `FrameState` value through `render_frame` and `run_app_loop`:

```c
struct FrameState {
    SdlWindow<Claimed>       win;
    GpuTexture               depth_owner;
    GpuTextureRef            depth_ref;
    GpuTransferBuf<Unmapped> overlay_tb;
};
```

CE tracks each linear field independently via per-field move-out and put-back (`fs.win = win2;`, `fs.overlay_tb = tb_back;`), keeping function signatures and `choice` result arms compact while preserving full compile-time leak checking.

---

## 13. Sequential Multi-Pass Staging on One Linear Command Buffer
**Context:** Uploading dynamic per-frame data (2D minimap/HUD vertices) and immediately drawing it in the same frame without extra command buffer submissions.

**Pattern:** Thread a single `GpuCmdBuf` through `gpu_cmd_upload_dynamic` (`GpuTransferBuf<Unmapped>` -> `Mapped` -> `Unmapped` + `GpuCopyPass` -> `GpuCmdBuf`), then directly into `gpu_begin_render_pass_3d` -> `GpuRenderPass` -> `GpuCmdBuf` -> `gpu_submit_cmd_buf`. CE statically guarantees the copy pass closes before the render pass begins and both close before submission.

---

## 14. Wrap Every External Handle, Resource, or Allocation in a Linear Type
**Context:** Application code often reaches for raw C APIs (`FILE *`, `malloc`/`free`, OS handles, audio/GPU pointers) for "small" tasks like reading a config file, bypassing `ce`'s safety guarantees.

**Guideline:** **Any external handle, OS/library resource, or owned memory allocation should be wrapped in an encapsulated `linear` type** at a thin boundary module so application code never holds raw resource pointers or relies on remembering manual cleanup.

**Example (`File<Read, Write>` in `src/io/file.ce`):**
- `file_open_read(path)` -> `Ok { File<Read> file; } | Error {}`
- `file_open_write(path)` -> `Ok { File<Write> file; } | Error {}`
- `file_read_line(File<Read> f, []char buf)` / `file_write_span(File<Write> f, const []char data)` (mode typestate + bounds-checked spans)
- `file_close(File<_> f)` (wildcard destructor closing any mode)

**Payoff:** Prevents descriptor/memory leaks across early returns and loops, prevents invalid mode operations (e.g., reading a write-only handle), and keeps all `unsafe`/raw C pointer handling isolated in tiny reusable modules.

---

## 15. `do { defer ... break; } while (0);` for Returning a Linear Parent After Child Cleanup
**Context:** A helper function takes a linear parent handle `dev`, creates temporary child resources (`tb`, `vb`, `ib`), and must **return** `dev` in both `Ok { .dev = dev }` and `Error { .dev = dev }` — while using LIFO `defer` to clean up children on any failure.

**Why it matters:** Function-scope `defer` executes *after* the `return` expression is evaluated, so `return Error { .dev = dev }` would move `dev` before `defer dev = release(dev, child);` runs (caught statically by CE as a double-consume + leak!).

**Pattern:** Scope child `defer`s inside `do { ... break; } while (0);`:
```c
const char *err_msg = NULL;
do {
    Ok(dev, tb) = gpu_create_upload_transfer_buf(dev, sz) else {
        case Error(dev, msg): err_msg = msg; break;
    };
    defer dev = gpu_release_transfer_buf(dev, tb);
    ...
} while (0);
if (err_msg != NULL) return Error { .dev = dev, .msg = err_msg };
return Ok { .dev = dev };
```
On any `break;` or fall-through, the `do`-block's LIFO `defer`s run *before* `return`, leaving `dev` live and cleanly ready to return!



