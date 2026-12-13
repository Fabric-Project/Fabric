//
//  GaussianSplat.metal
//  Fabric
//
//  The Gaussian Splat Material's shader, compiled at run time by Satin (which injects Vertex,
//  VertexUniforms and the buffer index constants).
//
//  No vertex attributes are fetched through stage_in: every splat attribute is read from its
//  buffer by index, so the draw can visit splats in the order Points Sort wrote (Splat Geometry's
//  `order` attribute) rather than buffer order. Each buffer is found by its attribute's name,
//  through the `SATIN_BUFFER_<NAME>` macros Satin writes for the draw's geometry, so the shader
//  assumes no slot. Strides and SH's format come from the draw's attribute locations, which the
//  material writes to the uniforms before each draw.
//
//  `sh` is a Points attribute like the others: one record per splat of RGB triples, coefficient by
//  coefficient. Without one, or without `order`, the shader compiles without that buffer.
//
//  Two draws are supported:
//  - Points (Geometry Compose, primitive Point; `SATIN_POINT_PRIMITIVE`): one point sprite per
//    splat, sized to cover it. Simple, but point sizes cap at 511 px, so splats bigger than that
//    on screen are cropped.
//  - Instanced quads (Splat Geometry): one triangle-strip quad per splat instance, oriented to the
//    splat's 2D axes. No size cap and less overdraw for elongated splats.
//
//  The fragment stage evaluates the Gaussian from the pixel's window position, so both draws
//  share it.
//  One splat's SH record: an RGB triple per coefficient, half or float, packed one after another.
//  The view-dependent part of a splat's color: SH bands 1 to `degree` toward `dir`, the unit
//  direction from the camera to the splat in the splat's own space. Same basis and signs as the
//  3DGS reference renderer.
//

#include <metal_stdlib>
using namespace metal;

typedef struct {
    float splatScale;       // slider, 0.0, 4.0, 1.0, Splat Scale
    float opacityScale;     // slider, 0.0, 2.0, 1.0, Opacity
    float brightness;       // slider, 0.0, 4.0, 1.0, Brightness
    int maxSHDegree;        // slider, 0, 3, 3, Max SH Degree
    float alphaCutoff;      // slider, 0.0, 0.1, 0.004, Alpha Cutoff
    float antialiased;      // slider, 0.0, 1.0, 0.0, Antialiased
    float srgbToLinear;     // slider, 0.0, 1.0, 1.0, sRGB To Linear
    float maxScreenRadius;  // slider, 8.0, 4096.0, 2048.0, Max Screen Radius
    // Written by the material before each draw; not inputs.
    int valid;
    int positionStride;
    int colorStride;
    int scaleStride;
    int rotationStride;
    int shDegree;
    int shHalf;
    int shStride;
} GaussianSplatUniforms;

typedef struct {
    float4 position [[position]];
    float pointSize [[point_size]];
    // Per splat; the same at every vertex of a quad.
    float3 color [[flat]];
    float opacity [[flat]];
    // The inverse 2D covariance in window pixels (y down): a, b, c of [[a b] [b c]].
    float3 conic [[flat]];
    // The splat's center in window pixels.
    float2 center [[flat]];
} GaussianSplatVertexData;

constant float SH_C0 = 0.28209479177387814;
constant float SH_C1 = 0.4886025119029199;
constant float SH_C2[5] = { 1.0925484305920792, -1.0925484305920792, 0.31539156525252005, -1.0925484305920792, 0.5462742152960396 };
constant float SH_C3[7] = { -0.5900435899266435, 2.890611442640554, -0.4570457994644658, 0.3731763325901154, -0.4570457994644658, 1.445305721320277, -0.5900435899266435 };

inline float3 splatLoadFloat3(device const uchar *base, int stride, uint index) {
    return float3(*(device const packed_float3 *)(base + index * uint(stride)));
}

inline float4 splatLoadFloat4(device const uchar *base, int stride, uint index) {
    return float4(*(device const packed_float4 *)(base + index * uint(stride)));
}

/// One splat's SH record: an RGB triple per coefficient, half or float, packed one after another.
struct SplatSH {
    device const uchar *base;
    bool isHalf;

    float3 operator()(int k) const {
        device const uchar *p = base + uint(k) * (isHalf ? 6u : 12u);
        return isHalf ? float3(*(device const packed_half3 *)p) : float3(*(device const packed_float3 *)p);
    }
};

// The splat attributes the shader reads, by name; without all four it compiles a vertex stage
// that draws nothing.
#if defined(SATIN_BUFFER_POSITION) && defined(SATIN_BUFFER_COLOR) && defined(SATIN_BUFFER_SCALE) && defined(SATIN_BUFFER_ROTATION)
#define SPLAT_HAS_SPLATS 1
#endif

/// The view-dependent part of a splat's color: SH bands 1 to `degree` toward `dir`, the unit
/// direction from the camera to the splat in the splat's own space. Same basis and signs as the
/// 3DGS reference renderer.
inline float3 splatEvaluateSH(SplatSH coefficient, int degree, float3 dir) {
    const float x = dir.x, y = dir.y, z = dir.z;
    float3 result = SH_C1 * (-y * coefficient(0) + z * coefficient(1) - x * coefficient(2));
    if (degree < 2) { return result; }

    const float xx = x * x, yy = y * y, zz = z * z;
    const float xy = x * y, yz = y * z, xz = x * z;
    result += SH_C2[0] * xy * coefficient(3)
            + SH_C2[1] * yz * coefficient(4)
            + SH_C2[2] * (2.0 * zz - xx - yy) * coefficient(5)
            + SH_C2[3] * xz * coefficient(6)
            + SH_C2[4] * (xx - yy) * coefficient(7);
    if (degree < 3) { return result; }

    result += SH_C3[0] * y * (3.0 * xx - yy) * coefficient(8)
            + SH_C3[1] * xy * z * coefficient(9)
            + SH_C3[2] * y * (4.0 * zz - xx - yy) * coefficient(10)
            + SH_C3[3] * z * (2.0 * zz - 3.0 * xx - 3.0 * yy) * coefficient(11)
            + SH_C3[4] * x * (4.0 * zz - xx - yy) * coefficient(12)
            + SH_C3[5] * z * (xx - yy) * coefficient(13)
            + SH_C3[6] * x * (xx - 3.0 * yy) * coefficient(14);
    return result;
}

inline float3 splatSRGBToLinear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

inline float3x3 splatRotation(float4 q) {
    // q is x, y, z, w; columns of the rotation matrix.
    const float x = q.x, y = q.y, z = q.z, w = q.w;
    return float3x3(
        float3(1.0 - 2.0 * (y * y + z * z), 2.0 * (x * y + w * z), 2.0 * (x * z - w * y)),
        float3(2.0 * (x * y - w * z), 1.0 - 2.0 * (x * x + z * z), 2.0 * (y * z + w * x)),
        float3(2.0 * (x * z + w * y), 2.0 * (y * z - w * x), 1.0 - 2.0 * (x * x + y * y)));
}

inline GaussianSplatVertexData splatCulled() {
    GaussianSplatVertexData out;
    out.position = float4(2.0, 2.0, 2.0, 1.0);
    out.pointSize = 0.0;
    out.color = float3(0.0);
    out.opacity = 0.0;
    out.conic = float3(0.0);
    out.center = float2(0.0);
    return out;
}

vertex GaussianSplatVertexData gaussianSplatVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    ushort amp_id [[amplification_id]],
    constant VertexUniforms *vertexUniforms [[buffer(VertexBufferVertexUniforms)]],
    constant GaussianSplatUniforms &uniforms [[buffer(VertexBufferMaterialUniforms)]]
#if defined(SPLAT_HAS_SPLATS)
    , device const uchar *positions [[buffer(SATIN_BUFFER_POSITION)]]
    , device const uchar *colors [[buffer(SATIN_BUFFER_COLOR)]]
    , device const uchar *scales [[buffer(SATIN_BUFFER_SCALE)]]
    , device const uchar *rotations [[buffer(SATIN_BUFFER_ROTATION)]]
#endif
#if defined(SATIN_BUFFER_ORDER)
    , device const uint *order [[buffer(SATIN_BUFFER_ORDER)]]
#endif
#if defined(SATIN_BUFFER_SH)
    , device const uchar *shRecords [[buffer(SATIN_BUFFER_SH)]]
#endif
    )
{
#if !defined(SPLAT_HAS_SPLATS)
    return splatCulled();
#else
#if defined(SATIN_POINT_PRIMITIVE)
    const uint slot = vertexID;
    const float2 corner = float2(0.0);
#else
    const uint slot = instanceID;
    // Triangle strip: (-1,-1), (1,-1), (-1,1), (1,1).
    const float2 corner = float2((vertexID & 1u) ? 1.0 : -1.0, (vertexID & 2u) ? 1.0 : -1.0);
#endif

    if (uniforms.valid == 0) { return splatCulled(); }
#if defined(SATIN_BUFFER_ORDER)
    const uint splat = order[slot];
#else
    const uint splat = slot;
#endif

    const VertexUniforms vu = vertexUniforms[amp_id];
    const float3 p = splatLoadFloat3(positions, uniforms.positionStride, splat);
    const float4 colorOpacity = splatLoadFloat4(colors, uniforms.colorStride, splat);

    // Opacity first: a splat too faint to reach the cutoff anywhere is never drawn.
    float opacity = colorOpacity.a * uniforms.opacityScale;
    if (opacity < uniforms.alphaCutoff) { return splatCulled(); }

    const float4 viewPosition = vu.modelViewMatrix * float4(p, 1.0);
    const float4x4 projection = vu.projectionMatrix;
    const bool orthographic = projection[3][3] > 0.5;
    const float tz = -viewPosition.z;
    if (!orthographic && tz <= 0.01) { return splatCulled(); }

    float4 clip = projection * viewPosition;
    const float2 ndc = clip.xy / clip.w;
    // Depth only here: whether the splat reaches the viewport depends on its extent, below.
    if (clip.z < 0.0 || clip.z > clip.w) { return splatCulled(); }

    // 3D covariance in the splat's space, then in view space (the model-view carries any model
    // rotation and scale): Σ = (R S)(R S)ᵀ, Σv = W Σ Wᵀ.
    const float3 scale = splatLoadFloat3(scales, uniforms.scaleStride, splat) * uniforms.splatScale;
    float4 q = splatLoadFloat4(rotations, uniforms.rotationStride, splat);
    q = q / max(length(q), 1e-8);
    const float3x3 R = splatRotation(q);
    const float3x3 M = float3x3(R[0] * scale.x, R[1] * scale.y, R[2] * scale.z);
    const float3x3 W = float3x3(vu.modelViewMatrix[0].xyz, vu.modelViewMatrix[1].xyz, vu.modelViewMatrix[2].xyz);
    const float3x3 T = W * M;
    const float3x3 viewCovariance = T * transpose(T);

    // The projection's Jacobian at the splat, in pixels (y up). x and y are clamped to 1.3× the
    // frustum, as in the reference renderer, so splats at the edge don't explode.
    const float2 viewportSize = vu.viewport.zw;
    const float fx = projection[0][0] * viewportSize.x * 0.5;
    const float fy = projection[1][1] * viewportSize.y * 0.5;
    float3 j0, j1;
    if (orthographic) {
        j0 = float3(fx, 0.0, 0.0);
        j1 = float3(0.0, fy, 0.0);
    } else {
        const float limitX = 1.3 / projection[0][0];
        const float limitY = 1.3 / projection[1][1];
        const float tx = clamp(viewPosition.x / tz, -limitX, limitX) * tz;
        const float ty = clamp(viewPosition.y / tz, -limitY, limitY) * tz;
        j0 = float3(fx / tz, 0.0, fx * tx / (tz * tz));
        j1 = float3(0.0, fy / tz, fy * ty / (tz * tz));
    }
    float a = dot(j0, viewCovariance * j0);
    float b = dot(j0, viewCovariance * j1);
    float c = dot(j1, viewCovariance * j1);

    // Low-pass: every splat covers at least about a pixel. Splats trained with the 2D filter
    // (Mip-Splatting, SPZ antialiased) keep their energy by scaling opacity to match.
    const float determinantBefore = a * c - b * b;
    a += 0.3;
    c += 0.3;
    const float determinant = a * c - b * b;
    if (determinant <= 0.0) { return splatCulled(); }
    if (uniforms.antialiased > 0.5) {
        opacity *= sqrt(max(determinantBefore / determinant, 0.0));
    }
    opacity = min(opacity, 0.99);
    if (opacity < uniforms.alphaCutoff) { return splatCulled(); }

    // Extent: where the Gaussian falls to the alpha cutoff, at most 3σ, along each 2D axis.
    const float mid = 0.5 * (a + c);
    const float spread = sqrt(max(0.1, mid * mid - determinant));
    const float lambda1 = mid + spread;
    const float lambda2 = max(mid - spread, 0.1);
    const float sigmas = min(3.0, sqrt(2.0 * log(opacity / max(uniforms.alphaCutoff, 1e-4))));
    const float radius1 = min(sigmas * sqrt(lambda1), uniforms.maxScreenRadius);
    const float radius2 = min(sigmas * sqrt(lambda2), uniforms.maxScreenRadius);

    // Cull by the splat's extent, not its center: a large splat centered off screen can still
    // cover it. (Point sprites are clipped by their center anyway; quads aren't.)
    const float2 center = float2((ndc.x * 0.5 + 0.5) * viewportSize.x + vu.viewport.x,
                                 (0.5 - ndc.y * 0.5) * viewportSize.y + vu.viewport.y);
    const float reach = max(radius1, radius2);
    if (center.x + reach < vu.viewport.x || center.x - reach > vu.viewport.x + viewportSize.x ||
        center.y + reach < vu.viewport.y || center.y - reach > vu.viewport.y + viewportSize.y) {
        return splatCulled();
    }

    // Color: view-independent part plus SH, toward the splat from the camera in the splat's space.
    float3 color = colorOpacity.rgb;
#if defined(SATIN_BUFFER_SH)
    const int degree = min(uniforms.shDegree, uniforms.maxSHDegree);
    if (degree > 0) {
        // Toward the splat from the camera, in the splat's own space: the world direction taken
        // back through the inverse of the model's 3×3 (any rotation, scale or mirror). The inverse
        // is the cofactor rows over the determinant; only its sign matters for a direction.
        const float3 worldPosition = (vu.modelMatrix * float4(p, 1.0)).xyz;
        const float3 c0 = vu.modelMatrix[0].xyz, c1 = vu.modelMatrix[1].xyz, c2 = vu.modelMatrix[2].xyz;
        const float3 r0 = cross(c1, c2), r1 = cross(c2, c0), r2 = cross(c0, c1);
        const float3 worldDirection = worldPosition - vu.worldCameraPosition;
        const float3 direction = normalize(float3(dot(r0, worldDirection), dot(r1, worldDirection), dot(r2, worldDirection))
                                           * sign(dot(c0, r0)));
        // Each splat's record holds every coefficient of the data's degree.
        SplatSH sh;
        sh.base = shRecords + splat * uint(uniforms.shStride);
        sh.isHalf = uniforms.shHalf != 0;
        color += splatEvaluateSH(sh, degree, direction);
    }
#endif
    color = max(color, 0.0);
    if (uniforms.srgbToLinear > 0.5) { color = splatSRGBToLinear(color); }
    color *= uniforms.brightness;

    GaussianSplatVertexData out;
    out.color = color;
    out.opacity = opacity;
    // The conic in window pixels: y runs down there, which negates b.
    out.conic = float3(c, b, a) / determinant;
    out.center = center;

#if defined(SATIN_POINT_PRIMITIVE)
    out.pointSize = 2.0 * max(radius1, radius2) + 1.0;
#else
    // Quad corners along the 2D covariance's axes (y up), to NDC, scaled by w.
    float2 axis1 = abs(b) < 1e-6 ? (a >= c ? float2(1.0, 0.0) : float2(0.0, 1.0)) : normalize(float2(b, lambda1 - a));
    const float2 axis2 = float2(-axis1.y, axis1.x);
    const float2 offsetPixels = corner.x * axis1 * radius1 + corner.y * axis2 * radius2;
    clip.xy += offsetPixels * 2.0 / viewportSize * clip.w;
    out.pointSize = 1.0;
#endif
    out.position = clip;
    return out;
#endif
}

fragment half4 gaussianSplatFragment(GaussianSplatVertexData in [[stage_in]],
                                     constant GaussianSplatUniforms &uniforms [[buffer(FragmentBufferMaterialUniforms)]])
{
    const float2 d = in.position.xy - in.center;
    const float power = -0.5 * (in.conic.x * d.x * d.x + in.conic.z * d.y * d.y) - in.conic.y * d.x * d.y;
    if (power > 0.0) { discard_fragment(); }
    const float alpha = min(0.99, in.opacity * exp(power));
    if (alpha < uniforms.alphaCutoff) { discard_fragment(); }
    // Straight alpha: the material blends source-alpha over.
    return half4(half3(in.color), half(alpha));
}
