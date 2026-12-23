extension MetalCompositor {
    static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Quad { float4 rect; float4 uv; float4 color; float4 effects; float4 grading; float4 light; float4 tint; };
    struct Fragment { float4 position [[position]]; float2 uv; float2 local; float4 slot [[flat]]; float4 color; float4 effects; float4 grading; float4 light; float4 tint; };
    vertex Fragment makeQuad(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                             constant Quad *quads [[buffer(0)]], constant float4 &globals [[buffer(1)]]) {
        Quad q = quads[instance];
        float2 local = float2(vertexID & 1, vertexID >> 1);
        float2 delta = (local - 0.5) * q.rect.zw * float2(globals.x, 1);
        float s = sin(q.effects.x), c = cos(q.effects.x);
        delta = float2(c * delta.x - s * delta.y, s * delta.x + c * delta.y) / float2(globals.x, 1);
        float2 position = q.rect.xy + 0.5 * q.rect.zw + delta;
        return {float4(2 * position.x - 1, 1 - 2 * position.y, 0, 1),
                q.uv.xy + local * q.uv.zw, local, q.uv, q.color, q.effects, q.grading, q.light, q.tint};
    }
    fragment float4 paintQuad(Fragment f [[stage_in]], texture2d<float> image [[texture(0)]],
                              constant float4 &globals [[buffer(1)]]) {
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 color = f.color;
        if (globals.z == 1) {
            // A fractional subtitle translation can sample stale coverage just
            // outside the glyph. Clamp to this mask's texel centres, even
            // when the atlas has grown since the previous frame.
            float2 halfPixel = 0.5 / float2(image.get_width(), image.get_height());
            float2 lo = f.slot.xy + halfPixel;
            float2 hi = max(lo, f.slot.xy + f.slot.zw - halfPixel);
            float coverage = image.sample(linearSampler, clamp(f.uv, lo, hi)).r;
            color.a *= coverage;
            color.rgb = mix(color.rgb, float3(1), clamp(0.3 * f.effects.y * coverage, 0.0, 0.55));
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
            if (any(f.grading != float4(0))) {
                float3 rgb = color.rgb;
                float luma = dot(rgb, float3(.2126, .7152, .0722));
                rgb = mix(float3(luma), rgb, 1 + f.grading.z);
                if (f.grading.w != 0) {
                    const float3 axis = normalize(float3(1, 1, 1));
                    float cs = cos(f.grading.w), sn = sin(f.grading.w);
                    rgb = rgb * cs + cross(axis, rgb) * sn + axis * dot(axis, rgb) * (1 - cs);
                }
                color.rgb = ((rgb - .5) * (1 + f.grading.y) + .5) * exp2(f.grading.x);
            }
            if (any(f.light.xyz != float3(0))) {
                float2 p = (f.position.xy / float2(globals.w, globals.w / globals.x));
                float edge = min(min(p.x, 1 - p.x), min(p.y, 1 - p.y));
                float falloff = exp(-24 * max(0.0, edge));
                float spread = (0.32 + 0.68 * (1 - p.y)) * (0.36 + 0.64 * falloff);
                color.rgb *= 1 - f.light.y * smoothstep(.20, .74, distance(p, float2(.5)));
                color.rgb = mix(color.rgb, f.tint.rgb, clamp(f.light.x * spread + f.light.z * falloff, 0.0, .54));
            }
        } else if (globals.z == 3) {
            color.a *= 1 - smoothstep(.16, .5, distance(f.local, float2(.5)));
        }
        float edge = min(min(f.local.x, 1 - f.local.x), min(f.local.y, 1 - f.local.y));
        color.rgb += clamp(f.effects.y * 0.12 * exp(-20 * edge), 0.0, 0.3);
        return clamp(color, 0.0, 1.0);
    }
    """
}
