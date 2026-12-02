# Particle Trail

Connect particle **Points → Particle Trail → Points to Line Geometry (GPU)**, then Geometry and a Material to Mesh. Ordinary Points Geometry with the Line Strip primitive also draws the trails.

Inputs:

- **Points:** positions and a custom stable ID attribute, plus optional Color and Size. IDs must survive compaction and reordering; do not regenerate IDs from the current array index after deleting particles. Use a new ID for each birth while an old trail can still exist.
- **Record:** append samples while true. Expiry continues while false.
- **Lifetime:** sample lifetime in graph seconds. Zero or a nonfinite value produces no samples.
- **Minimum Distance:** distance from the last recorded position required to append. Zero records stationary samples too.
- **Reset:** clears on the false-to-true edge, then records the current particles. Holding Reset does not clear every frame.

Settings:

- **ID Attribute:** defaults to `ID`. Float32 IDs must be finite, nonnegative whole numbers at most 16,777,216. Int32 and uint32 IDs may reach 2,147,483,647. Invalid IDs are ignored; duplicate IDs use the first live input element.
- **Maximum Samples:** defaults to 128 per particle, range 2–1024. Once full, each trail replaces its oldest sample.
- **Maximum Particles:** defaults to 256, range 1–4096. This counts retained trails, including disappeared particles whose samples have not expired. Existing trails keep their slots; excess new particles are dropped. When births compete for remaining slots, their admission order is unspecified.
- **Missing Particles:** Fade Out keeps existing samples until they expire; Remove removes the trail as soon as its ID disappears. Fade Out does not modify captured alpha: use Trail Age to build an opacity ramp if desired.

The output is GPU-counted Points, packed oldest to newest within each open strip. Strip order is unspecified; identity is retained in the ID attribute. It captures Position, Color (white when absent) and Size (1 when absent), and emits the selected ID as int32, `Trail Age` as seconds and `Trail Progress` as 0 at the oldest sample and 1 at the newest (0 for a single sample). Other input attributes are not copied. Normals and texture coordinates come from the line tessellator.

Time advancing updates ages and expiration even if the Points input is unchanged. Time moving backward, changing settings, or disabling the node clears history. History is runtime state, not saved in a document. Within Iterator, one history carries across evaluations; each published output remains immutable. Repeating an evaluation with unchanged inputs at the same graph time does no work and does not append a duplicate sample.

All matching, history, live counts and strip boundaries stay on the GPU. Points to Streams can expose the sample attributes and preserve their live count. Its CPU-array strip outputs are unavailable for GPU-authored topology. The CPU line tessellator cannot consume these points. Larger history settings also increase the GPU line tessellator's worst-case allocation; keep the limits near the workload's needs.
