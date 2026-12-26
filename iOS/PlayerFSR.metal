/*
 * AMD FidelityFX Super Resolution 1.0 (v1.20210629), RGB EASU and RCAS.
 * Ported from BiliPai feature/anime4k/gl/Fsr1Shaders.kt.
 * AMD GPUOpen FidelityFX-FSR, commit a21ffb8f6c13233ba336352bdff293894c706575
 * agyild/FSR.glsl (mpv RGB/LUMA implementation)
 *
 * Copyright (c) 2021 Advanced Micro Devices, Inc. All rights reserved.
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */
#include <metal_stdlib>
using namespace metal;

// Both stages operate on the same display-referred, nonlinear RGB values.
// Use non-sRGB texture views so no transfer function is applied between passes.
static inline float paiFsrLuma(float3 color) {
    return color.b * 0.5f + color.r * 0.5f + color.g;
}

static inline float paiFsrApproxRcp(float value) {
    return as_type<float>(0x7ef07ebbu - as_type<uint>(value));
}

static inline float paiFsrApproxRsqrt(float value) {
    return as_type<float>(0x5f347d74u - (as_type<uint>(value) >> 1u));
}

static inline float paiFsrSafeRcp(float value) {
    float magnitude = max(abs(value), 1.0e-6f);
    return (value < 0.0f ? -1.0f : 1.0f) / magnitude;
}

static inline float3 paiFsrRead(texture2d<float, access::read> image,
                                int2 pixel, int2 last) {
    // Clamp in signed coordinates before converting to a Metal read address.
    return image.read(uint2(clamp(pixel, int2(0), last))).rgb;
}

static inline void paiEasuSet(thread float2 &direction, thread float &edgeLength,
                              float weight, float a, float b, float c, float d, float e) {
    float lengthX = paiFsrApproxRcp(max(abs(d - c), abs(c - b)));
    float directionX = d - b;
    lengthX = clamp(abs(directionX) * lengthX, 0.0f, 1.0f);
    lengthX *= lengthX;

    float lengthY = paiFsrApproxRcp(max(abs(e - c), abs(c - a)));
    float directionY = e - a;
    lengthY = clamp(abs(directionY) * lengthY, 0.0f, 1.0f);
    lengthY *= lengthY;

    direction += float2(directionX, directionY) * weight;
    edgeLength += (lengthX + lengthY) * weight;
}

static inline void paiEasuTap(thread float3 &accumulatedColor, thread float &accumulatedWeight,
                              float2 offset, float2 direction, float2 edgeLength,
                              float negativeLobe, float clippingPoint, float3 color) {
    float2 rotated;
    rotated.x = offset.x * direction.x + offset.y * direction.y;
    rotated.y = offset.x * -direction.y + offset.y * direction.x;
    rotated *= edgeLength;
    float distanceSquared = min(dot(rotated, rotated), clippingPoint);
    float base = (2.0f / 5.0f) * distanceSquared - 1.0f;
    float window = negativeLobe * distanceSquared - 1.0f;
    base *= base;
    window *= window;
    base = (25.0f / 16.0f) * base - (25.0f / 16.0f - 1.0f);
    float weight = base * window;
    accumulatedColor += color * weight;
    accumulatedWeight += weight;
}

kernel void paiFSREasu(texture2d<float, access::read> image [[texture(0)]],
                       texture2d<float, access::write> output [[texture(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    uint2 outputSize(output.get_width(), output.get_height());
    if (any(gid >= outputSize)) return;
    uint2 inputSize(image.get_width(), image.get_height());
    float2 uv = (float2(gid) + 0.5f) / float2(outputSize);
    float2 position = uv * float2(inputSize) - 0.5f;
    float2 basePixel = floor(position);
    float2 sub = position - basePixel;
    int2 p = int2(basePixel);
    int2 last = int2(inputSize) - int2(1);

    // The source GLES shader samples these twelve texels at their centers.
    //                   b  c
    //                e  f  g  h
    //                i  j  k  l
    //                   n  o
    float3 b = paiFsrRead(image, p + int2( 0, -1), last);
    float3 c = paiFsrRead(image, p + int2( 1, -1), last);
    float3 e = paiFsrRead(image, p + int2(-1,  0), last);
    float3 f = paiFsrRead(image, p,                 last);
    float3 g = paiFsrRead(image, p + int2( 1,  0), last);
    float3 h = paiFsrRead(image, p + int2( 2,  0), last);
    float3 i = paiFsrRead(image, p + int2(-1,  1), last);
    float3 j = paiFsrRead(image, p + int2( 0,  1), last);
    float3 k = paiFsrRead(image, p + int2( 1,  1), last);
    float3 l = paiFsrRead(image, p + int2( 2,  1), last);
    float3 n = paiFsrRead(image, p + int2( 0,  2), last);
    float3 o = paiFsrRead(image, p + int2( 1,  2), last);

    float bL = paiFsrLuma(b), cL = paiFsrLuma(c);
    float eL = paiFsrLuma(e), fL = paiFsrLuma(f), gL = paiFsrLuma(g), hL = paiFsrLuma(h);
    float iL = paiFsrLuma(i), jL = paiFsrLuma(j), kL = paiFsrLuma(k), lL = paiFsrLuma(l);
    float nL = paiFsrLuma(n), oL = paiFsrLuma(o);

    float2 direction(0.0f);
    float edgeLength = 0.0f;
    paiEasuSet(direction, edgeLength, (1.0f - sub.x) * (1.0f - sub.y), bL, eL, fL, gL, jL);
    paiEasuSet(direction, edgeLength, sub.x * (1.0f - sub.y), cL, fL, gL, hL, kL);
    paiEasuSet(direction, edgeLength, (1.0f - sub.x) * sub.y, fL, iL, jL, kL, nL);
    paiEasuSet(direction, edgeLength, sub.x * sub.y, gL, jL, kL, lL, oL);

    float directionSquared = dot(direction, direction);
    bool isFlat = directionSquared < (1.0f / 32768.0f);
    float inverseLength = isFlat ? 1.0f : paiFsrApproxRsqrt(directionSquared);
    direction.x = isFlat ? 1.0f : direction.x;
    direction *= inverseLength;
    edgeLength *= 0.5f;
    edgeLength *= edgeLength;
    float stretch = dot(direction, direction) * paiFsrApproxRcp(max(abs(direction.x), abs(direction.y)));
    float2 anisotropicLength(1.0f + (stretch - 1.0f) * edgeLength,
                             1.0f - 0.5f * edgeLength);
    float negativeLobe = 0.5f + ((1.0f / 4.0f - 0.04f) - 0.5f) * edgeLength;
    float clippingPoint = paiFsrApproxRcp(negativeLobe);

    float3 sum(0.0f);
    float weight = 0.0f;
    paiEasuTap(sum, weight, float2( 0.0f, -1.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, b);
    paiEasuTap(sum, weight, float2( 1.0f, -1.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, c);
    paiEasuTap(sum, weight, float2(-1.0f,  1.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, i);
    paiEasuTap(sum, weight, float2( 0.0f,  1.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, j);
    paiEasuTap(sum, weight, float2( 0.0f,  0.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, f);
    paiEasuTap(sum, weight, float2(-1.0f,  0.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, e);
    paiEasuTap(sum, weight, float2( 1.0f,  1.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, k);
    paiEasuTap(sum, weight, float2( 2.0f,  1.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, l);
    paiEasuTap(sum, weight, float2( 2.0f,  0.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, h);
    paiEasuTap(sum, weight, float2( 1.0f,  0.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, g);
    paiEasuTap(sum, weight, float2( 1.0f,  2.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, o);
    paiEasuTap(sum, weight, float2( 0.0f,  2.0f) - sub, direction, anisotropicLength, negativeLobe, clippingPoint, n);

    float3 minimum = min(min(f, g), min(j, k));
    float3 maximum = max(max(f, g), max(j, k));
    float3 result = clamp(sum / weight, minimum, maximum);
    output.write(float4(clamp(result, float3(0.0f), float3(1.0f)), 1.0f), gid);
}

kernel void paiFSRRcas(texture2d<float, access::sample> image [[texture(0)]],
                       texture2d<float, access::write> output [[texture(1)]],
                       constant float &sharpnessStops [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    uint2 outputSize(output.get_width(), output.get_height());
    if (any(gid >= outputSize)) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(outputSize);
    float2 stepUV = 1.0f / float2(image.get_width(), image.get_height());
    float2 dx(stepUV.x, 0.0f);
    float2 dy(0.0f, stepUV.y);
    float3 b = image.sample(linearClamp, uv - dy, level(0.0f)).rgb;
    float3 d = image.sample(linearClamp, uv - dx, level(0.0f)).rgb;
    float3 e = image.sample(linearClamp, uv,      level(0.0f)).rgb;
    float3 f = image.sample(linearClamp, uv + dx, level(0.0f)).rgb;
    float3 h = image.sample(linearClamp, uv + dy, level(0.0f)).rgb;

    float bL = paiFsrLuma(b), dL = paiFsrLuma(d), eL = paiFsrLuma(e);
    float fL = paiFsrLuma(f), hL = paiFsrLuma(h);
    float noise = 0.25f * (bL + dL + fL + hL) - eL;
    float lumaMaximum = max(max(max(bL, dL), max(eL, fL)), hL);
    float lumaMinimum = min(min(min(bL, dL), min(eL, fL)), hL);
    noise = clamp(abs(noise) * paiFsrSafeRcp(lumaMaximum - lumaMinimum), 0.0f, 1.0f);
    noise = -0.5f * noise + 1.0f;

    float3 ringMinimum = min(min(b, d), min(f, h));
    float3 ringMaximum = max(max(b, d), max(f, h));
    float3 hitMinimum = min(ringMinimum, e) * float3(
        paiFsrSafeRcp(4.0f * ringMaximum.r),
        paiFsrSafeRcp(4.0f * ringMaximum.g),
        paiFsrSafeRcp(4.0f * ringMaximum.b));
    float3 hitMaximum = (float3(1.0f) - max(ringMaximum, e)) * float3(
        paiFsrSafeRcp(4.0f * ringMinimum.r - 4.0f),
        paiFsrSafeRcp(4.0f * ringMinimum.g - 4.0f),
        paiFsrSafeRcp(4.0f * ringMinimum.b - 4.0f));
    // A single lobe constrained by all three channels keeps hue stable.
    float3 channelLobe = max(-hitMinimum, hitMaximum);
    float lobe = max(-(0.25f - 1.0f / 16.0f),
                     min(max(channelLobe.r, max(channelLobe.g, channelLobe.b)), 0.0f));
    lobe *= exp2(-clamp(sharpnessStops, 0.0f, 2.0f));
    lobe *= noise;
    float reciprocal = paiFsrSafeRcp(4.0f * lobe + 1.0f);
    float3 result = (lobe * (b + d + f + h) + e) * reciprocal;
    output.write(float4(clamp(result, float3(0.0f), float3(1.0f)), 1.0f), gid);
}

// Anime4K's final MAIN can differ from the display size. Feature alpha is
// not video transparency, and signed intermediate values end at this pass.
kernel void paiEnhancementDisplay(texture2d<float, access::sample> image [[texture(0)]],
                                  texture2d<float, access::write> output [[texture(1)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    uint2 outputSize(output.get_width(), output.get_height());
    if (any(gid >= outputSize)) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(outputSize);
    float3 rgb = image.sample(linearClamp, uv, level(0.0f)).rgb;
    output.write(float4(clamp(rgb, float3(0.0f), float3(1.0f)), 1.0f), gid);
}
