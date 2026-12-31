// GPL-3.0 · BiliPai 704 res/raw/thanos_vertex.glsl and thanos_fragment.glsl.
// SwiftUI samples a layer in reverse instead of emitting GL points. Group
// particles by velocity and trace each possible source through the sweep.
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

namespace BiliReply {
    inline float hash(float2 cell) {
        float3 v = fract(cell.xyx * float3(0.1031f, 0.1030f, 0.0973f));
        v += dot(v, v.yzx + 33.33f);
        return fract((v.x + v.y) * v.z);
    }

    // Integral of the 200 ms acceleration ramp used by the Android shader.
    inline float age(float x, float width, float time) {
        float start = 0.1f - 0.6f * saturate(x / width);
        float u = max(0.0f, start + time);
        float initial = max(0.0f, start);
        return min(1.1f, (u < 0.2f ? 2.5f * u * u : u - 0.1f) - 2.5f * initial * initial);
    }
    inline float2 displacement(float2 velocity, float t) {
        return velocity * t + float2(sign(velocity.x) * 3.3f * t, -32.5f * t * t);
    }
}

[[ stitchable ]] half4 biliReplyDissolve(float2 position, SwiftUI::Layer layer,
                                         float4 bounds, float progress, float spacing) {
    if (progress <= 0.0f || spacing <= 0.0f) return layer.sample(position);
    float2 p = position - bounds.xy;
    float2 size = max(bounds.zw, float2(1.0f));
    float time = progress * 2.4f;
    if (time >= 1.7f) return half4(0.0h);
    if (time + 0.1f < (p.x - 72.0f) / size.x * 0.6f) return layer.sample(position);

    half4 result = half4(0.0h);
    for (int i = 0; i < 8; ++i) {
        float angle = (float(i) + 0.25f) * 0.78539816f;
        float2 velocity = float2(cos(angle), sin(angle)) * (26.0f + 3.6f * float((i * 5) % 8));
        float t = BiliReply::age(p.x, size.x, time);
        float2 source = p - BiliReply::displacement(velocity, t);
        t = BiliReply::age(source.x, size.x, time);
        source = p - BiliReply::displacement(velocity, t);
        if (any(source < 0.0f) || any(source >= size)) continue;
        float2 cell = floor(source / spacing);
        if (int(BiliReply::hash(cell) * 8.0f) != i) continue;
        float lifetime = (0.7f + 0.8f * BiliReply::hash(cell + 19.0f)) / 1.15f;
        half alpha = half(saturate((lifetime - 1.2f * t) / 0.55f));
        if (alpha <= 0.0h) continue;
        half4 particle = layer.sample(source + bounds.xy) * alpha;
        result = particle + result * (1.0h - particle.a);
    }
    return result;
}
