A list of Nodes (planned and implemented) for Fabric.

<img width="1568" height="1110" alt="image" src="https://github.com/user-attachments/assets/f6425c2c-e44d-4fda-bc93-3bb94c3978a9" />


# Material

<img width="1415" height="839" alt="image" src="https://github.com/user-attachments/assets/8960eecc-0025-4cd4-b21a-64dcc44984d8" />

- [x] Basic Color (no lighting)
- [x] Basic Diffuse (lighting)
- [x] Basic Texture (no lighting)
- [x] Standard (Physical Based Rendering)
- [x] PBR (Advanced Physical Based Rendering)
- [x] Depth (Visualize Depth)
- [x] UV (Visual texture coordinates)
- [x] Displace (Luminosity / RGB Based Displacement shader)
- [x] MatCap (shading from a lit-sphere image, no lights)
- [x] Gaussian Splat (splat points as 3D Gaussians, with view-dependent color from their spherical harmonics; draw back to front with Points Sort)
- Every material's Settings choose its Point Sprite: None (default, no sprite controls), Square, Disc (soft round points) or Image (an image on each point); Point Size appears beside the sprite controls when enabled; meshes of triangles are unaffected
- Every material's Shadow Alpha input chooses how alpha shapes its shadow: Automatic (default: Hashed with Alpha blending, Cutoff for disc and image points, Opaque otherwise), Opaque, Cutoff (casts and draws only where alpha reaches Shadow Alpha Cutoff) or Hashed (casts with a chance equal to alpha, for soft, partial shadows); disc and image points cast shadows of their own shape

# Geometry

<img width="1184" height="671" alt="image" src="https://github.com/user-attachments/assets/345dab62-c203-418b-ac5a-24fb6f6f9b6d" />

### Primitives
- [ ] Line
- [x] Plane
- [x] Perspective Quad
- [x] Rounded Rect
- [x] Triangle
- [x] Circle
- [x] Arc
- [x] Cone
- [x] Cylinder (capped, smooth sides; Satin's Cylinder geometry)
- [x] Box
- [x] Rounded Box
- [ ] Squircle
- [x] Capsule
- [x] IcoSphere
- [x] Platonic Solid (tetrahedron, cube, octahedron, dodecahedron, icosahedron, corners on a sphere of Radius; Flat Faces, or one vertex per corner so Geometry Decompose gives the corners and their faces)
- [x] Prism (prism, antiprism, pyramid or bipyramid of 3 to 256 sides, Radius and Height; Flat Faces, or one vertex per corner)
- [ ] Octasphere
- [x] Sphere
- [x] Tube
- [x] Torus
- [x] Cyclorama
- [x] Tesselated Text (2D)
- [x] Extruded Text (3D)
- [x] Stroke Geometry
- [x] Point Loader (a .ply, .pcd, .xyz or .pts point cloud → points with bounds, plus normals, colors and a custom `intensity` when the file has them; see Point clouds and Gaussian splats)
- [x] Gaussian Splat Loader (a .ply, .splat, .spz or .sog scene → points with colors, scales, rotations and spherical harmonics; a .trigsbin or .splat4d scene plays at Time, streaming from disk)
- [x] Splat Geometry (splat points → one camera-facing quad per splat for the Gaussian Splat material, with no size limit, drawn in Order)
- [x] Points Compose (streams → published points without copying, with optional normals, colors, sizes, texture coordinates, scales, rotations and custom attributes; equal counts, a GPU count draws indirectly)
- [x] Points Set Attribute (adds or replaces one attribute of published points with a stream, without copying: a canonical attribute takes its own stream type, a custom one a name and 1 to 4 components; one element per point)
- [x] Geometry Compose (published points and optional Connectivity, a stream of point indices with its own count → geometry, as points, lines or triangles; -1 restarts a strip; indices a GPU pass wrote are packed and checked on the GPU)
- [x] Geometry Decompose (geometry → published points with every per-vertex attribute by name, and Connectivity; geometry drawn in order gives 0, 1, 2…; no copy for published or uploaded attributes)
- [x] Points Count (points → their Count and Capacity as Ints; a GPU-written count is read back in the same frame or the next, per its Execution Policy)
- [x] Points Sort (points → their Order by distance or view depth from a camera, back to front or front to back, on the GPU, nothing copied; wire it into Geometry Compose's Connectivity or Splat Geometry's Order to draw in it)
- [x] Points Gather (points + indices → points with every attribute moved into that order on the GPU, such as Points Sort's Order for Points to Line Geometry)
- [x] Points Simplify (points → each stroke simplified by Douglas-Peucker within a 3D Tolerance on the GPU, every attribute kept with the kept points, closed strokes stay closed; plus Keep, a Bool per input point; Poly Line Simplify is the CPU 2D version)
- [x] Points Compute (a Metal function writes points every frame on the GPU, reading stream inputs; count from Count or an input)
- [x] Points on Geometry (random points spread evenly over a mesh's surface by area, with normals, texture coordinates and triangle indices; seeded)
- [x] Points from Image (one point per pixel or step, colored by the image)
- [x] Points Line (points along a line as one stroke, with normals; built on the CPU when an input changes; the positions Line Points gives as an array)
- [x] Points Ring (points around a ring or arc as one stroke, with normals; Closed repeats the first point to close the loop; unturned, its X and Y make a sweep's profile)
- [x] Points Grid (points on a grid, row by row, each row its own stroke, with normals)
- [x] Points Transform (moves positions and normals on the GPU, shares the rest)
- [x] Points to Line Geometry (points → ribbon geometry, GPU or CPU tessellator: joins, caps, trim, dashes, texture modes, layer depth, bent normals; pieces on the CPU)
- [x] Points to Sweep Geometry (points + a 2D profile stream → tube geometry on the GPU: rings in transported frames, unpinched bends, flat caps, seamless closed strokes; branches overlap, nothing welded)
- [x] Stream from Array (array → typed GPU stream; Int clamps to 32 bits)
- [x] Stream Broadcast (one value repeated Count times as a stream of any stream type)
- [x] Stream Index (a stream → each element's index 0, 1, 2… as an Int stream with the same count, GPU counts included; Connectivity in order; and a 0 to 1 Fraction as Points Index gives)
- [x] Stream Pairwise Distance (one distance per element of A to B's at the same index on the GPU: Euclidean, Manhattan or Cosine; Float to Vector 4)
- [x] Stream Vector Compose (Float streams per component → a Vector 2, 3 or 4 stream on the GPU; unwired is 0, single elements apply to all)
- [x] Stream Vector Decompose (a Vector 2, 3 or 4 stream → one Float stream per component on the GPU)
- [x] Stream Count (a stream → its Count and Capacity as Ints; a GPU-written count is read back in the same frame or the next, per its Execution Policy)
- [x] Stream Sort (Float keys → an Index Stream of their order, ascending or descending, on the GPU by a stable radix sort; GPU counts sort the counted keys first; random keys shuffle)
- [x] Stream Gather (Values + Indices → Values at those indices, any stream type, with the indices' count; out-of-range indices give zero)
- [x] Stream Offset (each element becomes the one Offset places along, wrapping or clamping at the ends, any stream type)
- [x] Stream Interleave (A and B of the same count → A0, B0, A1, B1… on the GPU, twice the count, GPU counts doubled; line starts and ends into one line list)
- [x] Stream Deinterleave (one stream → A0, A1… and B0, B1… on the GPU, half the count each, GPU counts halved; undoes Stream Interleave)
- [x] Stream Split (one stream → 2 to 16 streams of the same count on the GPU: Round Robin deals Block Size elements to each in turn, block-cyclic; Planar cuts one equal block per stream; leftover elements dropped with a warning)
- [x] Stream Distance Matrix (every unique pair of a stream's elements on the GPU: the upper triangle of the distance matrix, n × (n − 1) / 2 distances with each pair's First and Second index; Euclidean, Manhattan or Cosine; Maximum Pairs in Settings, with the elements and GPU memory it allows; past it, the first elements it allows are measured, with a warning; GPU counts carried)
- [x] Stream to Array (stream → array readback, Same Frame waits or Next Frame delivers later)
- [x] Points Decompose (published points → streams without copying, scales and rotations included; a GPU count travels with every stream; spherical harmonics stay with the points)
- [x] Points Index (published points → each point's index as an Int stream, as Stream Index gives, and its 0 to 1 fraction as a Float stream; a GPU count travels with both, and Fraction spans only the counted points)
- [x] Points Get Attribute (one attribute of published points → a stream without copying, chosen like Points Set Attribute; a GPU count travels with it)
- [x] Stream Compute (a Metal function writes typed streams from the streams it reads; count from Count or an input, GPU counts included)
- [x] Stream from Image (an image's colors and texture coordinates as streams, every Step pixels)
- [x] Stream Feedback (last frame's stream, to keep state such as particle positions; Initial on the first frame and on Reset)
- [x] Stream Math (elementwise add, subtract, multiply, divide, power, min, max, modulo, multiply add, as Number Math does; dividing or Modulo by 0 gives 0; Operation a parameter; B and C each a value or a stream, chosen in Settings; C used only by Multiply Add, A × B + C as one fma)
- [x] Stream Blend (Value Blend for streams: each element of Source toward Target by Blend Amount, extrapolating outside 0 to 1; Target and Blend Amount each a value or a stream, chosen in Settings)
- [x] Stream Function (Number Function on every element: sine, cosine, tangent, their inverses, log, log10, exp, abs, with the same guards; the function a parameter)
- [x] Stream Compare (each Float or Int element of A against B: less, less or equal, greater, greater or equal, equal, not equal, an Operation parameter, with Tolerance for Float equality; Bool stream out; B a value or a stream, chosen in Settings)
- [x] Stream Logic (And, Or, Xor of Bool streams, Not of A, an Operation parameter; B a value or a stream, chosen in Settings)
- [x] Stream Range (whether each Float or Int element lies between Minimum and Maximum; Include Minimum, Include Maximum and Invert parameters; Bool stream out; a Minimum above Maximum is empty, never swapped)
- [x] Stream Remap (each element from an input interval to an output interval, component by component; intervals may run backwards; a Clamp parameter; a zero-width input gives Output Minimum)
- [x] Stream Clamp (each element kept between Minimum and Maximum, component by component; bounds the wrong way round are swapped, with a warning when both are values; each bound a value or a stream)
- [x] Stream Ramp (eases from Start to End by each element of a Fraction stream, every component by one curve, an Easing parameter of the tween nodes' curves; Fraction held between 0 and 1; Start and End each a value or a stream)
- [x] Stream Transform (a Transform applied to each Vector3 or Vector4 element by a Mode parameter: Position, affine with no divide for Vector3 and homogeneous keeping w for Vector4, Direction, or Normal, inverse transpose and unit length; Transform a value or a stream, one element applying to all)
- [x] Stream Interpolate (Source read at each fractional Position, 0 first and 1 last; Position a stream or one value giving a one-element Result, chosen in Settings; Nearest, Linear, Cubic through every element with Tension, or B-Spline near them; an Easing between elements; Clamp or Wrap; an empty Source gives zeros)
- [x] Stream Reduce (a stream's Sum, Minimum, Maximum or Average as a one-element stream; Average for Float and vector streams; Int sums wrap at 32 bits; an empty stream sums to one zero and otherwise gives an empty stream; GPU counts carried)
- [x] Stream Scan (Inclusive or Exclusive running sums, component by component; GPU counts carried)
- [x] Stream Bounds (a Vector3 stream's Minimum, Maximum, Center and Size, each a one-element stream, in one pass; empty for an empty stream)
- [x] Stream Select (A where a Bool condition stream is true, B elsewhere, such as respawning particles; A and B each a stream or a value, chosen in Settings)
- [x] Stream Random (seeded random elements between Minimum and Maximum, optionally new each frame)
- [x] Stream Noise (a noise or curl noise field of 1 to 4 components sampled at each position, at a Time you give)
- [x] Stream Emit (appends new particles' streams after the current ones, up to Maximum Count; the count is written on the GPU)
- [x] Stream Compact (keeps the elements whose Bool Keep is true, packed in order, across every stream, such as killing old particles; GPU count)
- [x] Stream Attractor (a force toward a point, or away with a negative Strength, fading over a Radius)
- [x] Stream Vortex (a force swirling around an axis, with Pull toward it, fading over a Radius)
- [x] Stream Inside Geometry (Inside as a Bool, a 0–1 Weight fading over Softness, and signed distance: whether each position lies inside a mesh, by generalized winding number)
- [x] Super Shape (3D Supershape formula)
- [x] Geometry from Arrays (position, orientation and UV arrays → point geometry; replaced by Geometry Compose, to be migrated)
- [x] Parametric Expression Geometry

### Parametric Surfaces
- [x] Möbius Strip
- [x] Helicoid
- [x] Superellipsoid
- [x] Klein Bottle
- [x] Catenoid
- [x] Paraboloid
- [x] Enneper Surface
- [x] Pseudosphere
- [x] Dupin Cyclide
- [x] Roman Surface
- [x] Cross Cap
- [x] Bour Surface
- [x] Breather Surface
- [x] Dini Surface

### Pieces
- [x] Transform Pieces (pose a geometry's pieces with one transform per piece, on the GPU)
- [x] Piece Info (per-piece centers, volumes, parent indices and generations)

Text (with Pieces set) and cutting plugins such as Sunder make geometry with pieces. Conventions:

- A transform is a model-space delta from rest: the matrix that takes a piece's rest vertices to where they are drawn.
- Arrays are in piece order, parents first. A cut keeps its input's pieces as parents and adds the new pieces after them, so an array made earlier in a chain covers the parents.
- Transform Pieces draws each piece with its parents' transforms composed onto its own: a parent's motion carries its children.
- Transform Array Multiply is A × B per element, B first, padding the shorter array with identity: to stack an earlier, shorter array on a later one, connect it as A.

# Object

<img width="1334" height="821" alt="image" src="https://github.com/user-attachments/assets/363949de-847f-4f79-8a9a-3702e7a5c4a4" />

- [x] Mesh
- [x] Instanced Mesh
- [x] Model Mesh (3D Model Loader; Center & Fit centres the model and scales its largest side to 1 unit; Merge Meshes joins still parts sharing a material and placement into fewer draws)
- [x] Instanced Model Mesh (Center & Fit centres the model and scales its largest side to 1 unit, so each instance places it as a primitive; Merge Meshes joins still parts sharing a material and placement into fewer draws; still instance transforms encode no work)
- [x] Image Mesh
- [x] Orthographic Camera
- [x] Perspective Camera
- [x] Directional Light
- [x] Point Light
- [x] Spot Light
- Every light's Settings choose its Shadow Resolution (512 to 4096 texels a side, 1024 by default; a point light draws six maps); Directional Light's Shadow Area input sets the world-unit width and height its shadow map covers

# Macro Patches

- [x] Sub Graph
- [x] Render in Image with Depth (Outputs Image / Depth Image)
- [x] Environment (Image Based Lighting)
- [x] Environment Skybox (used within Env Node)
- [x] Iterator Node
- [x] Iterator Info (used within Iterator)
- [ ] Replicate in Space
- [ ] Replicate in Time

# Image Processing

<img width="1334" height="821" alt="image" src="https://github.com/user-attachments/assets/86b33241-d619-499e-8f79-f1613ab12b66" />

### Loading
- [x] Image Provider
- [x] Movie Provider (AVFoundation)
- [x] Camera Provider (AVFoundation)
- [x] Screen Capture Provider
- [x] Syphon Client
- [x] Syphon Server
- [x] Test Card
- [x] Live Image

### Generator

- [x] Classic FBM Noise
- [x] Constant Color
- [x] Domain Warp Simplex Noise
- [x] Gradient FBM Noise
- [x] Linear Gradient
- [x] Simplex FBM Noise
- [x] Simplex Ridge Noise
- [x] Simplex Turbulence Noise
- [x] UV
- [x] Voronoi Cells Noise
- [x] Voronoise Noise
- [x] Wavelet FBM Noise
- [x] Worley Noise

### Color Adjust

- [x] Brightness / Contrast / Saturation
- [x] Hue
- [ ] Color Polynomial
- [x] White Balance
- [x] Vibrance
- [x] Levels
- [x] Gamma
- [x] RGB Linear to SRGB
- [x] sRGB to RGB Linear
- [x] Exposure
- [x] Channel Mixer
- [x] Posterize
- [ ] Channel Combine

### Color Effect

- [x] Color LUT
- [x] Invert
- [x] Duo Tone
- [x] Threshold
- [ ] False Color

### Color Space

- [x] CMYK <-> RGB
- [x] Color Clamp
- [x] HSV <-> RGB
- [x] LAB <-> RGB
- [x] YIQ <-> RGB
- [x] YPbPr <-> RGB
- [x] YUV <-> RGB
- [x] XYZ <-> RGB
- [x] XYZ <-> LAB
- [x] Channel Subsample

### Color Tone Mapping

HDR -> SDR conversion
- [x] Aces
- [x] Filmic
- [x] Reinhard
- [x] Reinhard Jodie
- [x] Uncharted
- [x] Uncharted 2

### Film Emulation

- [x] Grain
- [x] Light Leak
- [x] Technicolor 1
- [x] Technicolor 2
- [x] Technicolor 3
- [x] Technicolor 3w
- [x] Vignetting
- [x] White Diffusion
- [x] Cine Grain
- [x] Fast Grain
- [x] Halation
- [x] Halation Extract

### Lens

- [x] Barrel Distortion
- [ ] Chromatic Aberration
- [ ] Prism / Kaliedoscope

### Mixing

- [x] Standard Mixing Modes 
    - Additive
    - Average
    - Color Burn
    - Color Dodge
    - Color
    - Darken
    - Difference
    - Exclusion
    - Glow
    - Hard Light
    - Hard Mix
    - Hue
    - Lighten
    - Linear Burn
    - Linear Dodge
    - Linear Light
    - Luminosity
    - MixTemplate.msl
    - Multiply
    - Negation
    - Overlay
    - Phoenix
    - Pin Light
    - Reflect
    - Saturation
    - Screen
    - Soft Light
    - Source Over
    - Subtract
    - Vivid Light

- [ ] Mix modes with Masking
- [x] Fade Curve
- [x] SPK MXR

### Compositing

- [x] Porter Duff compositing
    - Atop
    - In
    - Out
    - Over
    - Xor

### Masking
- [x] Apply Mask
- [x] Foreground Mask (ML)
- [x] Person Mask (ML)

### Tiling

- [ ] Lygia Tiling Ops
- [x] Kaleidoscope
- [ ] Mirror

### Shape Generation

- [x] Circle
- [x] Cross
- [x] Triangle

### Shape Operators

- [x] SDF Blend
- [x] SDF Intersect
- [x] SDF Onion
- [x] SDF Render
- [x] SDF Subtract
- [x] SDF Tile
- [x] SDF Union

### Decimation

- [ ] Dither
- [x] Pixelate
- [x] Hexagonal Pixelate
- [x] Polar Pixelate
- [x] Triangular Pixelate
- [x] CMYK Dot Screen
- [x] Cross Hatch

### Distortion

- [ ] Warp
- [ ] Bump
- [x] Displacement
- [x] Displacement w Mask
- [x] Pinch
- [x] Dent
- [x] Twirl
- [x] Wobble
- [x] Key Point Displacement

### Blur

- [x] Gaussian
- [x] Gaussian Blur Channels
- [x] Gaussian Blur with Mask
- [x] Motion Blur
- [x] Post Process Motion Blur
- [x] Zoom Blur
- [x] Depth of Field 
- [x] Linearize Depth
- [ ] Bloom
- [ ] Gloom
- [ ] Variable Versions of above

### Morphology

- [ ] Sharpen
- [ ] Unsharpen
- [x] Sobel
- [x] Dilation
- [ ] Erode
- [ ] Open
- [ ] Close

### Analysis

- [x] Marching Squares Contour (needs better stability at edges)
- [x] Contour Path
- [ ] Blob Detection (requires nested array support)
- [ ] Segmentation
- [x] Lucas-Kanade Optical Flow
- [x] Gradient Flow
- [x] Gradient Flow Offset
- [ ] Classification
- [x] Face Pose Analysis / Landmark
- [x] Hand Pose Detection / Landmark
- [ ] Body Pose Detection / Landmark
- [ ] Depth Map Prediction
- [x] Metal FX 2x Upsampler (ML based)  
- [x] FXAA Antialiasing  
- [ ] Image Embedding Vector( via fast Clip like model or Vision Feature Print? whats most useful - careful do we want to stray into comfy ui bullshit? )

### ML / AI

- [x] Local LLM (on-device language model)
- [x] Vision Language Model (on-device VLM)


### Info 
- [x] Image Dimensions
- [x] Texture Crop
- [x] Image Resample (Linear / Bilinear / Lancos)
- [ ] Image Pixel to Color (sample at XY -> XYZ)

# Parameters

### Boolean

- [x] Bool
- [x] True
- [x] False
- [x] Logic Operator
- [x] Signal

### Index

- [x] Index
- [x] Index Generator

### Number

- [x] Number
- [x] Graph Time
- [x] System Time
- [x] Timestamp
- [x] Integrator (accrues every frame for now)
- [ ] Derivator
- [x] Number Function (sine, cosine, tangent, their inverses, log, log10, exp, abs)
- [x] Number Math (add, subtract, multiply, divide, power, min, max, modulo)
- [x] Gradient Noise (FBM)
- [x] Remap
- [x] Tween / Easing
- [x] Clamp
- [x] Round
- [ ] Counter
- [x] LFO
- [x] Pulse
- [x] Trigger
- [x] Number Generator
- [x] Smooth (Kalman or 1 Euro Filter?)
- [x] Math Expression
- [x] Number Logic (Comparison)

### Numeric

- [x] Distance
- [x] Easing
- [x] Tween
- [x] Value Blend
- [x] Repeat
- [x] Ripple Repeat
- [x] Pairwise Distance Array

### Vector

- [x] Vector 2
- [x] Vector 3
- [x] Vector 4
- [x] Vector Compose
- [x] Vector Decompose
- [x] Vector 2 Distance
- [x] Vector 3 Distance
- [x] Vector 4 Distance
- [x] Vector Tween
- [x] Vector Array Compose
- [x] Vector Array Decompose
- [x] Vector Array Tween
- [ ] Vector Ops (Cross / Dot / etc)

### Color

- [x] Color
- [x] Color From RGBA
- [x] Color Tween

### Orientation

- [x] Orientation
- [x] Orientation Compose
- [x] Orientation Decompose
- [x] Orientation Tween
- [x] Orientation Array Compose
- [x] Orientation Array Decompose
- [x] Orientation Array Tween

### Transform (Float4x4 Matrix)

- [x] Identity Transform
- [x] Transform Compose
- [x] Rotate Transform
- [x] Scale Transform
- [x] Translate Transform
- [x] Transpose Transform
- [x] Invert Transform
- [x] Decompose Transform
- [x] Transform Array Compose
- [x] Transform Array Decompose
- [x] Transform Array Multiply
- [x] Geometry to Transforms (geometry → transform or position, orientation and UV arrays; to be replaced by Geometry Decompose and Transform Streams)

### String

- [x] String
- [x] String Loader (Text file loader)
- [x] String Components
- [x] String Length
- [x] String Range
- [x] String Case
- [x] String Formatter
- [x] String Scanner
- [x] String Join
- [x] String Wrap
- [x] String Remove Whitespace
- [x] String Difference
- [x] String Split
- [x] String Compare
- [x] Convert to String ( type convert )
- [x] Timestamp Formatter
- [x] Directory Scanner
- [x] String to Timecode Format
- [x] Local LLM Node

### Dictionary

- [x] Dictionary
- [x] Typed Dictionary pass-through nodes
- [x] Dictionary Compose
- [x] Dictionary Decompose
- [x] Dictionary Set Value For Key
- [x] Dictionary Value For Key
- [x] Dictionary Count
- [x] Dictionary Has Key
- [x] Dictionary Remove Key
- [x] Dictionary Merge
- [x] Dictionary From JSON String

### Array

Array nodes are type-agnostic and can work with any compatible Fabric port type selected in Settings.

- [x] Array Queue Value
- [x] Array Count
- [x] Array First Value
- [x] Array Last Value
- [x] Array Value at Index
- [x] Array Append
- [x] Array Replace Value At Index
- [x] Array Split at Index
- [x] Array Subarray
- [x] Array Reverse
- [x] Array Shuffle
- [x] Array Range Interpolate
- [x] Array Resample
- [x] Line Points
- [x] Ring Points
- [x] Grid Points
- [x] Repeat Value
- [x] Simplify Polyline (Simplification of Array of Vector 2 Points via Ramer-Douglas-Peucker algo)
- [ ] Multiplexer
- [ ] Demultiplexer
- [ ] Sort (? what does this mean for some types ?)

### Signaling Nodes

- [x] Sample and Hold
- [x] Pulse
- [x] Signal
- [x] Timeline (Multi-track keyframe animation with bezier interpolation)

# Other Nodes

###  I / O

- [x] Audio Input Spectrum
- [x] Keyboard
- [x] Mouse / Touch / Cursor (macOS)
- Cursor outputs its position in Pixels and in Units (−1 to 1 across, aspect-scaled up), placed in the output view wherever it is hosted, and Tap
- [x] OSC Input (OSCKit)
- [ ] OSC Output
- [x] MIDI Input (MIDIKit, learn mode)
- [ ] MIDI Output
- [x] HID Input (IOKit)
- [x] Game Controller Input (GameController.framework)
- [ ] HID Output
- [ ] NDI Input
- [ ] NDI Output
- [x] Syphon Input
- [x] Syphon Output
- [x] Artnet Input (DMX Input: Art-Net + sACN, answers ArtPoll)
- [x] Artnet Output (DMX Output: Art-Net + sACN, multi-universe)
- [x] DMX Pixel Map (image → LED / fixture channels)
- [x] DMX Fixture (named channels, 16-bit pan / tilt)
- [ ] Depth Camera Input (Orbec / Kinect)

###  Info Nodes
 - [x] Rendering Destination Dimensions
 - [x] Units to Pixels
 - [x] Pixels to Units
 - [ ] Mesh Hit Test
 - [x] Frame Rate
 - [x] Frame Counter
 - [x] Log
 - [x] Visualize
 - [x] JavaScript
 - [x] Switch
 - [x] Gate
 - [x] Matrix Switch

 
 


### Point clouds and Gaussian splats

Point Loader publishes only what the file has, so its points draw through Geometry Compose (Point) with any material that has a Point Sprite. Points without color take the material's.

| Attribute | From |
|---|---|
| position | `x y z` |
| color, optional | PLY `red green blue [alpha]`, `diffuse_*`, or a splat file's `f_dc_*` and `opacity`; PCD `rgb` / `rgba`; XYZ columns |
| normal, optional | PLY `nx ny nz`, unless all zero as splat files write them; PCD `normal_x/y/z`; XYZ columns |
| intensity, custom, optional | PLY `intensity` / `scalar_intensity`; PCD `intensity`; XYZ and PTS columns, as stored |

XYZ and PTS columns go by their number: 3 `x y z`; 4 adds intensity; 6 adds normals when the sampled rows are unit vectors, else colors; 7 is `x y z intensity r g b`; 9 is `x y z r g b nx ny nz`. PCD may be ascii, binary or binary_compressed. LAS, LAZ, E57 and compressed PLY are not read.

Splat points carry `position`, `color` (linear opacity in alpha), `scale`, `rotation` and, when the scene has them, `sh`, which stays with the points but is too wide for a stream. Draw them with Splat Geometry, Points Sort's Order wired into its Order, and the Gaussian Splat material. Points Sort's camera is in the points' own space. Geometry Compose (Point) also works, but caps splats at 511 pixels.

A .sog is read bundled (one ZIP), versions 2 and 3; version 3's opacity above 1 is clamped to 1, and its fourth SH band dropped. A loose `meta.json` folder and streamed SOG (`lod-meta.json`) are not read.

Center & Fit on either loader moves the points to the origin and scales their largest side to 1 unit, as on Model Mesh, but into the points themselves, splat sizes included. Splats go by all but the outermost 1% of centers on each axis, so strays don't shrink the subject, and a 4D scene by its first moment.

Both loaders have an Execution Policy in Settings, not an input, starting Synchronous: the file, and a 4D scene's segment at Time, load before the frame goes on, so an export always has them. Asynchronous keeps rendering and sends them in a later frame; an offscreen render does not wait for them. It runs outside the deferred-result system below, which would hold a frame slot for the whole load.

### Count inputs

A Count input (Repeat, Repeat Value, Ripple Repeat, the Array Resample and Interpolate nodes, Line, Ring and Grid Points, Points Line, Ring and Grid, Stream Broadcast, Stream Random) takes any count up to Int32's maximum, the same on every device, so a file keeps its count wherever it opens. When the node runs, it makes at most what one buffer on this device holds (`MTLDevice.maxBufferLength` over the element's size) and shows a warning when that is fewer than asked for. A grid gives up Rows first, then Columns when one row is already too many. Memory beyond that is the user's to judge: a large array built on the CPU can still exhaust the machine.

### Frame command buffers and image ownership

The display renderer and `GraphRenderer.makeCommandBuffer()` provide an MPS-compatible command buffer. Offscreen hosts should use that factory when nodes may continue a frame across command-buffer segments. Caller-created MPS wrappers are rejected at graph entry because their internal continuations cannot participate in Fabric's image-lifetime tracking. Ordinary Metal command buffers remain usable for graph execution that does not require MPS continuation/readback.

A synchronous analyzer ends its encoders, encodes any required managed-storage synchronization, then calls `try renderer.waitForGPUResults(commandBuffer:)` on the graph execution owner. The owner captures and waits for the submitted underlying segment, checks its error, and leaves the stable wrapper ready for downstream encoding. Nodes do not commit the final frame or present it.

Images come from the context's GPU allocator: automatic Metal heaps shared by every renderer handed that context, including Render to Image's own renderer. Image versions get distinct texture objects, and the heap reuses their storage only after the final texture owner releases it. Ports own their images; materials, recorded draws and normally retaining Metal command buffers own the textures they use. That protects images passed between renderers and across Iterator occurrences without port scans, special binding APIs or global recycling scopes. Abandoning an uncommitted continuation does not release resources still owned by an earlier submitted segment. There is no explicit image release: drop your reference, and storage follows image and GPU ownership. Published contents remain immutable while any consumer uses them.

Render to Image publishes distinct copies of reusable depth and MRT attachments so subsequent invocations do not overwrite published outputs. Colour outputs already use a fresh image per invocation. Iterator records contribute lights and shadow casters to the current target alongside their colour draws. Root and iterated objects share target-wide lighting and shadows; captured commands preserve each iteration rather than reading the final mutable object again. An Iterator inside Render to Image contributes all iterations to that target; Render to Image inside an Iterator publishes a separate image per invocation. Nested Iterators restore their enclosing iteration information on return.

### CPU results from GPU analysis

Every node that reads results back from the GPU (Contour Path, Stream to Array, Stream Count, Points Count) adopts `NodeExecutionPolicy`: an **Execution Policy** input, also available procedurally as `executionPolicy: Node.ExecutionPolicy`. Stream to Array, Stream Count and Points Count start `.asynchronous`, so a new node never stalls the frame; Contour Path starts `.synchronous`. `.synchronous` completes the work so far through `GraphRenderer.waitForGPUResults(commandBuffer:)`, decodes the result and publishes it before downstream execution. `.asynchronous` leaves submission to the frame owner and publishes a completed result on the next matching node/Iterator execution. Each iteration receives its own result. If the GPU is behind, delivery may take more than one frame; it never waits in this mode. Switching policy invalidates older deferred delivery and evaluates the current input again. Graphs saved with the old Result Timing values (Sync, Async) open as Synchronous.

Contour Path uses the scoped `commandBuffer.addCompletion` mechanism below for next-frame delivery. It captures independent readback buffers and invocation metadata, with no per-node ready-result polling. Abandoned requests are retried by graph scheduling in the affected execution context. `GPUResultReadback<Value>` remains available for compatibility with older single-stream callers; it does not provide Iterator-scoped delivery and is not used by Contour Path.

Contour Path allocates independently owned counter/segment buffers for each request, caps capacity by the image's possible segment count and the device's buffer limit, and keeps unchanged completed output without re-running GPU analysis. This migration covers Fabric's direct GPU-buffer-to-CPU analyzer. Sight's matching feature branch adopts the shared handoff for MPS numerical inference and calibration; Fabric's Vision-based Face/Hand analysis remains a separate migration.

Plugin processors can override the read-only `Node.isDirty` getter to include pending result delivery, combining it with `super.isDirty`. `markDirty()` and `markClean()` continue to own Fabric's input dirty flag. `Node.reorderPorts(_:)` and `Graph.withoutUndoRegistration(_:)` are public so plugin settings can preserve port identities/order and register one coherent undo operation for a topology change.

### Deferred GPU results, including Iterators

For new nonblocking analyzers, register decoding during `execute` with the graph-provided command buffer:

```swift
// Encode GPU work and any managed-storage synchronization first.
// Each request owns its readback storage until this closure has run.
try commandBuffer.addCompletion { [readbackBuffer, output] in
    let result = try decode(readbackBuffer)
    output.send(result)
}
```

Metal's completion callback only signals readiness. Fabric runs the closure on the graph execution owner at a later root execution boundary. Sends are staged atomically: a throwing closure publishes none of its sends. Staged values become visible immediately before the next matching node execution, including a clean processor, so downstream consumers run with the delivered value. A slower GPU can postpone delivery beyond the next display frame. Do not mutate live node state or execute graph work from an ordinary Metal completion handler.

Inside an Iterator, Fabric restores each iteration's most recently delivered outputs; an iteration with no delivered value receives nil for participating outputs. Nested Iterators have independent scopes under each enclosing iteration. Outside an Iterator, the same API uses the renderer's default scope. Synchronous nodes need no changes. `cancelPendingCompletions()` invalidates earlier requests when a setting or input makes them obsolete; stopping/removing nodes, changing port schemas, and removing iteration slots also cancel their delivery. Cancellation does not release GPU readback storage before submitted work finishes.

Use `GraphRenderer.makeCommandBuffer()` for offscreen execution. `addCompletion` throws outside active node execution or with an ordinary caller-created Metal command buffer. Do not commit the final graph buffer from a node. Submitted continuations deliver independently of an abandoned final segment. Whole-frame admission bounds outstanding GPU/decode batches by `Context.maxBuffersInFlight`; it drains ready results before waiting. No work is silently dropped.

The mechanism is opt-in: output capture cells, typed result storage, and iteration scopes are created only for participating nodes. Warmed scopes use root-local integer handles and direct array slots, not per-node identity maps or port scans. Request closures and independently owned readback resources still have real lifetime/allocation costs. Existing `GPUResultReadback` analyzers are not automatically migrated by this API; their request-storage capacity and delivery behavior must be reviewed when adopting it.
