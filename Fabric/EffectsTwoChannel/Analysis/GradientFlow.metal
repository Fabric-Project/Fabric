//
//  TestPostProcessor.metal
//  v
//
//  Created by Anton Marini on 7/15/24.
//
// description: Computes gradient-based optical flow between two images as a signed-RG flow field.
//
// Inputs follow LucasKanadeOpticalFlowNode: tex0 is the current frame, tex1 the previous one.
//
// Output uses the same flow coordinate system as LucasKanadeOpticalFlowNode and Satin's velocity buffer:
//   R = X displacement in UV space, positive = rightward
//   G = Y displacement in UV space, positive = downward (texture-space convention)
//   B = 0, A = 1
// Displacement is current - previous, the direction content moved. Magnitude is the normalised
// brightness response weighted by Scale, read directly as UV, so Scale sets how far a given change moves.

#include <metal_stdlib>
using namespace metal;

// #define SAMPLEDOF_DEBUG
#define SAMPLER_PRECISION half4
#define SAMPLER_TYPE texture2d<half>
#include "../../lygia/sampler.msl"
#include "../../lygia/color/luminance.msl"
#include "../../Shaders/FabricImageTextureTransform.metal"

struct PostUniforms {
    float2 scale; // slider, 0.0, 10.0, 0.0, Scale
    float2 offset; // slider, 0.0, 10.0, 0.0, Offset
    float  lambda; // slider, 0.0, 1.0, 0.0, Lambda
};

fragment half4 postFragment( VertexData in [[stage_in]],
    constant PostUniforms &u [[buffer( FragmentBufferMaterialUniforms )]],
    constant float4x4 *imageTransforms [[buffer(FragmentBufferCustom10)]],
    texture2d<half, access::sample> tex0 [[texture( FragmentTextureCustom0 )]],
    texture2d<half, access::sample> tex1 [[texture( FragmentTextureCustom1 )]])
{
    
    float2 texSize0 = fabricPresentationSize(
        imageTransforms[0],
        float2(tex0.get_width(), tex0.get_height())
    );
    float2 texSize1 = fabricPresentationSize(
        imageTransforms[1],
        float2(tex1.get_width(), tex1.get_height())
    );

    // If tex0/tex1 differ in size, this preserves the slightly-odd behavior
    // of applying offsets in each texture's own pixel space.
    float2 x0 = float2(u.offset.x, 0.0) / texSize0;
    float2 y0 = float2(0.0, u.offset.y) / texSize0;
    float2 x1 = float2(u.offset.x, 0.0) / texSize1;
    float2 y1 = float2(0.0, u.offset.y) / texSize1;

    // Original had texcoord0 and texcoord1; in post we usually have one uv.
    // Keep the “two coord sets” concept by treating both as the same uv.
    float2 tc0 = in.texcoord;
    float2 tc1 = in.texcoord;

    // Flow is solved on luminance, so every colour channel contributes to one (x, y) pair.
    half current  = luminance(SAMPLER_FNC(tex0, fabricTextureCoordinate(imageTransforms[0], tc0)));
    half previous = luminance(SAMPLER_FNC(tex1, fabricTextureCoordinate(imageTransforms[1], tc1)));

    // previous - current: by brightness constancy, this times the gradient points along current - previous motion.
    half curdif = previous - current;

    // calculate the gradient, summing gradients from both frames
    half gradx = luminance(SAMPLER_FNC(tex1, fabricTextureCoordinate(imageTransforms[1], tc1 + x1))) - luminance(SAMPLER_FNC(tex1, fabricTextureCoordinate(imageTransforms[1], tc1 - x1)));
    gradx +=     luminance(SAMPLER_FNC(tex0, fabricTextureCoordinate(imageTransforms[0], tc0 + x0))) - luminance(SAMPLER_FNC(tex0, fabricTextureCoordinate(imageTransforms[0], tc0 - x0)));

    half grady = luminance(SAMPLER_FNC(tex1, fabricTextureCoordinate(imageTransforms[1], tc1 + y1))) - luminance(SAMPLER_FNC(tex1, fabricTextureCoordinate(imageTransforms[1], tc1 - y1)));
    grady +=     luminance(SAMPLER_FNC(tex0, fabricTextureCoordinate(imageTransforms[0], tc0 + y0))) - luminance(SAMPLER_FNC(tex0, fabricTextureCoordinate(imageTransforms[0], tc0 - y0)));

    // Floored so a flat region with Lambda at 0 gives zero flow rather than 0 / 0.
    half gradmag = max(sqrt((gradx * gradx) + (grady * grady) + half(u.lambda)), 1e-4h);

    half vx = curdif * (gradx / gradmag) * half(u.scale.x);
    half vy = curdif * (grady / gradmag) * half(u.scale.y);

    return half4(vx, vy, 0.0h, 1.0h);
}
