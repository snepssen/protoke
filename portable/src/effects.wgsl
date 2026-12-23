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
    @location(7) @interpolate(flat) slot: vec4f,
}
@group(0) @binding(0) var image: texture_2d<f32>;
@group(0) @binding(1) var linear_sampler: sampler;
// globals: aspect ratio, seconds, source mode. area: where the composition is
// in the target, as origin and size in pixels.
struct Layer { globals: vec4f, area: vec4f }
@group(1) @binding(0) var<uniform> layer: Layer;

@vertex
fn quad(q: Vertex, @builtin(vertex_index) vertex_id: u32) -> Fragment {
    let local = vec2f(f32(vertex_id & 1u), f32(vertex_id >> 1u));
    let aspect = vec2f(layer.globals.x, 1.0);
    let offset = (local - vec2f(0.5)) * q.rect.zw * aspect;
    let s = sin(q.effects.x);
    let c = cos(q.effects.x);
    let delta = vec2f(c * offset.x - s * offset.y, s * offset.x + c * offset.y) / aspect;
    let p = q.rect.xy + 0.5 * q.rect.zw + delta;
    return Fragment(vec4f(2.0 * p.x - 1.0, 1.0 - 2.0 * p.y, 0.0, 1.0),
                    q.uv.xy + local * q.uv.zw, local, q.color, q.effects, q.grading, q.light, q.tint, q.uv);
}

@fragment
fn paint(f: Fragment) -> @location(0) vec4f {
    var rgb = f.color.rgb;
    var alpha = f.color.a;
    if layer.globals.z == 1.0 {
        // A glyph moved by part of a pixel must not sample its neighbour in the
        // atlas: stay on the texel centres of its own slot.
        let half_pixel = 0.5 / vec2f(textureDimensions(image));
        let lo = f.slot.xy + half_pixel;
        let hi = max(lo, f.slot.xy + f.slot.zw - half_pixel);
        let coverage = textureSampleLevel(image, linear_sampler, clamp(f.uv, lo, hi), 0.0).r;
        alpha *= coverage;
        rgb = mix(rgb, vec3f(1.0), clamp(0.3 * f.effects.y * coverage, 0.0, 0.55));
    } else if layer.globals.z == 0.0 {
        let uv = f.uv + vec2f(sin(f.local.y * 19.0 + 3.0 * layer.globals.y),
                              cos(f.local.x * 17.0 + 2.0 * layer.globals.y)) * f.effects.z * 0.01;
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
            let p = (f.position.xy - layer.area.xy) / layer.area.zw;
            let edge = min(min(p.x, 1.0 - p.x), min(p.y, 1.0 - p.y));
            let falloff = exp(-24.0 * max(0.0, edge));
            let spread = (0.32 + 0.68 * (1.0 - p.y)) * (0.36 + 0.64 * falloff);
            rgb *= 1.0 - f.light.y * smoothstep(0.20, 0.74, distance(p, vec2f(0.5)));
            rgb = mix(rgb, f.tint.rgb, clamp(f.light.x * spread + f.light.z * falloff, 0.0, 0.54));
        }
    } else if layer.globals.z == 3.0 {
        alpha *= 1.0 - smoothstep(0.16, 0.5, distance(f.local, vec2f(0.5)));
    }
    let edge = min(min(f.local.x, 1.0 - f.local.x), min(f.local.y, 1.0 - f.local.y));
    rgb += vec3f(clamp(f.effects.y * 0.12 * exp(-20.0 * edge), 0.0, 0.3));
    return clamp(vec4f(rgb, alpha), vec4f(0.0), vec4f(1.0));
}

// The curved visor. VisorShader.swift is the reference: change both together.
const GLOW_STRENGTH = 0.68;
const GLOW_FALLOFF = 3.8;
struct Visor {
    rotation: vec4f, bounds: vec4f, appearance: vec4f, channels: vec4f,
    grid: vec4u, surface: vec4f, shape: vec4f,
}
@group(2) @binding(0) var<uniform> visor: Visor;
@group(2) @binding(1) var<storage, read> cover: array<u32>;

fn visor_inverse(point: vec3f, a: vec3f) -> vec3f {
    var p = point;
    var c = cos(a.z);
    var s = sin(a.z);
    p = vec3f(c * p.x + s * p.y, -s * p.x + c * p.y, p.z);
    c = cos(a.y);
    s = sin(a.y);
    p = vec3f(p.x, c * p.y + s * p.z, -s * p.y + c * p.z);
    c = cos(a.x);
    s = sin(a.x);
    return vec3f(c * p.x - s * p.z, p.y, s * p.x + c * p.z);
}

fn visor_cell(q: vec2i, offset: u32) -> f32 {
    if any(q < vec2i(0)) || any(q >= vec2i(visor.grid.xy)) { return 0.0; }
    let cell = u32(q.y) * visor.grid.x + u32(q.x);
    let at = offset + cell / 4u;
    let byte = cover[at / 4u] >> (8u * (at & 3u));
    let level = (byte >> (2u * (cell & 3u))) & 3u;
    if level == 0u { return 0.0; }
    return select(visor.channels.x, visor.channels.y, level == 2u);
}

fn visor_led(q: vec2i) -> f32 {
    return mix(visor_cell(q, visor.grid.z), visor_cell(q, visor.grid.w), visor.rotation.w);
}

@fragment
fn paint_visor(f: Fragment) -> @location(0) vec4f {
    let pixel = (f.local * 2.0 - 1.0) * 1.36;
    let angle = visor.rotation.xyz;
    let camera = 4.7;
    let eye = visor_inverse(vec3f(0.0, 0.0, camera), angle);
    let ray = visor_inverse(vec3f(pixel / camera, -1.0), angle);
    // Derivatives need every pixel to get here, so a miss is remembered and
    // returned after them instead of at once.
    var miss = false;
    var hit: vec3f;
    var n: vec3f;
    var panel: vec2f;
    if visor.shape.w > 0.0 {
        // A convex sloped muzzle. The first intersection and outward normal
        // establish occlusion even when the surface has no colour.
        let bend = visor.shape.yz;
        let a = dot(bend, ray.xy * ray.xy);
        let b = ray.z + visor.shape.x * ray.y + 2.0 * dot(bend, eye.xy * ray.xy);
        let c = eye.z - visor.surface.z + visor.shape.x * eye.y + dot(bend, eye.xy * eye.xy);
        let determinant = b * b - 4.0 * a * c;
        let root = -b + sqrt(max(determinant, 0.0));
        let t = 2.0 * c / max(root, 0.0001);
        miss = determinant < 0.0 || root < 0.0001 || t <= 0.0;
        hit = eye + ray * t;
        let width = visor.surface.x * (1.0 - visor.surface.w * clamp(hit.y / visor.surface.y, 0.0, 1.0));
        let edge = abs(hit.xy / vec2f(width, visor.surface.y));
        // Rounded, tapered shoulder contour around the panel.
        miss = miss || dot(edge * edge, edge * edge) > 1.0;
        n = normalize(vec3f(2.0 * bend * hit.xy + vec2f(0.0, visor.shape.x), 1.0));
        // The LED coordinates are the flat grid's in the neutral view. Under
        // motion each LED keeps this same place on the surface.
        panel = hit.xy * camera / (camera - hit.z);
    } else {
        // Frozen E25 track assets keep their original interpretation.
        let axes = vec3f(1.0, mix(0.67, 0.80, visor.appearance.w), mix(0.40, 0.81, visor.appearance.z));
        let o = eye / axes;
        let d = ray / axes;
        let qa = dot(d, d);
        let qb = dot(o, d);
        let determinant = qb * qb - qa * (dot(o, o) - 1.0);
        miss = determinant < 0.0;
        hit = eye + ray * ((-qb - sqrt(max(determinant, 0.0))) / qa);
        n = normalize(hit / (axes * axes));
        panel = vec2f(atan2(hit.x, hit.z / axes.z) * 1.08, asin(clamp(hit.y / axes.y, -1.0, 1.0)) * 1.28);
    }
    let grid = (panel - visor.bounds.xy) / (visor.bounds.zw - visor.bounds.xy) * vec2f(visor.grid.xy);
    let spread = fwidth(grid);
    let facing = dot(n, normalize(eye - hit));
    if miss || facing <= 0.0 { return vec4f(0.0); }
    let rim = pow(1.0 - min(facing, 1.0), 3.0);
    let sheen = normalize(vec3f(-0.25, -0.60, 0.88));
    let reflection = pow(max(0.0, dot(n, sheen)), 16.0) * visor.appearance.y;
    let shell = vec3f(0.014, 0.028, 0.044) + vec3f(0.032, 0.067, 0.098) * rim + vec3f(0.15, 0.26, 0.34) * reflection;
    let shell_alpha = visor.appearance.x * (0.88 + 0.12 * rim) * smoothstep(0.0, 0.09, facing);
    var core = 0.0;
    var halo = 0.0;
    var shape = 0.0;
    if (visor.shape.w > 0.0 || hit.z > 0.0) && all(grid > vec2f(-1.0)) && all(grid < vec2f(visor.grid.xy) + 1.0) {
        let cell = vec2i(floor(grid));
        let g = fract(grid) - 0.5;
        let aa = clamp(max(spread.x, spread.y) * 0.57, 0.018, 0.27);
        let q = abs(g) - 0.27;
        let rounded = length(max(q, vec2f(0.0))) - 0.075 + min(max(q.x, q.y), 0.0);
        let level = visor_led(cell);
        // Only a lit LED occludes the halo; unlit cells stay glowing.
        if level > 0.0 { shape = 1.0 - smoothstep(-aa, aa, rounded); }
        core = shape * level;
        if visor.channels.w > 0.0 {
            // The flat face's glow: a Gaussian falloff from each lit LED's
            // rounded edge, merged so that neighbours fill the gaps.
            var merged = 0.0;
            for (var j = -2; j <= 2; j++) {
                for (var i = -2; i <= 2; i++) {
                    let near = visor_led(cell + vec2i(i, j));
                    if near <= 0.0 { continue; }
                    let away = abs(g - vec2f(f32(i), f32(j))) - 0.27;
                    let outside = max(0.0, length(max(away, vec2f(0.0))) - 0.075);
                    merged += near * exp(-outside * outside * GLOW_FALLOFF);
                }
            }
            halo = GLOW_STRENGTH * (1.0 - exp(-merged));
        }
    }
    core *= 0.72 + 0.28 * facing;
    // The halo surrounds the LED, never shows through it.
    halo *= (0.68 + 0.32 * facing) * (1.0 - shape);
    var led = mix(f.color.rgb, f.color.brg, max(0.0, visor.channels.z));
    led = mix(led, f.color.gbr, max(0.0, -visor.channels.z));
    let intensity = clamp(core + halo, 0.0, 1.0);
    let alpha = intensity + (1.0 - intensity) * shell_alpha;
    return vec4f((led * (core + halo) + shell * shell_alpha * (1.0 - intensity)) / max(0.001, alpha), alpha);
}
