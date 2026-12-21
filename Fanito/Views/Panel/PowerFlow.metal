#include <metal_stdlib>
using namespace metal;

// 与 PowerFlowFrame.Mark 对齐。折线共用一段点表，每条拖尾只混合一次，接缝不会比两侧更亮。
struct Mark {
    float4 color;
    float4 bounds;
    uint start;
    uint count;
    float radius;
    float border;
};

struct Vertex {
    float4 position [[position]];
    float2 point;
    uint index [[flat]];
};

vertex Vertex powerVertex(uint vertexID [[vertex_id]], uint index [[instance_id]],
                          constant float4 &viewport [[buffer(0)]], device const Mark *marks [[buffer(1)]]) {
    float2 corner = float2(vertexID & 1, vertexID >> 1);
    float4 box = marks[index].bounds;
    float2 p = mix(box.xy - viewport.w, box.zw + viewport.w, corner);
    float2 uv = (p - float2(0, viewport.z)) / viewport.xy;
    return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), p, index };
}

fragment half4 powerFragment(Vertex in [[stage_in]], device const Mark *marks [[buffer(1)]],
                             device const float2 *points [[buffer(2)]]) {
    Mark m = marks[in.index];
    float pixel = dfdx(in.point.x);
    float coverage;
    if (m.count > 0) {
        float2 a = points[m.start];
        float nearest = INFINITY;
        for (uint i = 1; i < m.count; ++i) {
            float2 b = points[m.start + i];
            float2 v = b - a;
            float2 w = in.point - a;
            float2 delta = w - v * saturate(dot(w, v) / max(dot(v, v), 1e-8f));
            nearest = min(nearest, dot(delta, delta));
            a = b;
        }
        // 线常比一个像素还细，覆盖率要同时考虑两侧边缘。
        float distance = sqrt(nearest);
        coverage = saturate((m.radius - distance) / pixel + 0.5f)
                 - saturate((-m.radius - distance) / pixel + 0.5f);
    } else {
        float2 delta = abs(in.point - (m.bounds.xy + m.bounds.zw) * 0.5f);
        if (m.border < 0) {
            float t = length(delta) / m.radius;
            coverage = t < 0.35f ? 1 - t * (0.55f / 0.35f) : saturate((1 - t) * (0.45f / 0.65f));
        } else {
            float2 q = delta - (m.bounds.zw - m.bounds.xy) * 0.5f + m.radius;
            float d = length(max(q, 0.0f)) + min(max(q.x, q.y), 0.0f) - m.radius;
            if (m.border > 0) d = abs(d) - m.border * 0.5f;
            coverage = saturate(0.5f - d / pixel);
        }
    }
    half alpha = half(m.color.a * coverage);
    return half4(half3(m.color.rgb) * alpha, alpha);
}
