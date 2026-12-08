# Voxel Sandbox — Progress & Honest State

**Version 1.2** (build 3). v1.2 answers the user's on-device verdict on
v1.1 — *"everything is STILL inside out"*, and the game still felt
half-functional — against his new bar: **build what would be acceptable
for someone to pay $5 for.** The v1.2 section below leads; the v1.1
report follows as history, with its §1 explicitly superseded (its
root-cause story was wrong, as GPU evidence now proves).

---

## v1.2 — the $5 pass

### 1. Rendering: v1.1's fix failed on device. Here is GPU evidence.

**Plain statement: v1.1's rendering fix did not work.** The user's iPad
showed the same inside-out world in v1.1 as in v1.0. Section 1 of the
v1.1 report below gives a confident root cause (framebuffer y-down
winding) and a one-line fix (`setFrontFacing(.clockwise)`). That
derivation was wrong, and because v1.1 "verified" the fix only with
host-side math tests — which prove what the vertex data *is*, never
what the GPU *does with it* — the error shipped.

**What v1.2 did differently:** the renderer was refactored into a
shared core (`Sources/VoxelRender/RenderCore.swift` — pipelines, scene
state, camera math, and the shaders as an embedded source string) that
is compiled *both* into the app and into an SPM target, and CI now runs
**offscreen Metal render tests** (`Tests/VoxelRenderTests`) that draw
real scenes through that production code on the runner's GPU and
assert on the read-back pixels. The gate is the point of the release:
what CI verifies is byte-for-byte the code the app renders with.

**The evidence** (CI run 47966438195, production state = v1.1's
`.clockwise`): a diagnostic cube whose outward faces are red/green/blue
and whose far faces are magenta/dark-green/cyan rendered its **far
inner faces** — face centres classified −z cyan, −z cyan, −x magenta
instead of +x/+y/+z, with 457 sampled pixels showing far-face colours.
That is the user's device symptom, reproduced on a GPU in CI. The same
test rendered with `.counterClockwise` matched an unculled,
depth-test-only reference render of the same scene pixel for pixel.
Ground/sky/lighting assertions failed the same way (the "stone top"
sample read back as underside shading; the ground read near-black —
the v1.0 screenshot symptoms).

**Root cause, as proven:** with back-face culling on, v1.1's
`.clockwise` front-face state culls this pipeline's outward faces and
keeps the far inner ones. `.counterClockwise` (Metal's default) is
correct for this data and these matrices. The mesher was innocent in
every version — its winding math was verified by hand and by host
tests; the failure was always pipeline state, and v1.1 changed that
state in the wrong direction on the strength of a derivation. Two
hand derivations disagreed across v1.0/v1.1; from v1.2 the render
test, not a derivation, is the authority, and it must fail on the
v1.1 state and pass on the shipping state (final gate: run on the
shipping commit, see §Build status).

The render tests also pin the *look*: sky pixels equal the clear
colour, a stone voxel's sun-lit top face is measurably brighter than
its side face, dirt ground reads as lit dirt (not the near-black
underside), and the first-person player camera sees the same world
right-side out.

### 2. Driving: the real brake was phantom crashes in the contact solver

While re-auditing game feel, the scripted session test exposed that
the prebuilt car barely drove: **2.7 m in 4 s, decaying to 0.13 m/s**
(it passed v1.1's 1.5 m bar by being measured generously). Diagnosis,
in order:

- The motor's drive force was applied at the centre of mass — tried
  moving it to the wheel contact patches; CI showed that was *worse*
  (yaw drift, deeper settling). Reverted; recorded here so nobody
  retries it blind.
- The actual defect: the body-vs-world contact solver picks the
  contact normal by least penetration axis. A wheel rolling over a
  ground-cell boundary presents a corner sliver whose least axis is
  *sideways*, so every 0.25 m the wheel "crashed" head-on into the
  cell it was leaving — a full braking impulse plus impact damage at
  driving speed. The car was braking and damaging itself
  continuously.
- **Fix:** a vertical bias in normal selection — when a body voxel's
  centre is clearly above/below the world cell's centre and the
  vertical penetration is within a small band of the minimum, the
  contact takes the vertical normal (resting/rolling). Genuine wall
  hits keep their side normal (their centres sit at wall height).
- **Result:** the same car now covers **~38 m in 4 s** and is still
  accelerating. The acceptance thresholds were raised to real margins
  (drive > 10 m, session drive > 5 m, plane gains > 3 m altitude),
  so a regression to the old behaviour fails loudly.

A humbling footnote: the session test's first draft built its test
wall 1.5 m dead ahead of the car, and its "car won't drive" failure
was the car correctly stopping against that wall. The wall now stands
beside the drive lane.

### 3. The $5-bar audit

| Item | Result |
|---|---|
| First launch | Player spawns on the ground facing a placed starter set: a drivable car ahead and a brick test wall, plus a help overlay (controls, tools, how to build/drive/fly, where every menu lives). Dismissible; the flag persists; a Help button in the top bar reopens it any time. |
| Rendering | Pixel-verified in CI through the production renderer (see §1 above) — outward faces, lit colours, sky, ground, player view. |
| Every control works | The v1.1 tool audit (all tools exercised through the app's tool layer in tests) still passes; Drive/Use/flight paths re-verified with the new physics margins. |
| Driving feel | Phantom-crash contact bug fixed; car ~38 m in 4 s (was 2.7 m decaying). |
| Flight feel | Wing area factor 160 → 200; the plane test now demands > 3 m gained altitude (was > 2 m) and passes. |
| Materials look different (§14) | The shader now varies per face: a deterministic per-face brightness hash (no plastic-sheet flatness), an edge seam so individual voxels read at distance, and a conductivity-based specular sheen so metals glint and matte organics don't. Per-material colour remains the base. |
| Damage reads | Damaged voxels darken along shader crack veins driven by a per-vertex crack value (1 − health + deformation), on top of the existing denting/deformation, debris particles, and fire/smoke effects. |
| Stability | A scripted play-session test (walk → build → stamp → drive → blast → save → load into a fresh sim → reset) runs with zero crashes; a v1.0-format save (newer state fields stripped) decodes through the fallback loader and plays. |
| Performance honesty | Diagnostics overlay kept. The 0.25 m world (524,288 ground voxels) is unchanged; chunk meshing is unchanged. No device frame-time claim is made — the user's iPad verdict is the measure. |
| Known gaps (honest, unchanged) | Still NOT implemented: gears/shafts/pistons as distinct mechanisms, multi-voxel component sizing, thermal expansion, voxel-size selection in settings. None of these block the core loops (build, destroy, drive, fly, burn, explode). |

### 4. Tests

59 tests total: 54 in VoxelCoreTests (the 52 from v1.1, kept green,
two of them strengthened — drive and flight margins — plus the new
play-session and old-save tests) and 5 in VoxelRenderTests (the
offscreen GPU gate: diagnostic winding maps, cube outward faces,
ground/sky/lighting, player view, vertex-layout contract). During
iteration, filtered suites ran per change; the FULL suite runs once
on the exact shipping commit (see Build status).

---

## Architecture

- `Sources/VoxelCore/` — platform-independent simulation core (Foundation
  only). Compiled as an SPM package for host tests and directly into the
  app target, so tests and app run identical code.
  - `Math3D`, `Material` + `ElementData` + `CompoundData` (data-driven
    catalog), `VoxelWorld` (16³ sparse chunks, raycast, RLE codec),
    `Components`, `Body`, `Particles`, `Events`, `Damage`,
    `Simulation` (editing, undo/redo, support, physics, joints, docking),
    `SimSystems` (vehicles, electrics, thermal, fluids, chemistry,
    projectiles), `Blueprint`, `SaveGame`, and since v1.1: `Mesher`
    (moved out of the app so winding/normals are host-tested), `Player`
    (first-person character), `ToolActions` (the single tested entry
    point every UI tool goes through).
- `App/` — SwiftUI shell + MTKView, Metal renderer, synthesized audio.
- Voxel size **0.25 m** (see §3 below). Flat test ground ~64 m across:
  256 chunks, cells x,z ∈ [−128, 127], y0–1 bedrock, y2–3 stone, y4–7
  dirt, surface at 2.0 m.

## 1. Rendering bug — root cause and fix

> **SUPERSEDED by the v1.2 section above.** The root-cause story in
> this section is the derivation that GPU evidence later proved
> wrong; v1.1's fix did not fix the device rendering. Kept for the
> record.

**Symptom (v1.0):** ground near-black, sky brown, structures looked like
their inner far walls — everything rendered inside out.

**Root cause:** the mesher was *not* at fault. `Mesher.faceCorners` emits
right-handed, counter-clockwise-outward triangles whose geometric normal
equals the stored face normal (now proven by a host test). The bug was
pipeline state in `App/Renderer.swift`, `drawMain`: the encoder called
`setCullMode(.back)` and never called `setFrontFacing`, so Metal used its
default `.counterClockwise` front-face test — which is evaluated in
framebuffer (y-down) coordinates. In that space our outward faces
classify as *back* faces and were culled, leaving only interior far
walls visible.

**Fix:** `enc.setFrontFacing(.clockwise)` immediately after
`setCullMode(.back)` in `drawMain`. The ghost preview and particle
passes share the encoder state, so they are fixed too. `MesherTests`
proves for a single voxel that every face normal points away from the
voxel centre and every triangle's winding (cross product) agrees with
that normal, and that shared faces between neighbours are culled.

## 2. Player mode (new, default)

- First-person character (`Sources/VoxelCore/Player.swift`): AABB
  half-extents 0.3 m, height 1.8 m, eye height 1.7 m; axis-separated
  substepped (240 Hz) collision against the same voxel solidity bodies
  use; gravity 9.8 m/s², walk 4.3 m/s, sprint 7.0 m/s, jump 5.4 m/s,
  grounded flag. The player stands on the static world, including docked
  bodies (they are world voxels once docked). Standing on a still-moving
  body is not supported.
- Controls: left virtual joystick to move, drag anywhere else to look,
  hold-to-jump button, sprint toggle. Tools raycast from the eye with a
  6 m reach; the crosshair highlights the targeted voxel.
- The orbit/fly camera is unchanged and remains available via the
  Player / Fly switch in the top bar. Player is the default on launch.
- Host tests (`PlayerTests`, `ToolAuditTests.testPlayerBuildsStructure`):
  falls and lands on the ground surface (feet at exactly 2.0 m, grounded,
  stable), walks into a wall and stops, jumps and lands again, and
  builds a 3-block column from the eye within reach.

## 3. Voxel size: 0.5 m → 0.25 m

Per the user's on-device verdict that 0.5 m voxels felt too big,
`World.voxelSize` is now **0.25 m**, pinned by
`VoxelSizeTests.testVoxelSizeIsQuarterMetre`. The flat world's physical
extent is unchanged (~64 m across): the chunk grid doubled per
horizontal axis (256 chunks, 524,288 ground voxels, ground surface
still at 2.0 m).

Rescaled with it: per-voxel fracture energy scales with voxel volume
(×0.125 — a 0.25 m voxel is 1/8 the material); dock tolerance is now
relative (`voxelSize × 0.3` = 0.075 m, was a hardcoded 0.15 m); debris
particle sizes halved; slow-tick caps raised for the denser world
(support flood 60,000 cells, fluids 40,000 cells/tick); player eye
height/reach/speeds are in metres and unchanged. Blueprints are
cell-based, so prebuilt designs and copies now build at half the
physical size — expected, not a bug.

## 4. Tool audit — every toolbar tool, end to end

v1.0's tool layer had three structural defects, all fixed:

- **Five `.sheet(isPresented:)` modifiers on one view** (Materials,
  Blueprints, Events, Settings, Components): only one could ever
  present reliably, which is why whole feature areas felt missing.
  Now a single `.sheet(item:)` drives all sheets.
- **Drive only worked on already-detached bodies.** Vehicles built or
  stamped into the world are static voxels; the old possess path
  required a body hit and silently did nothing.
  `Simulation.detachAssembly` now detaches the tapped connected
  assembly (original ground excluded) when it contains a seat, and
  driving works from there. Possessed bodies can no longer fall
  asleep or be docked away mid-drive; control inputs wake bodies;
  steering and pitch control signs were inverted and are fixed
  (▲ now pitches up, steer right turns right).
- **Place silently ignored body hits** and Use gave no feedback for
  most targets. All tools now go through one tested core entry point,
  `Simulation.performTool`, which handles world and body hits
  uniformly and returns a typed outcome the UI turns into a
  plain-language notice.

| Tool | v1.0 state | v1.1 | Acceptance evidence |
|---|---|---|---|
| Place | Worked on world cells only; dead on bodies | Works on world + bodies | `ToolAuditTests` place tests |
| Remove | Worked | Unchanged, via performTool | `ToolAuditTests` |
| Paint | Worked | Unchanged, via performTool | `ToolAuditTests` |
| Replace | **Absent** (spec §3) | New: swaps the tapped connected same-material region | `ToolAuditTests.testReplaceTool` |
| Inspect | Worked, thin | Adds deformation %, component stats, network power %, body composition | `ToolAuditTests` + code path |
| Repair | Worked | Unchanged, via performTool | `ToolAuditTests` |
| Use | Appeared dead: no feedback, and the static-network power factor was computed then discarded | Switch toggles visibly drive networks (lamps light via an emissive mesh state); every target gives a message | `ToolAuditTests.testUseSwitchNetwork` |
| Drive | **Broken** for built/stamped vehicles | Detach-and-possess flow; car drives end to end | `ToolAuditTests.testDriveCarEndToEnd` |
| Copy (was "Stamp") | Confusing two-tap flow, unexplained | Renamed **Copy / Paste**: tap two corners → name it → it joins your designs → Paste shows a translucent ghost → Place it | `ToolAuditTests.testCopyPasteRoundTrip` |
| Component placement | Sheet often unreachable (sheet bug) | Sheet fixed; every part lists what it does + live stats; placement inherits the selected material | Sheet fix + Drive test |
| Blueprints | Sheet often unreachable | Reachable; prebuilts + your copies in one Designs list | Code path + copy test |
| Undo / Redo | Worked | Unchanged | Existing tests |
| Save / Load / Reset | Worked; corrupt save was a dead end | Backup rotation + fallback recovery | `ToolAuditTests.testCorruptedSaveFallsBackToBackup` |
| Debris button | Worked | Unchanged; plus cleanup settings | Code path |

## 5. Weapons & explosions — acceptance results (abstract game systems, §7)

All three are invented game components with made-up numbers; no
real-world designs or data anywhere. Each is labelled in the component
browser with its effect in game units (bolt energy, shell energy +
blast radius, charge radius/power) via `WeaponSpec`, the single source
the sim and the UI both read.

| Demonstration | Result | Evidence |
|---|---|---|
| Blast on dirt → localized crater, debris settles back as voxels | Pass | `WeaponsTests.testBlastCratersDirtAndDebrisSettles` (voxel count rises again after settling) |
| Same blast vs steel structure → damaged + deformed, not cratered | Pass | `WeaponsTests.testBlastDentsSteelWithoutCratering` |
| Blast on bedrock → unharmed | Pass (kept from v1.0) | `testBlastCratersButSparesBedrock` |
| Cannon shell through thin wood → punches through, continues, later detonates | Pass | `WeaponsTests.testShellPunchesThroughWood` (wood punched through, glass pane behind it fractured — asserted via the fracture event, since settled debris can legitimately re-deposit into the hole — and the spent shell detonates) |
| Same shell vs thick steel → stopped, localized damage only | Pass | `WeaponsTests.testShellStopsOnThickSteel` (first plate gone, second damaged, third and the glass behind intact) |
| Blaster bolt → material-scaled damage | Pass | `WeaponsTests.testBlasterBoltMaterialResponse`: glass shatters with neighbour propagation; wood survives at ~half health; steel keeps >90% health with visible deformation |
| Blast ignites nearby flammables through the thermal system | Pass | `WeaponsTests.testBlastIgnitesNearbyWood` |
| Blast impulse: light body thrown, heavy body barely moves | Pass | `WeaponsTests.testBlastImpulseLightVsHeavy` |
| Cannon mounted on a possessed vehicle fires while driving | Pass | `WeaponsTests.testVehicleMountedCannonFiresWhilePossessed` (Fire button in the drive panel) |
| Debris cleanup setting works | Pass | `WeaponsTests.testDebrisCleanupSetting` |

Shell model (new in v1.1): a shell carries kinetic energy (40 kJ at
power 2000) and pays each voxel's fracture cost as it passes — thin
wood/glass cost ~2 kJ, one steel plate ~25 kJ — slowing as it goes;
when it can no longer pay, it detonates its remaining energy as a
small blast. v1.0 shells stopped at the first voxel regardless of
material.

## 6. Spec audit (§4–§15) against the shipped app

Status key: **Works** = present and reachable; **Fixed in 1.1** = was
stranded/broken, now works; **Simplified** = real but reduced model;
**Not implemented** = absent, with reason.

| Spec area | Status | Notes / acceptance evidence |
|---|---|---|
| §4 Full periodic table (118) + compounds | Works | Browser driven directly by `MaterialDB` (no duplicate table): 118 elements + 46 compounds = 164. Elements grouped by periodic group (alkali metals … noble gases); compounds by class. `CatalogTests` |
| §4 Element states (gas/fluid/solid) | Works | Gas elements (H, He, N, O, F, Ne, Cl, Ar, Kr, Xe…) are gas-phase and flow/rise in the fluid system; Hg and Br are liquids. `CatalogTests.testCatalogCountsAndStates` |
| §4 Search + property inspector | Works | Full-text search incl. the "aluminum" alias; inspector on every row. `CatalogTests.testSearch` |
| §5 Assemblies from voxels + components | Works | Detach/dock, joints, and a composition inspector in Inspect (top materials + component counts) |
| §5 Gears / shafts / pistons | **Not implemented** | No rotary-transmission model exists; wheels/motors/propellers cover the shipped vehicles. Labelled honestly rather than faked |
| §5 Bindable controls | Fixed in 1.1 | Drive-panel inputs bind to the possessed body's motors/wheels/propellers/control surfaces; the Fire button binds to mounted blasters/cannons |
| §6 Component customization | Fixed in 1.1 (partial) | Material (placement inherits the selected material), power, facing, battery charge and blast power are all settable. Multi-voxel component dimensions: **not implemented** (components are one voxel by design) |
| §7 Game tools (blaster/cannon/charge) | Works | See §5 above |
| §8 Fluids & gases | Simplified | Cellular flow, buoyancy by density, gas rise, ice/water/steam states. No pressure solver; fluids flow in the static world, not inside moving bodies |
| §9 Thermal | Simplified | Conduction, combustion, melting/freezing, component overheating. Thermal expansion: **not implemented**. Weathering: rust reactions only. Diffusion: density displacement in fluids only |
| §9 Chemistry | Works | Data-driven reaction table (rust, sodium+water, acid, combustion…), 10 Hz slow tick with diagnostics |
| §10 Damage: fracture + **deformation** | Fixed in 1.1 | Sub-fracture energy now permanently deforms ductile voxels (`VoxelState.deformation`): part of the damage becomes a dent instead of health loss, the voxel weakens, and the mesh shows it (corners inset, darkened). Brittle materials don't deform — they crack and shatter. `AcceptanceTests.testMaterialsDifferUnderSameImpact`, `MesherTests` |
| §10 Damage localization + persistence | Works | `AcceptanceTests.testDamagePersistsAcrossSaveReload` |
| §11 Electrics | Fixed in 1.1 | Conductor/battery/load networks; the static-world power factor is now queryable (`ElectricSystem.networkFactor`) and lamps actually light (emissive mesh state). Per-wire current: not simulated (aggregate network factor) |
| §12 Debris & cleanup | Fixed in 1.1 | Settings: debris limit (500–8000) and an auto-remove-distant-debris toggle; `Particles.removeDistant` tested |
| §13 Testing mode | Fixed in 1.1 | Scenarios sheet: Crash test, Flight test (auto-possesses the plane), Burn test, Demolition. Look-sensitivity slider + precision placement mode in Settings |
| §2 Diagnostics overlay | Fixed in 1.1 | Now also shows memory (MB, phys_footprint) and chemistry ms alongside FPS / frame / physics / slow-tick / chunks / voxels / bodies / particles |
| §15 Save recovery | Fixed in 1.1 | Every save rotates the previous file to a backup; load falls back to it with a notice. `testCorruptedSaveFallsBackToBackup` |
| §3 Replace tool | Fixed in 1.1 | See the tool audit |
| §3 Voxel-size selection | **Not implemented** | Size is fixed at 0.25 m per the user's verdict; a runtime size switch would invalidate saves and blueprints |
| §14 Event history / replay | Simplified | Event log with categories is in the app; replay is the event list only, no re-simulation |
| Aero model | Simplified | Lift uses an arcade effective wing area (160× face area ≈ 10 m² per wing voxel) because solid-material voxels are far denser than real airframes; documented in code. Flight itself is genuinely simulated: thrust, lift ∝ v², drag, control surfaces |

## 7. §18 acceptance gate

| Criterion | Evidence |
|---|---|
| 1. Player builds a basic structure | `ToolAuditTests.testPlayerBuildsStructure` |
| 2. Materials differ measurably under the same impact | `AcceptanceTests.testMaterialsDifferUnderSameImpact` (glass shatters, wood dents and loses ~43% health, rubber ~untouched, steel strongest) |
| 3. Damage localized + persists across save/reload | `AcceptanceTests.testDamagePersistsAcrossSaveReload` |
| 4. A simple vehicle moves under simulation | `ToolAuditTests.testDriveCarEndToEnd` (> 1.5 m under throttle) |
| 5. An aircraft flies on its simulated components | `AcceptanceTests.testPlaneFlies` (blueprint plane, possessed, throttle + pitch, gains > 2 m altitude). Required two fixes: v1.0 wing lift used raw voxel volume and could never lift the plane; and thrust is now applied through the centre of mass — at voxel scale, a thrust line a few cm off the COM produced enough torque to tumble the plane instead of taking off |
| 6. Component failure emerges (overheat → thrust loss) | `AcceptanceTests.testEngineOverheatsAndLosesThrust` |
| 7. Impacts deform/fracture/displace per material | §10 deformation model + `WeaponsTests` |
| 8. Usable on the target iPad | Design budgets: per-chunk meshing, sleeping bodies, capped particles, 10 Hz slow systems. **Device FPS is still unmeasured** — the user's device verdict decides |

## 8. Corrections to the v1.0 report

The v1.0 text overstated the shipped app in these places; corrected:

- "Possession via seats with an on-screen control panel" — possession
  did not work for built or stamped vehicles (only already-detached
  bodies), and possessed bodies could fall asleep and dock away.
- Components/blueprints/settings were described as reachable UI — the
  stacked-sheet bug made several sheets unreliable in practice.
- "Building on moving bodies is not supported (edits target the static
  world)" was listed as a simplification, but Place on bodies failed
  *silently*; it now works and says so.
- §11 "static networks drive lamps/switches" — the static power factor
  was computed and discarded; lamps never lit. Both fixed.
- The materials browser was described as complete; the data was
  complete (164 entries) but the browsing (3 mega-sections, no
  periodic grouping) made it feel partial.
- v1.0's structural-model note said ductile "bending" was approximated
  by toughness — there was no deformation at all. There is now.
- v1.0's 20 green host tests exercised the sim core only — not
  rendering, UI reachability, or the tool layer. v1.1 adds tests at
  those layers (mesher winding, player, tool audit, weapons,
  acceptance).

## Simplifications carried over (still true)

- Structural model: voxels connected to ground stay static; the rest
  becomes rigid bodies. No per-voxel stress simulation.
- Joints are point constraints solved with impulses (approximate).
- Element strengths/toughness are class-derived approximations;
  compound values are hand-tuned from common engineering data.
- Thermal: body voxels do not conduct heat between each other
  (ambient cooling only); heat tint on chunk meshes refreshes when
  the chunk rebuilds.
- Chemistry is a small data-driven rule table — a game abstraction.
- Audio is synthesized and minimal.
- Joints are not preserved when an assembly is detached via Drive.

## Build status

- CI: GitHub Actions on standard `macos-26` only — `swift test`, then
  unsigned archive → IPA artifact. No secrets, no certificates.
- **v1.2 shipping run: GitHub Actions run 47969906639 (2026-12-07) is
  fully green on the shipping code commit: all 59 tests pass** (54
  VoxelCoreTests + 5 VoxelRenderTests, including the offscreen Metal
  render gate), the unsigned archive builds, and the IPA artifact was
  produced and verified (bundle `com.user.voxelsandbox`, version 1.2,
  build 3). The render gate's failing evidence on the v1.1 state is
  run 47966438195. (A follow-up commit bumps only this file and the
  app's Info.plist version strings; the code is identical.)
- The v1.2 fix loop's instructive failures: the session test's wall
  stood in the car's drive lane (a test bug, not a game bug — found by
  a four-way bisect); the contact solver's min-axis normal made
  rolling wheels crash into the ground every 0.25 m; a first archive
  failed on two wrong API names in the new first-launch code, which
  the host tests could not see because the app target isn't typechecked
  by `swift test` — the archive step is part of the gate for exactly
  this reason.
- Device performance and feel remain unmeasured by CI; the user's
  device verdict is the final word, as v1.0 and v1.1 proved.
