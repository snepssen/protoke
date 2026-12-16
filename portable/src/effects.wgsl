struct Vertex {
    @location(0) rect: vec4f,
    @location(1) uv: vec4f,
    @location(2) color: vec4f,
    @location(3) effects: vec4f,
    @location(4) grading: vec4f,
    @location(5) light: vec4f,
    @location(6) tint: vec4f,
}
struct Fragment {
    @builtin(position) position: vec4f,
    @location(0) uv: vec2f,
    @location(1) local: vec2f,
    @location(2) @interpolate(flat) color: vec4f,
    @location(3) @interpolate(flat) effects: vec4f,
    @location(4) @interpolate(flat) grading: vec4f,
    @location(5) @interpolate(flat) light: vec4f,
    @location(6) @interpolate(flat) tint: vec4f,
}
@group(0) @binding(0) var image: texture_2d<f32>;
@group(0) @binding(1) var linear_sampler: sampler;
@group(1) @binding(0) var<uniform> globals: vec4f;

@vertex
fn quad(q: Vertex, @builtin(vertex_index) vertex_id: u32) -> Fragment {
    let local = vec2f(f32(vertex_id & 1u), f32(vertex_id >> 1u));
    let aspect = vec2f(globals.x, 1.0);
    let offset = (local - vec2f(0.5)) * q.rect.zw * aspect;
    let s = sin(q.effects.x);
    let c = cos(q.effects.x);
    let delta = vec2f(c * offset.x - s * offset.y, s * offset.x + c * offset.y) / aspect;
    let p = q.rect.xy + 0.5 * q.rect.zw + delta;
    return Fragment(vec4f(2.0 * p.x - 1.0, 1.0 - 2.0 * p.y, 0.0, 1.0),
                    q.uv.xy + local * q.uv.zw, local, q.color, q.effects, q.grading, q.light, q.tint);
}

@fragment
fn paint(f: Fragment) -> @location(0) vec4f {
    var rgb = f.color.rgb;
    var alpha = f.color.a;
    if globals.z == 1.0 {
        let coverage = textureSampleLevel(image, linear_sampler, f.uv, 0.0).r;
        alpha *= coverage;
        rgb = mix(rgb, vec3f(1.0), clamp(0.3 * f.effects.y * coverage, 0.0, 0.55));
    } else if globals.z == 0.0 {
        let uv = f.uv + vec2f(sin(f.local.y * 19.0 + 3.0 * globals.y),
                              cos(f.local.x * 17.0 + 2.0 * globals.y)) * f.effects.z * 0.01;
        var px = textureSampleLevel(image, linear_sampler, uv, 0.0);
        if f.effects.w > 0.0 {
            let d = f.effects.w / vec2f(textureDimensions(image));
            px = 0.4 * px + 0.15 * (
                textureSampleLevel(image, linear_sampler, uv + vec2f(d.x, 0.0), 0.0) +
                textureSampleLevel(image, linear_sampler, uv - vec2f(d.x, 0.0), 0.0) +
                textureSampleLevel(image, linear_sampler, uv + vec2f(0.0, d.y), 0.0) +
                textureSampleLevel(image, linear_sampler, uv - vec2f(0.0, d.y), 0.0));
        }
        rgb *= px.rgb;
        alpha *= px.a;
        if any(f.grading != vec4f(0.0)) {
            let luma = dot(rgb, vec3f(0.2126, 0.7152, 0.0722));
            rgb = mix(vec3f(luma), rgb, 1.0 + f.grading.z);
            if f.grading.w != 0.0 {
                let axis = normalize(vec3f(1.0));
                let cs = cos(f.grading.w);
                let sn = sin(f.grading.w);
                rgb = rgb * cs + cross(axis, rgb) * sn + axis * dot(axis, rgb) * (1.0 - cs);
            }
            rgb = ((rgb - vec3f(0.5)) * (1.0 + f.grading.y) + vec3f(0.5)) * exp2(f.grading.x);
        }
        if any(f.light.xyz != vec3f(0.0)) {
            let p = f.position.xy / vec2f(globals.w, globals.w / globals.x);
            let edge = min(min(p.x, 1.0 - p.x), min(p.y, 1.0 - p.y));
            let falloff = exp(-24.0 * max(0.0, edge));
            let spread = (0.32 + 0.68 * (1.0 - p.y)) * (0.36 + 0.64 * falloff);
            rgb *= 1.0 - f.light.y * smoothstep(0.20, 0.74, distance(p, vec2f(0.5)));
            rgb = mix(rgb, f.tint.rgb, clamp(f.light.x * spread + f.light.z * falloff, 0.0, 0.54));
        }
    } else if globals.z == 3.0 {
        alpha *= 1.0 - smoothstep(0.16, 0.5, distance(f.local, vec2f(0.5)));
    }
    let edge = min(min(f.local.x, 1.0 - f.local.x), min(f.local.y, 1.0 - f.local.y));
    rgb += vec3f(clamp(f.effects.y * 0.12 * exp(-20.0 * edge), 0.0, 0.3));
    return clamp(vec4f(rgb, alpha), vec4f(0.0), vec4f(1.0));
}
