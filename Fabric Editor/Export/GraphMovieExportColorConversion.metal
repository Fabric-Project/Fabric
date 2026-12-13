//
//  GraphMovieExportColorConversion.metal
//  Fabric Editor
//
//  Converts a rendered graph frame to the code values of a movie's color space.
//

#include <metal_stdlib>
using namespace metal;

// Matches GraphMovieExportTransfer in GraphMovieExporter.swift; its other value, 1, is PQ.
constant uint movieTransferSRGB = 0;
constant uint movieTransferHybridLogGamma = 2;

struct GraphMovieExportColorConversionUniforms
{
    float3x3 linearSRGBToMoviePrimaries;
    uint transfer;
    uint preservesAlpha;
    float referenceWhiteNits;
    float hybridLogGammaPeakNits;
};

static float3 sRGBEncode(float3 linear)
{
    const float3 clipped = saturate(linear);
    return select(1.055 * pow(clipped, 1.0 / 2.4) - 0.055, clipped * 12.92, clipped <= 0.0031308);
}

// SMPTE ST 2084.
static float3 perceptualQuantizerEncode(float3 nits)
{
    const float3 luminance = pow(saturate(nits / 10000.0), 2610.0 / 16384.0);
    const float3 numerator = 3424.0 / 4096.0 + (2413.0 / 128.0) * luminance;
    const float3 denominator = 1.0 + (2392.0 / 128.0) * luminance;
    return pow(numerator / denominator, 2523.0 / 32.0);
}

// ITU-R BT.2100 HLG: display light through the inverse OOTF (system gamma 1.2 at 1,000 nits), then the OETF.
static float3 hybridLogGammaEncode(float3 nits, float peakNits)
{
    const float3 displayLight = saturate(nits / peakNits);
    const float displayLuminance = dot(displayLight, float3(0.2627, 0.6780, 0.0593));
    const float3 sceneLight = saturate(displayLight * pow(max(displayLuminance, 1e-6), (1.0 - 1.2) / 1.2));

    const float3 shadows = sqrt(3.0 * sceneLight);
    const float3 highlights = 0.17883277 * log(max(12.0 * sceneLight - 0.28466892, 1e-6)) + 0.55991073;
    return select(highlights, shadows, sceneLight <= 1.0 / 12.0);
}

kernel void convertGraphMovieExportColor(texture2d<float, access::read> renderedFrame [[texture(0)]],
                                         texture2d<float, access::write> movieFrame [[texture(1)]],
                                         constant GraphMovieExportColorConversionUniforms &uniforms [[buffer(0)]],
                                         uint2 position [[thread_position_in_grid]])
{
    const float4 rendered = renderedFrame.read(position);
    float3 color = rendered.rgb;
    float alpha = 1.0;

    if (uniforms.preservesAlpha != 0)
    {
        // The frame holds premultiplied color; ProRes 4444 stores straight alpha.
        alpha = saturate(rendered.a);
        color = alpha > 0.0 ? color / alpha : float3(0.0);
    }

    color = max(uniforms.linearSRGBToMoviePrimaries * color, 0.0);

    if (uniforms.transfer == movieTransferSRGB)
    {
        color = sRGBEncode(color);
    }
    else
    {
        const float3 nits = color * uniforms.referenceWhiteNits;
        color = uniforms.transfer == movieTransferHybridLogGamma
            ? hybridLogGammaEncode(nits, uniforms.hybridLogGammaPeakNits)
            : perceptualQuantizerEncode(nits);
    }

    movieFrame.write(float4(color, alpha), position);
}
