# Game Design Document — 3D Robotron (Working Title)

> **Status:** Living Draft (v0.1) — to be expanded as we prototype and playtest.

## 1. High Concept
An arcade twin-stick 3D shooter inspired by *Robotron: 2084*, expanded into a **9-screen (3×3 sector) contiguous 3D arena**. Players weave through relentless swarms of geometric 3D enemy units, rescue stranded humans, and use a live **2D tactical minimap overlay** to read threats across all nine sectors.

---

## 2. World & Arena Layout
- **Scale**: **3×3 screens (9 sectors total)** forming one open, contiguous rectangular arena.
  - Suggested starting dimensions: each sector = `32 × 18` world units (16:9 proportion), total arena = **`96 × 54` world units**.
- **Visual Grounding**:
  - Dark matte grid floor with subtle glowing lines separating the 9 sectors so players always have spatial awareness.
  - Raised, solid neon-trimmed perimeter walls bounding the outer `96 × 54` arena (bullets stop at walls; units cannot leave).
- **Spawn Safety**:
  - New waves never spawn enemies within a safe radius (e.g., `8` world units) of the player's current position.

---

## 3. Camera System
Two live-toggleable 3D camera modes (toggle with `Tab` or `C`):

### 3.1 Default: 3/4 Oblique View
- Elevated, angled perspective camera (~50° pitch downward) looking across the arena.
- Frames roughly **1 screen-sector** of play area at a time so enemies and bullets remain large and readable.
- **Exact lock** to the player's position (zero catchup/lerp lag, no rotation on movement), clamped cleanly near the outer `96 × 54` arena walls.

### 3.2 Follow Mode (Third-Person Mouse-Look)
- Closer behind-the-player 3D camera locked **directly** to the player (zero catchup lag).
- **Horizontal mouse movement** rotates the camera and player around the Y axis; **vertical mouse movement** adjusts pitch within a tight range (~16°–32°) so input feels responsive while keeping the arena plane framed.
- **Camera-relative movement**: `W` / `S` move forward/backward relative to the camera; `A` / `D` strafe (slide) left/right.
- Shots always fire strictly along the XZ game plane regardless of camera pitch.

---

## 4. Controls
| Action | Primary Input | Secondary / Alt Input |
| :--- | :--- | :--- |
| Move (8-way / XZ plane) | `W A S D` | Hold `Left Shift` to halve walk speed |
| Aim & Fire | **Mouse cursor** (player continuously faces cursor in 3/4 view; mouse-look in Follow) + Left Click | **Arrow Keys** (classic 8-way twin-stick fire) |
| Toggle Camera (3/4 ↔ Follow) | `Tab` or `C` *(persisted in `%USERPROFILE%\.cerobotron\settings.ini`)* | — |
| Full Pause (in-game only) | `P` | — |
| Help / Controls Overlay | `F1` | — |
| Volume Down / Up | `-` / `+` *(persisted in `settings.ini`; attract mode plays at ~1/4 perceived loudness)* | Numpad `-` / `+` |
| Restart / Quit | `R` / `Esc` | — |

---

## 5. Entities & Procedural 3D Mesh Specs
All units are constructed procedurally in code as crisp, flat-shaded low-poly 3D meshes with distinct silhouettes and high-contrast arcade colors so every unit is instantly recognizable in both camera modes.

| Entity | Role / Behavior | Procedural 3D Mesh Silhouette | Color Palette |
| :--- | :--- | :--- | :--- |
| **Player** | Agile twin-stick hero; rapid-fire twin plasma bolts. | Faceted hexagonal torso + glowing visor head + dual side blaster pods; tilts slightly into movement. | Bright Cyan / White |
| **Grunt** | Relentless chaser; marches directly toward the player in swarms. Speeds up slightly over time. | Angular wedge-chassis with broad boxy shoulders and a glowing red core prism. | Crimson Red / Dark Steel |
| **Hulk** | **Indestructible** heavy pusher; wanders and hunts humans. Player shots knock it back instead of killing it. | Wide, tall chamfered monolith / bulky twin-pillar mech. | Toxic Green / Bronze |
| **Electrode** | Static hazard; destroys player on contact, can be shot and cleared. | Tall rotating crystalline obelisk / double-pyramid spire. | Amber / Orange |
| **Spheroid** | Drifting spawner; glides around the arena and periodically spawns Enforcers. | Spinning faceted octahedron / icosahedron with orbiting ring. | Magenta / Violet |
| **Enforcer** | Ranged hunter; strafes toward player and fires slow-moving spark projectiles. | Spiky diamond / four-fin pyramid drone. | Electric Yellow / Purple |
| **Human** | Rescue target; wanders slowly. Touching rescues them for escalating combo points (`1000` -> `2000` -> `3000` -> `5000`). | Tall slender capsule/prism figurine with bobbing head. | Sky Blue / White |
| **Player Bolt / Enemy Spark** | Fast player lasers; slower dodgeable enemy sparks. | Stretched glowing prism (player) / spinning tetrahedron (enemy). | Cyan-White / Bright Yellow |

---

## 6. 2D Minimap Overlay
Because the arena is 9 screens wide (3×3), the 2D minimap is an essential tactical tool—not just decoration:
- **Placement**: Top-right (or bottom-right) corner, sized cleanly (~18% of screen width, 16:9 aspect matching the 3×3 arena).
- **Elements**:
  - Semi-transparent dark background + thin border.
  - Faint 3×3 grid lines showing the 9 sectors.
  - **Live Camera Viewport Rectangle** showing the currently visible slice of the world.
  - Color-coded dots/squares matching each entity's 3D color:
    - Player: bright white/cyan pulsing dot
    - Grunts: red dots
    - Hulks: larger green squares
    - Spheroids / Enforcers: magenta / yellow dots
    - Electrodes: small orange ticks
    - Humans: bright blue dots (flashing when near a Hulk)

---

## 7. Core Loop, Waves & Scoring
1. **Wave Start**: Brief 1.5s "WAVE N" grace period while entities materialize; player cannot be hit during grace period.
2. **Wave Clear Transition (`2.5s` total)**: Triggered once all destructible enemies (Grunts, Spheroids, Enforcers) are destroyed:
   - **Pause (`0.45s`)** + **Fade Out (`0.65s`)**: Action freezes and everything except the player fades to pure black with smoothly color-animated `WAVE <X> CLEAR!` text.
   - **Black Hold (`0.70s`)**: While pure black, the player silently recenters at `(0, 0, 0)` and the next wave spawns with color-animated `WAVE <N>` text.
   - **Fade In (`0.70s`)**: The new level fades smoothly in while the `WAVE <N>` text fades out, disappearing completely by full fade-in.
3. **Player Hit / Death Sequence**: Costs 1 life (start with 3 lives) and plays a classic multi-stage Robotron transition:
   - **Impact Pause** (~0.45s): Action freezes while the player flashes red/white so the hit is clearly readable.
   - **Explosion** (~0.90s): Radial 3D cyan/yellow shard burst.
   - **Recenter & Reformation** (~0.95s): Player recenters at `(0, 0, 0)`, bullets clear, nearby enemies are pushed back to a safe radius, and converging cyan shards materialize the player back into play with brief post-reform invulnerability.
4. **On-Screen Player Bullets & Active Shot Cap**: Player plasma bolts are clipped against the active camera frustum and expire the moment they leave the visible screen (no offscreen kills), with at most **5 twin volleys (10 bolts)** active at once — rewarding accuracy and close-range hits.
5. **HUD & Attract Mode**:
   - **Active Play**: Top-center 7-segment arcade point total, top-left life icons & remaining-target bar, and top-right 2D tactical minimap.
   - **Top-10 High Score Attract Screen**: Shown on startup and after running out of lives, overlaid on top of live **1/4-speed auto-play** demo gameplay. Persisted in `%USERPROFILE%\.cerobotron\scores.txt` and seeded with 10 classic fabricated arcade scores (`JAR 45000` down to `ACE 2000`) to beat.
   - **3-Character Initials Picker**: If a run finishes with a score beating #10, an on-screen 7×4 Latin letter grid (`A`–`Z`, `OK`, and `DEL` Backspace at bottom-right) appears over the 1/4-speed attract world; selectable via `WASD`/Arrows + `Enter` or Mouse hover + click (plus physical Backspace).
6. **Escalation**:
   - **Wave 1**: Grunts + Electrodes + a few Humans (teaches movement, aiming, and minimap reading).
   - **Wave 2**: Introduces Hulks (indestructible knockback) and higher Grunt density across multiple sectors.
   - **Wave 3+**: Introduces Spheroids & Enforcers; enemy counts and movement tempo scale smoothly per wave.
5. **Scoring**:
   - Grunt: `100`
   - Electrode: `50`
   - Enforcer: `150`
   - Spheroid: `1000`
   - Human Rescue: `1000` × consecutive rescues in wave (capped at `5000`)
   - Extra life every `25,000` points.

---

## 8. Open Design Decisions (To Fill Out As We Go)
- [ ] **3/4 Camera Behavior**: Smooth continuous follow clamped to walls, or sector-by-sector snap (Zelda-style)? *(Leaning smooth follow clamped to walls for fluid twin-stick dodging.)*
- [ ] **Follow Camera Orientation**: Fixed north-up behind player (so WASD stays consistent) vs. rotating behind player aim/movement?
- [ ] **Audio**: Add simple procedural retro synth SFX via SDL3 Audio (`SDL_AudioStream`) once gameplay is playable?
- [ ] **Visual Juice**: Screen shake on kills/hits, simple 3D cube-shard death explosions, and subtle floor glow under the player.
