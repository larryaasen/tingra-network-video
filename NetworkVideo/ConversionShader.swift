//
//  ConversionShader.swift
//  NetworkVideo
//
//  Created by Larry Aasen on 2026-12-17.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//

/// The Metal source of the conversion to the working format, compiled once
/// per converter from this fixed text, so the bundle carries no Metal library
/// to find at run time.
///
/// One compute kernel reads the staged planes and writes 8-bit BGRA coded as
/// BT.709 (PLUGINS.md, Decision 67):
///
/// - **YCbCr to R′G′B′** with the frame's matrix, from video range.
/// - **SDR** passes through. With BT.2020 primaries it is linearized with a
///   2.4 gamma, moved to BT.709 primaries, and re-coded.
/// - **PQ** is decoded to absolute light (SMPTE ST 2084) and **HLG** to display
///   light through BT.2100's reference OOTF for a 1,000-nit display. Both are
///   scaled so HDR reference white (203 nits, ITU-R BT.2408) lands on SDR white,
///   moved to BT.709 primaries, and tone-mapped on luminance: linear up to a
///   knee at 0.75, then an extended Reinhard curve that brings 1,000 nits to
///   SDR peak with no step in slope at the knee. Scaling the color by the luma
///   ratio keeps hue. The result is coded with a 2.4 gamma, BT.1886's.
/// - **Alpha** is read when the layout carries it and premultiplied, since a
///   32BGRA buffer is read downstream as premultiplied.
enum ConversionShader {
    /// The kernel's function name.
    static let functionName = "convertToWorkingFormat"

    /// The Metal source.
    static let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct ConversionParameters {
            uint family;
            uint hasAlpha;
            uint swapsRedAndBlue;
            uint transfer;
            uint convertsPrimaries;
            float lumaBlack;
            float lumaScale;
            float chromaCenter;
            float chromaScale;
            float redCoefficient;
            float blueCoefficient;
        };

        // BT.2020 to BT.709 primaries, in linear light (ITU-R BT.2087), column by column.
        constant float3x3 bt2020ToBT709 = float3x3(
            float3(1.6605, -0.1246, -0.0182),
            float3(-0.5876, 1.1329, -0.1006),
            float3(-0.0728, -0.0083, 1.1187));

        constant float referenceWhiteNits = 203.0;
        constant float hdrPeakNits = 1000.0;
        constant float toneMapKnee = 0.75;
        constant float sdrGamma = 2.4;

        float3 pqToNits(float3 coded) {
            const float m1 = 0.1593017578125;
            const float m2 = 78.84375;
            const float c1 = 0.8359375;
            const float c2 = 18.8515625;
            const float c3 = 18.6875;
            float3 p = pow(clamp(coded, 0.0, 1.0), 1.0 / m2);
            return 10000.0 * pow(max(p - c1, 0.0) / (c2 - c3 * p), 1.0 / m1);
        }

        float hlgToScene(float coded) {
            const float a = 0.17883277;
            const float b = 0.28466892;
            const float c = 0.55991073;
            float e = clamp(coded, 0.0, 1.0);
            return e <= 0.5 ? (e * e) / 3.0 : (exp((e - c) / a) + b) / 12.0;
        }

        float3 hlgToNits(float3 coded) {
            float3 scene = float3(hlgToScene(coded.r), hlgToScene(coded.g), hlgToScene(coded.b));
            float sceneLuma = dot(scene, float3(0.2627, 0.6780, 0.0593));
            return hdrPeakNits * pow(max(sceneLuma, 1.0e-6), 0.2) * scene;
        }

        float toneMapLuma(float luma) {
            if (luma <= toneMapKnee) {
                return luma;
            }
            float span = 1.0 - toneMapKnee;
            float s = (luma - toneMapKnee) / span;
            float w = (hdrPeakNits / referenceWhiteNits - toneMapKnee) / span;
            return toneMapKnee + span * min(s * (1.0 + s / (w * w)) / (1.0 + s), 1.0);
        }

        float3 toneMapped(float3 linear709) {
            float luma = dot(linear709, float3(0.2126, 0.7152, 0.0722));
            if (luma <= 0.0) {
                return clamp(linear709, 0.0, 1.0);
            }
            return clamp(linear709 * (toneMapLuma(luma) / luma), 0.0, 1.0);
        }

        float3 toWorkingRGB(float3 coded, constant ConversionParameters &parameters) {
            if (parameters.transfer == 0) {
                if (parameters.convertsPrimaries == 0) {
                    return clamp(coded, 0.0, 1.0);
                }
                float3 linear = bt2020ToBT709 * pow(clamp(coded, 0.0, 1.0), sdrGamma);
                return pow(clamp(linear, 0.0, 1.0), 1.0 / sdrGamma);
            }
            float3 nits = parameters.transfer == 1 ? pqToNits(coded) : hlgToNits(coded);
            float3 relative = nits / referenceWhiteNits;
            float3 linear709 = parameters.convertsPrimaries == 1 ? bt2020ToBT709 * relative : relative;
            return pow(toneMapped(linear709), 1.0 / sdrGamma);
        }

        float3 ycbcrToRGB(float y, float cb, float cr, constant ConversionParameters &parameters) {
            float luma = (y - parameters.lumaBlack) * parameters.lumaScale;
            float blueDifference = (cb - parameters.chromaCenter) * parameters.chromaScale;
            float redDifference = (cr - parameters.chromaCenter) * parameters.chromaScale;
            float kr = parameters.redCoefficient;
            float kb = parameters.blueCoefficient;
            float r = luma + (2.0 - 2.0 * kr) * redDifference;
            float b = luma + (2.0 - 2.0 * kb) * blueDifference;
            float g = (luma - kr * r - kb * b) / (1.0 - kr - kb);
            return float3(r, g, b);
        }

        kernel void convertToWorkingFormat(
            texture2d<float, access::read> plane0 [[texture(0)]],
            texture2d<float, access::read> plane1 [[texture(1)]],
            texture2d<float, access::read> alphaPlane [[texture(2)]],
            texture2d<float, access::write> output [[texture(3)]],
            constant ConversionParameters &parameters [[buffer(0)]],
            uint2 position [[thread_position_in_grid]])
        {
            if (position.x >= output.get_width() || position.y >= output.get_height()) {
                return;
            }
            float3 coded;
            float alpha = 1.0;
            if (parameters.family == 0) {
                float2 sample = plane0.read(position).rg;
                uint pairStart = position.x & ~1u;
                float cb = plane0.read(uint2(pairStart, position.y)).r;
                float cr = plane0.read(uint2(pairStart + 1, position.y)).r;
                coded = ycbcrToRGB(sample.g, cb, cr, parameters);
                if (parameters.hasAlpha == 1) {
                    alpha = alphaPlane.read(position).r;
                }
            } else if (parameters.family == 1) {
                float y = plane0.read(position).r;
                float2 chroma = plane1.read(uint2(position.x / 2, position.y)).rg;
                coded = ycbcrToRGB(y, chroma.r, chroma.g, parameters);
                if (parameters.hasAlpha == 1) {
                    alpha = alphaPlane.read(position).r;
                }
            } else {
                float4 pixel = plane0.read(position);
                coded = parameters.swapsRedAndBlue == 1 ? pixel.bgr : pixel.rgb;
                if (parameters.hasAlpha == 1) {
                    alpha = pixel.a;
                }
            }
            float3 rgb = toWorkingRGB(coded, parameters);
            output.write(float4(rgb * alpha, alpha), position);
        }
        """
}
