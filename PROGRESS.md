# Voxel Sandbox — Progress & Honest State

Version 1.0 — the full spec built in one pass. Systems will have bugs and
approximations; they are listed plainly below rather than hidden.

## Architecture

- `Sources/VoxelCore/` — platform-independent simulation core (Foundation
  only). Compiled as an SPM package for host tests and directly into the
  app target, so tests and app run identical code.
  - `Math3D` (vectors, quaternions, seeded RNG), `Material` + `ElementData`
    + `CompoundData` (the data-driven catalog), `VoxelWorld` (16³ sparse
    chunks, raycast, RLE codec), `Components`, `Body` (rigid bodies),
    `Particles`, `Events`, `Damage` (impact/fracture/blast), `Simulation`
    (editing, undo/redo, support analysis, physics step, joints, docking),
    `SimSystems` (vehicles, electrics, thermal, fluids, chemistry,
    projectiles), `Blueprint`, `SaveGame`.
- `App/` — SwiftUI shell + MTKView, Metal renderer (face-culled chunk
  meshes, body meshes, instanced particles, highlight), synthesized audio.
- Voxel size 0.5 m. Flat test ground: x,z ∈ [−64, 63], y0 bedrock, y1
  stone, y2–3 dirt.

## Implemented (per spec section)

- §2 Performance budgets designed for 60 FPS on iPad Air M3: chunked
  meshing with per-chunk remesh on edit, sleeping bodies, capped particle
  pool, slow systems (fluids/thermal/chemistry/electrics) at 10 Hz,
  toggleable diagnostics overlay (FPS, frame ms, physics ms, chunks,
  voxels, bodies, particles). **Device performance has NOT been measured —
  these are design targets, not results.**
- §4 Materials: all 118 elements (density, melting/boiling points, Mohs
  hardness, conductivity from standard reference data) + 46 compounds.
  Material inspector in the browser (long-press / swipe) and voxel
  inspector in game.
- §5/§6 Construction: place/remove/paint, components with facing + power,
  connected-structure detection, joints (hinge/slider created where joint
  components bridge a detachment), prebuilt components (beams/plates are
  material shapes; doors/windows are blueprint patterns), 12 prebuilt
  blueprints + capture/save/load your own, undo/redo.
- §7 Game tools (abstract only): blaster (energy bolt), cannon (shell),
  blast charge — invented game numbers, no real-world designs or data.
- §8/§10 Physics & damage: rigid-body assemblies with mass/COM/inertia,
  per-voxel health vs material toughness (kJ), crack propagation scaled
  by brittleness (glass shatters, wood splinters, steel resists), debris
  particles that settle back into voxels (crater rims/deposits),
  persistent terrain damage, repair + clear-debris tools.
- §9 Thermal/chemistry: conduction, phase changes via product graph +
  same-material phase overrides (molten/vapour), ignition and burning,
  liquid/gas/granular cellular flow, ~19 data-driven reaction rules,
  radioactive self-heating.
- §11 Vehicles/aircraft: thrusters, propellers, motor-driven wheels,
  wing lift/drag, control surfaces, steering, buoyancy, battery networks
  with per-body power factor, engine overheating → failure events.
  Possession via seats with an on-screen control panel.
- §13 UI: orbit/pan/pinch camera, tap tools, long-press inspect, material
  browser with search + categories, pause/step/speed controls, settings.
- §14 Audio: synthesized impact/fracture/blast/ignition/splash sounds
  (procedural, no assets) — minimal first pass.
- §15 Saves: versioned JSON world save (RLE chunks, bodies, joints,
  events) in Documents; blueprints in Documents/blueprints; event
  history view (a full deterministic replay is out of scope).
- §17: GitHub Actions on standard `macos-26` only: `swift test`, then
  unsigned archive → IPA artifact. No secrets, no certificates.

## Simplifications & approximations (explicit)

- **Structural model**: voxels connected (through solid, non-granular
  material) to a y=0 cell are static; everything else becomes a rigid
  body. No per-voxel stress simulation; "bending" of ductile materials
  is approximated by higher effective toughness, not deformation.
- **Joints** are point constraints solved with impulses (hinge/slider
  differ only in which relative motion is constrained — approximate).
- **Element mechanics**: strengths/toughness for pure elements are
  class-derived approximations (metals/non-metals/metalloids), labelled
  as such; heavy-element physical constants are reference values where
  known and estimates where not. Compound values are hand-tuned from
  common engineering data.
- **Fluids** flow only in the static world, not inside moving bodies;
  flow is a cellular automaton (fall / slump / spread), not Navier–Stokes.
  Bodies block fluid implicitly by occupying world cells only when docked.
- **Thermal**: conduction is a conductivity-weighted neighbour mean;
  body voxels do not conduct between each other (ambient cooling only).
- **Electrics**: one aggregate power factor per body network; static
  networks drive lamps/switches. No per-wire current simulation.
- **Chemistry** is a small data-driven rule table (~19 rules) with
  probabilistic rates — a game abstraction, not a chemistry engine.
- **Combustion** is abstract (ignition point + burn timer + heat), per
  the spec's safety rules.
- **Audio** is synthesized and minimal; no per-material sample library.
- **Replay**: event history only, no deterministic replay.
- **Building on moving bodies** is not supported in v1.0 (edits target
  the static world; bodies can be painted/removed/inspected).

## Build status

- GitHub Actions run 47937721369 (2026-12-07) is fully green: all 20
  core unit tests pass, the unsigned archive builds, and the IPA
  artifact (`VoxelSandbox-unsigned-ipa`) was produced and verified
  (bundle `com.user.voxelsandbox`, version 1.0).
- Getting there took a long build→fix loop: physics bugs found by the
  tests (runaway crack propagation, debris depositing inside resting
  bodies, chemistry/fluid tick ordering), Swift 6 concurrency fixes in
  the app layer, and project/Info.plist fixes for archiving. Several
  runs were also cancelled on GitHub's side while queued for a macOS
  runner; re-dispatching eventually got a runner.

## Known risks / unverified

- CI is the first compiler this code has met (no local Xcode).
- Docking tolerance (0.15 m) and sleep thresholds are tuned by reasoning,
  not device testing.
- Performance on a real iPad is unmeasured; large worlds may exceed the
  fluid/thermal per-tick caps (20k cells) and slow down gracefully.
