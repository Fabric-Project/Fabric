# Particle Trail Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Implement the Particle Trail sketch approved in this chat: Points → bounded, GPU-resident histories → Points with one open strip per particle.

**Architecture:** Fabric owns stateful particle history and settings. Satin owns immutable GPU strip descriptors and their consumption by geometry/tessellation. A per-evaluation GPU hash table matches stable IDs; persistent ring buffers store samples. Each evaluation publishes fresh packed attributes/topology, preserving earlier Iterator draws.

**Tech Stack:** Swift 5.9, SwiftUI, Metal; no new dependencies.

**Spec:** The Particle Trail node sketch in this chat. Inputs Points, Record, Lifetime, Minimum Distance, Reset; settings ID Attribute, Maximum Samples, Missing Particles. Add Maximum Particles to bound memory. Record gates insertion, not expiry. Reset is rising-edge triggered; backward time resets. Missing input is an empty particle set. Disable releases history. IDs are nonnegative integral float32 (exact up to 2^24), int32, or uint32 up to Int32.max; invalid IDs ignored, duplicate IDs use the first input. Output captures Position, Color (white default), Size (1 default), ID, Trail Age (seconds), Trail Progress (oldest 0/newest 1). Other custom attributes are not copied.

## Global Constraints
- Preserve existing user changes; no commits or unrelated refactors.
- All history and matching stay on GPU, no synchronous readback.
- One state across Iterator evaluations; published buffers immutable.
- Settings through NodeSettings, public procedural initializer, serialized round-trip.
- GPU strip producer guarantees ordered nonoverlapping ranges within live points.

## Review Focus
- Reordered/compacted input retains identity; duplicates do not race history.
- GPU live counts exclude unwritten capacity.
- Expiry, disappearance, reset, rewind, settings changes, and disable release/restart correctly.
- Earlier publications survive subsequent evaluations on one command buffer.
- GPU strip output strokes without bridging particles and supports standard line-strip geometry.

## Tasks
- [ ] Add failing GPU strip and particle-history integration tests.
- [ ] Add Satin GPUPointStrips (uint4 records and restart-padded indices), adopted GPU element buffers, geometry/stroke support; CPU stroker rejects GPU strips explicitly.
- [ ] Implement GPU particle matching, bounded history rings, expiry and packed immutable publication in a dedicated helper.
- [ ] Implement ParticleTrailNode settings, ports, lifecycle, presentation, settings view, registry and settings round-trip tests.
- [ ] Test identity, count, lifetime, record, reset, missing particles, capacity, Iterator immutability and line tessellation. Run focused then full suite.
- [ ] Document topology API, node behavior and limitations; review diff.
