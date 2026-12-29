/*{
 "about": "Light spilling from what is brighter than white, in five sizes.",
 "params": {"amount": 0.35, "threshold": 0.75, "knee": 0.35, "radius": 0.7, "warmth": 0},
 "passes": [{"out": "d1", "scale": 0.5}, {"out": "d2", "scale": 0.25, "in": ["d1"]}, {"out": "d3", "scale": 0.125, "in": ["d2"]}, {"out": "d4", "scale": 0.0625, "in": ["d3"]}, {"out": "d5", "scale": 0.03125, "in": ["d4"]}, {"out": "u4", "scale": 0.0625, "in": ["d5", "d4"]}, {"out": "u3", "scale": 0.125, "in": ["u4", "d3"]}, {"out": "u2", "scale": 0.25, "in": ["u3", "d2"]}, {"out": "u1", "scale": 0.5, "in": ["u2", "d1"]}, {"in": ["u1"]}]}*/
// Light spilling from what is brighter than the picture's white, in five sizes added up.
fn bright(v: vec3f) -> vec3f { let m = max(v.r, max(v.g, v.b)); let soft = clamp(m - P.threshold + P.knee, 0.0, 2.0 * P.knee); return v * max(soft * soft / (4.0 * P.knee), m - P.threshold) / max(m, 1e-4); }
// Thirteen reads in five overlapping boxes keep small moving lights from flickering.
fn down(t: texture_2d<f32>, uv: vec2f, first: bool) -> vec4f {
    let d = 1.0 / vec2f(textureDimensions(t)); var sum = vec3f(0.0); var total = 0.0;
    for (var j = -1; j <= 1; j++) { for (var i = -1; i <= 1; i++) {
        var v = tex(t, uv + vec2f(f32(i), f32(j)) * 2.0 * d).rgb; let w = 0.125 / f32((1 + abs(i)) * (1 + abs(j)));
        if first { v = bright(v); let k = w / (1.0 + luma(v)); sum += v * k; total += k; } else { sum += v * w; total += w; } } }
    for (var j = 0; j <= 1; j++) { for (var i = 0; i <= 1; i++) {
        var v = tex(t, uv + (vec2f(f32(i), f32(j)) * 2.0 - 1.0) * d).rgb; let w = 0.125;
        if first { v = bright(v); let k = w / (1.0 + luma(v)); sum += v * k; total += k; } else { sum += v * w; total += w; } } }
    return vec4f(sum / total, 1.0);
}
fn up(low: texture_2d<f32>, same: texture_2d<f32>, uv: vec2f) -> vec4f {
    let d = 1.0 / vec2f(textureDimensions(low)); var sum = vec3f(0.0);
    for (var j = -1; j <= 1; j++) { for (var i = -1; i <= 1; i++) { sum += tex(low, uv + vec2f(f32(i), f32(j)) * d).rgb / f32((1 + abs(i)) * (1 + abs(j))) * 0.25; } }
    return vec4f(mix(tex(same, uv).rgb, sum, P.radius), 1.0);
}
fn pass0(uv: vec2f) -> vec4f { return down(src, uv, true); }
fn pass1(uv: vec2f) -> vec4f { return down(a, uv, false); }
fn pass2(uv: vec2f) -> vec4f { return down(a, uv, false); }
fn pass3(uv: vec2f) -> vec4f { return down(a, uv, false); }
fn pass4(uv: vec2f) -> vec4f { return down(a, uv, false); }
fn pass5(uv: vec2f) -> vec4f { return up(a, b, uv); }
fn pass6(uv: vec2f) -> vec4f { return up(a, b, uv); }
fn pass7(uv: vec2f) -> vec4f { return up(a, b, uv); }
fn pass8(uv: vec2f) -> vec4f { return up(a, b, uv); }
fn pass9(uv: vec2f) -> vec4f { let g = tex(a, uv).rgb * P.amount * vec3f(1.0 + 0.25 * P.warmth, 1.0, 1.0 - 0.25 * P.warmth); return vec4f(tex(src, uv).rgb + g, 1.0); }
