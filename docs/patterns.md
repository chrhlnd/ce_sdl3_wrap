# CE Pattern Suggestions (Finalized SDK README Candidates)

> **Status:** Reviewed and distilled from wrapping SDL3 + building 3D Robotron in `ce` (`ce_sdl3_wrap`).

---

## 1. Wrap Every External Handle, Resource, or Allocation in a Linear Type
**Guideline:** Any external OS/library handle, resource, or owned memory allocation (`FILE *`, sockets, GPU/audio handles, `malloc` blocks) should live behind an encapsulated `linear` type in a thin boundary module so application code never holds raw resource pointers or relies on manual cleanup.

**Example (`File<Read, Write>` in `src/io/file.ce`):**
- `file_open_read(path)` -> `Ok { File<Read> file; } | Error {}`
- `file_open_write(path)` -> `Ok { File<Write> file; } | Error {}`
- `file_read_line(File<Read> f, []char buf)` / `file_write_span(File<Write> f, const []char data)` (mode typestate + bounds-checked spans)
- `file_close(File<_> f)` (wildcard destructor closing either mode)

---

## 2. Co-Locating Coupled Typestate Resources vs. Cross-Module Linear Wrapping
**Context:** Wrapping C APIs where two resources participate in a joint state transition (e.g. `SDL_ClaimWindowForGPUDevice(dev, win)` transitions `SdlWindow<Unclaimed>` -> `SdlWindow<Claimed>`).

**Why it matters:** Primitive `linear struct` fields, construction, `transition()`, and `forget()` are private to their defining `.ce` file.

**Pattern:**
- **Tightly coupled pair (same file):** Place resources that share low-level C-handle state transitions in the same `.ce` module (e.g. `sdl_gpu.ce` owns `SdlWindow<Unclaimed, Claimed>` and `GpuDevice`), while keeping unrelated subsystems (`SdlCtx`, input, audio) separate.
- **Multi-backend scaling (wrap instead of transition):** When one resource (`SdlWindow`) may be claimed by multiple independent backends (`sdl_gpu.ce`, `sdl_gl.ce`, `sdl_renderer.ce`), have each backend define its own private `linear struct` (e.g. `GpuClaimedWindow`) that **consumes** `SdlWindow` on claim and **returns** `SdlWindow` on release. Linearity statically prevents calling `sdl_destroy_window(win)` while wrapped — across module boundaries.

---

## 3. Scoped Pass Tokens (Consume-and-Return Nested Lifetimes)
**Context:** C APIs with strict `Begin*` / `End*` pairs tied to a parent handle (`SDL_BeginGPURenderPass` / `SDL_EndGPURenderPass`, `BeginCopyPass` / `EndCopyPass`, DB transactions, mutex guards).

**Pattern:** `begin_pass(Parent p)` **consumes** the parent handle (storing its raw pointer inside the pass token and calling `forget(p)`), and `end_pass(PassToken t)` destroys the token and **returns** `Parent`:

```c
linear struct GpuCmdBuf     { SDL_GPUCommandBuffer *ptr; };
linear struct GpuRenderPass { SDL_GPUCommandBuffer *cb_ptr; SDL_GPURenderPass *rp_ptr; };

linear choice {
    Ok    { GpuRenderPass rp; };
    Error { GpuCmdBuf cb; const char *msg; };
}
gpu_begin_render_pass(GpuCmdBuf cb, ...);

GpuCmdBuf gpu_end_render_pass(GpuRenderPass rp);
```

**Guarantees (zero runtime cost):**
- Statically prevents forgetting `EndRenderPass`, nesting two passes, or submitting while a pass is open.
- Chains sequential passes cleanly on one handle (`GpuCmdBuf` -> `GpuCopyPass` -> `GpuCmdBuf` -> `GpuRenderPass` -> `GpuCmdBuf` -> `submit`).
- Small draw helpers (`GpuRenderPass draw_mesh(GpuRenderPass rp, ...)`) thread `rp` concisely (`rp = draw_mesh(rp, ...);`) while guaranteeing draws never escape an active pass.

---

## 4. Safe C-Buffer Mapping via Typestate + Spans (`[]uint8_t`)
**Context:** Mapped staging/transfer buffers (`SDL_MapGPUTransferBuffer` / `SDL_UnmapGPUTransferBuffer`, `mmap`, locked textures).

**Pattern:** Pair a two-state `linear struct GpuTransferBuf<Unmapped, Mapped>` with a bounds-checked `[]uint8_t` span returned by `map`:
- `gpu_map_transfer_buf(dev, GpuTransferBuf<Unmapped>)` -> `Ok { GpuDevice dev; GpuTransferBuf<Mapped> tb; []uint8_t bytes; }`
- `gpu_unmap_transfer_buf(dev, GpuTransferBuf<Mapped>)` -> `Ok { GpuDevice dev; GpuTransferBuf<Unmapped> tb; }`
- `gpu_release_transfer_buf(dev, GpuTransferBuf<Unmapped>)` — statically rejects releasing a mapped buffer or double-mapping.

---

## 5. Use `borrow` Parameters Instead of Owner / Ref Aliasing
**Guideline:** Prefer **`borrow` parameters** (`borrow GpuDevice`, `borrow GpuPipeline`, `borrow GpuBuffer`, `borrow GameMeshes`, `borrow SdlAudio`) and **scoped `borrow(owner)` local aliases** over manual `Owner + *Ref` splits. `borrow` gives non-consuming read/bind/draw access to linear handles — including composite structs (`borrow GameMeshes` -> `meshes.grunt`) — while statically guaranteeing the owner is still live at every call site with zero raw-handle aliasing.

---

## 6. Transactional Multi-Resource Init via `defer(dN)` + `cancel(dN)`
**Context:** Loading N sequential fallible resources (`build_all_game_meshes`) where failing on step K must destroy resources `0..K-1` cleanly.

**Pattern:** Register a named `defer(dN)` immediately after each step succeeds. On final success, `cancel(dN)` each defer and move all owners into the returned composite struct — zero runtime flags and zero duplicated cleanup.

---

## 7. `defer return <expr>;` When Returning a Linear Parent After Child Cleanup
**Context:** A middle-layer helper takes a linear parent `dev`, creates temporary children (`vs`, `fs`, `tb`, `vb`, `ib`), and must **return** `dev` on both `Ok` and `Error` while using LIFO `defer` to clean up children first.

**Why it matters:** Normal `return <expr>;` evaluates `<expr>` before running active `defer`s (safe for `defer free(buf); return buf[0];`), so `return Error { .dev = dev }` would move `dev` before `defer dev = release(dev, child);` runs.

**Pattern:** Use **`defer return <expr>;`** (`chrhlnd/c_extended#6`), which runs all active LIFO `defer`s *first* and then evaluates and returns `<expr>`:
```c
Ok(dev, tb) = gpu_create_upload_transfer_buf(dev, sz) else {
    case Error(dev, msg): return Error { .dev = dev, .msg = msg };
};
defer dev = gpu_release_transfer_buf(dev, tb);

Ok(dev, tb, mapped_bytes) = gpu_map_transfer_buf(dev, tb, false) else {
    case Error(dev, tb, msg): defer return Error { .dev = dev, .msg = msg };
};
...
defer return Ok { .dev = dev };
```
*(Tip: if `<expr>` reads thread-local C error state like `SDL_GetError()`, capture `const char *err = SDL_GetError();` before `defer return` so cleanup calls don't overwrite it.)*

---

## 8. Reusing `<fn>.Result` Across Sibling Builders
**Context:** Multiple builder functions (`build_mesh_player`, `build_mesh_grunt`, ...) all delegate to a shared fallible helper (`mesh_upload`).

**Why it matters:** Anonymous `linear choice { ... } fn(...)` creates a distinct nominal type `<fn>.Result`, so `return mesh_upload(dev, &mb);` fails with a type mismatch if each builder declares its own anonymous `choice`.

**Pattern:** Declare sibling builders to return `mesh_upload.Result` directly (or a shared named `choice`) for zero-boilerplate tail-return delegation.

---

## 9. Linear Resource Swap-on-Resize Inside Loops
**Context:** Recreating a linear `GpuTexture` (depth buffer) on window resize inside a render loop without violating loop linear-state invariance.

**Pattern:** Create the new resource first; only on `Ok(dev, new_owner, new_ref)`, release the old one and immediately re-assign (`dev = gpu_release_texture(dev, depth_owner); depth_owner = new_owner;`). On error, the old owner stays live and intact.

---

## 10. Contagiously Linear State Bundles & `enum` Module Constants
- **State bundles (`struct FrameState`):** Group multiple loop-threaded linear handles (`dev`, `audio`, `win`, `depth_owner`, `overlay_tb`) into one contagiously linear struct so render/loop functions pass and return one value while CE tracks each field independently via per-field move-out and put-back.
- **Cross-module constants (`enum` vs. `#define`):** `#define` directives stay in the emitted `.c` file; declare cross-module integer constants and array capacities with `enum { MAX_ENEMIES = 128, ... };` so `ce` exports them into the generated module `.h` header.

---

## 11. Opt-In `compact` Structs, Narrow Flags & Explicit `&compact` References
- **Internal structs/choices:** Mark internal application and wrapper structs/choices with `compact` (`compact struct`, `compact linear struct`, `compact linear choice`) so `ce` stable-sorts emitted fields by descending alignment (e.g., `SdlInputState`, `HighScoreEntry`, `WorldState`, `GpuBuffer`, `GpuTexture`, `FrameState`).
- **Pair `compact` with narrow `bool` / `uint8_t` flags and small enums:** `compact` cannot shrink structs whose fields are all 4-byte `int`/`float` values. Use `bool` for flags and `uint8_t` for small enum tags/states — especially in hot entity pools and input snapshots — and let `compact` pack them automatically without forcing awkward manual field ordering in source:
  - `SdlInputState` (27 `bool` flags + `char typed_char` + 6 `int`/`float` fields): **136 B → 52 B** (−62%, zero interior padding).
  - `WorldState` pools (`Enemy.{active, kind}`, `Bullet.{active, is_enemy}`, `WorldState.{player_state, game_over, wave_state}`): **−1,160 B** across the entity arrays.
  - `SynthVoice` (`bool active; uint8_t kind;` × 16): **−64 B**.
- **Explicit address-of (`&compact expr`):** Taking the address of a `compact` value (including elements of arrays of `compact` structs such as `&compact w->enemies[i]`) requires `&compact expr` so pointer aliasing of reordered layouts is always explicit. For local builders passed by pointer many times in one function (e.g. `MeshBuilder`, `OverlayBatch`), bind a local alias pointer once (`OverlayBatch *obp = &compact ob;`) if you want to avoid repeating `&compact` at every call site.
- **Keep FFI / GPU ABI structs unadorned:** Leave vertex and uniform buffer structs (`Vertex3D`, `Vertex2D`, `FrameUBO`, `DrawUBO`, `OverlayUBO`, `Vec2`/`Vec3`/`Vec4`/`Mat4`) unadorned so they preserve exact C99 WYSIWYG layout matching HLSL shaders.

---

## 12. CE v0.2.7–v0.2.14 Patterns: Member Borrow Taint, `clone()` Sacrifice, Explicit `linear` & Dependent `borrow(owner)`
- **Thin raw C-FFI descriptor shims:** Reading a pointer field from a linear handle (`buf.ptr`, `depth.ptr`, `vs.ptr`) carries borrow taint and cannot be assigned into an untracked C struct field. Extract tiny `static` raw-C adapter helpers inside the boundary module (e.g. `raw_bind_vertex_buffer`, `raw_begin_render_pass_3d`, `raw_create_pipeline_3d`, `raw_upload_to_gpu_buffer` in `src/sdl3/sdl_gpu.ce`) so borrowed `.ptr` fields flow strictly downward as function arguments.
- **`clone()` sacrifice for pass tokens:** When moving a raw handle from a consumed linear wrapper into a pass token (`GpuCmdBuf` ↔ `GpuRenderPass`/`GpuCopyPass`), pair `defer forget(cb);` with `clone(cb.ptr)` in the returned `linear struct` literal instead of copying into a raw local variable.
- **Explicit `linear` on locals, struct fields, consuming params & linear returns (v0.2.10 / v0.2.14):** Mark all linear struct fields (`linear GpuBuffer vb;`, `linear GpuMesh arena;`), linear local declarations (`linear FrameState fs = ...;`), consuming linear parameters (`linear GpuCmdBuf cb`, `borrow(dev) linear GpuBuffer buf`), and plain linear return types (`linear GpuCmdBuf gpu_end_render_pass(...)`) with `linear` — giving a clear three-way contrast in every signature (`linear T` consumed vs `borrow T` borrowed vs `T` plain copy).
- **Dependent linear resources via `borrow(dev)` (v0.2.11 / v0.2.13):** Annotate GPU resource creators (`borrow(dev) linear choice { Ok { GpuPipeline pipe; }; ... }`), mapped spans (`borrow []uint8_t bytes;`), consumers (`gpu_release_pipeline(borrow GpuDevice dev, borrow(dev) linear GpuPipeline pipe)`), and frame loops (`render_frame` / `run_app_loop`) with `borrow(dev)` so the compiler statically prevents destroying `GpuDevice` before any child resource or releasing a child against the wrong device.
