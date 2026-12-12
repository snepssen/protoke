extension MetalCompositor {
    static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Quad { float4 rect; float4 uv; float4 color; float4 effects; };
    struct Fragment { float4 position [[position]]; float2 uv; float2 local; float4 color; float4 effects; };
    vertex Fragment makeQuad(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                             constant Quad *quads [[buffer(0)]], constant float4 &globals [[buffer(1)]]) {
        Quad q = quads[instance];
        float2 local = float2(vertexID & 1, vertexID >> 1);
        float2 delta = (local - 0.5) * q.rect.zw * float2(globals.x, 1);
        float s = sin(q.effects.x), c = cos(q.effects.x);
        delta = float2(c * delta.x - s * delta.y, s * delta.x + c * delta.y) / float2(globals.x, 1);
        float2 position = q.rect.xy + 0.5 * q.rect.zw + delta;
        return {float4(2 * position.x - 1, 1 - 2 * position.y, 0, 1),
                q.uv.xy + local * q.uv.zw, local, q.color, q.effects};
    }
    fragment float4 paintQuad(Fragment f [[stage_in]], texture2d<float> image [[texture(0)]],
                              constant float4 &globals [[buffer(1)]]) {
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 color = f.color;
        if (globals.z == 1) {
            color.a *= image.sample(linearSampler, f.uv).r;
        } else if (globals.z == 0) {
            float2 uv = f.uv + float2(sin(f.local.y * 19 + 3 * globals.y),
                                       cos(f.local.x * 17 + 2 * globals.y)) * f.effects.z * 0.01;
            float4 sample = image.sample(linearSampler, uv);
            if (f.effects.w > 0) {
                float2 d = f.effects.w / float2(image.get_width(), image.get_height());
                sample = 0.4 * sample + 0.15 * (image.sample(linearSampler, uv + float2(d.x, 0))
                       + image.sample(linearSampler, uv - float2(d.x, 0))
                       + image.sample(linearSampler, uv + float2(0, d.y))
                       + image.sample(linearSampler, uv - float2(0, d.y)));
            }
            color *= sample;
        }
        float edge = min(min(f.local.x, 1 - f.local.x), min(f.local.y, 1 - f.local.y));
        color.rgb += clamp(f.effects.y * 0.12 * exp(-20 * edge), 0.0, 0.3);
        return clamp(color, 0.0, 1.0);
    }
    """
}
