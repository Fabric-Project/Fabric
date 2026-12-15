//
//  PixelMap.metal
//  Fabric
//
//  Samples an image at a list of points (one per light / LED), and draws a
//  preview of where they sit. Points are in Fabric's canonical presentation
//  coordinates (0–1, top left); textureTransform maps them to the stored
//  texture.
//

#include <metal_stdlib>
using namespace metal;

/// Mirrors PixelMapUniforms in Nodes/Parameters/IO/DMX/PixelMapNode.swift, field for field.
struct PixelMapUniforms
{
    float4x4 textureTransform;   // canonical UV → stored UV
    uint2    imageSize;          // stored size in pixels
    uint     pointCount;
    int      sampleRadius;       // average (2r + 1)² pixels per point
    int      markerRadius;       // preview marker half size, pixels
};

static inline int2 storedPixel(float2 canonical, constant PixelMapUniforms& uniforms)
{
    float2 stored = (uniforms.textureTransform * float4(canonical, 0.0f, 1.0f)).xy;
    float2 size = float2(uniforms.imageSize);
    return int2(clamp(floor(stored * size), float2(0.0f), size - 1.0f));
}

kernel void pixelMapSample(texture2d<float, access::read> image [[texture(0)]],
                           constant PixelMapUniforms& uniforms [[buffer(0)]],
                           device const float2* points [[buffer(1)]],
                           device float4* colors [[buffer(2)]],
                           uint pointIndex [[thread_position_in_grid]])
{
    if (pointIndex >= uniforms.pointCount) { return; }

    int2 centre = storedPixel(points[pointIndex], uniforms);
    int2 lastPixel = int2(uniforms.imageSize) - 1;
    int radius = uniforms.sampleRadius;

    float4 total = float4(0.0f);
    for (int offsetY = -radius; offsetY <= radius; offsetY++)
    {
        for (int offsetX = -radius; offsetX <= radius; offsetX++)
        {
            total += image.read(uint2(clamp(centre + int2(offsetX, offsetY), int2(0), lastPixel)));
        }
    }
    float sampleCount = float((2 * radius + 1) * (2 * radius + 1));
    colors[pointIndex] = total / sampleCount;
}

kernel void pixelMapCopy(texture2d<float, access::read>  image  [[texture(0)]],
                         texture2d<float, access::write> output [[texture(1)]],
                         uint2 position [[thread_position_in_grid]])
{
    if (position.x >= output.get_width() || position.y >= output.get_height()) { return; }
    float4 color = image.read(position);
    output.write(float4(color.rgb * 0.6f, color.a), position);   // dimmed, so markers stand out
}

// One thread per marker pixel: x = point, y = pixel in the marker square.
// Inside shows the colour that light gets; the outline is white.
kernel void pixelMapMarkers(texture2d<float, access::write> output [[texture(0)]],
                            constant PixelMapUniforms& uniforms [[buffer(0)]],
                            device const float2* points [[buffer(1)]],
                            device const float4* colors [[buffer(2)]],
                            uint2 position [[thread_position_in_grid]])
{
    uint pointIndex = position.x;
    int side = 2 * uniforms.markerRadius + 1;
    if (pointIndex >= uniforms.pointCount || int(position.y) >= side * side) { return; }

    int2 offset = int2(int(position.y) % side, int(position.y) / side) - uniforms.markerRadius;
    int2 pixel = storedPixel(points[pointIndex], uniforms) + offset;
    if (any(pixel < 0) || any(pixel >= int2(uniforms.imageSize))) { return; }

    bool isOutline = abs(offset.x) == uniforms.markerRadius || abs(offset.y) == uniforms.markerRadius;
    float4 color = isOutline ? float4(1.0f) : float4(colors[pointIndex].rgb, 1.0f);
    output.write(color, uint2(pixel));
}
