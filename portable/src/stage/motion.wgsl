/*{
 "about": "Motion & light: the picture bends on the beat, slips like a tape, turns its colours, glows at the edges and flashes. Lettering can be kept still.",
 "params": {"level": 1, "size": 1, "bounce": 0, "pulse": 0, "bloom": 0, "roll": 0, "waveSin": 0, "waveCos": 0, "stretch": 0, "crest": 0, "front": 0, "slip": 0, "slipAt": 0, "keep": 0, "hue": 0, "hueBy": 0, "light": 0, "tintR": 1, "tintG": 1, "tintB": 1, "strobe": 0, "flash": 0, "spectrum": 0, "band0": 0, "band1": 0, "band2": 0, "band3": 0, "band4": 0, "band5": 0}}*/
// Colours are mixed as they are stored, like the video filters these effects come from.
fn stored(v: vec3f) -> vec3f { let c = max(v, vec3f(0.0)); return select(1.055 * pow(c, vec3f(1.0 / 2.4)) - 0.055, c * 12.92, c <= vec3f(0.0031308)); }
/// Beyond an edge the picture is mirrored.
fn mirrored(uv: vec2f) -> vec2f { let t = abs(uv) - 2.0 * floor(abs(uv) * 0.5); return 1.0 - abs(1.0 - t); }
/// Falls off broadly across the picture: no edge is still, and nothing in the middle is. In parts of the shorter side.
fn bend(uv: vec2f) -> vec2f {
    let q = uv * 2.0 - 1.0; let r = length(q) / 1.41421356; let s = smoothstep(0.0, 1.0, r);
    let centre = 1.0 - 0.50 * s; let rim = 0.52 + 0.48 * s; let phase = q.x * 2.8 + q.y * 1.9;
    var d = vec2f(0.0, 0.024) * rim * P.bounce;
    d += vec2f(-q.x * 0.026, 0.005 - q.y * 0.025) * centre * P.pulse;
    d += vec2f(0.006 - q.x * 0.015, 0.014 - q.y * 0.029) * centre * P.bloom;
    d += vec2f(-q.y * 0.032, q.x * 0.028) * rim * P.roll;
    d += vec2f(0.009, 0.021) * rim * (sin(phase) * P.waveSin + cos(phase) * P.waveCos);
    d += vec2f(q.x * (0.75 + 0.25 * q.y) * 0.037, -q.y * (0.75 - 0.25 * q.x) * 0.025) * rim * P.stretch;
    let ring = (r - P.front) / 0.32;
    d += vec2f(-0.034 * q.x + 0.007, -0.028 * q.y + 0.006) * (0.30 + 0.70 * exp(-ring * ring)) * P.crest;
    let one = (q.y - P.slipAt) / 0.105; let two = (q.y - P.slipAt + 0.28) / 0.075;
    d.x += (exp(-one * one) - 0.68 * exp(-two * two)) * 0.066 * P.slip * (0.12 + 0.88 * pow(min(1.0, abs(q.x)), 1.55));
    return d;
}
fn graded(uv: vec2f) -> vec3f {
    var v = stored(tex(src, mirrored(uv)).rgb);
    if P.hue != 0.0 || P.hueBy != 0.0 {
        v = mix(vec3f(luma(v)), v, 1.0 + P.hueBy);
        let axis = vec3f(0.57735027); let q = cos(P.hue); let s = sin(P.hue);
        v = v * q + cross(axis, v) * s + axis * dot(axis, v) * (1.0 - q);
    }
    return v;
}
fn rainbow(t: f32) -> vec3f { return clamp(abs(fract(vec3f(t) + vec3f(0.0, 0.66666667, 0.33333333)) * 6.0 - 3.0) - 1.0, vec3f(0.0), vec3f(1.0)); }
fn pass0(uv: vec2f) -> vec4f {
    let short = min(u.full.x, u.full.y);
    // The picture's lettering, and what is close to it, stays where it is.
    let free = mix(1.0, 1.0 - written(uv), P.keep);
    // Beyond its usual reach the picture is held at the edges, so that nothing from outside it shows.
    let edge = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
    let held = mix(1.0, smoothstep(0.0, 0.22, edge), clamp((P.size - 1.0) * 0.5, 0.0, 1.0));
    let at = uv + bend(uv) * P.size * free * held * short / u.full;
    // The level mixes in colour and flashes alone. The movement brings its own, or two pictures would show at once.
    let clean = stored(tex(src, mirrored(at)).rgb);
    var wet = graded(at);
    if P.strobe > 0.0 {
        let apart = vec2f(9.0, -4.0) * P.strobe * free / 1080.0 * short / u.full;
        wet = vec3f(graded(at - apart).r, wet.g, graded(at + apart).b);
        wet = mix(wet, (mix(vec3f(luma(wet)), wet, 1.45) - 0.5) * 1.16 + 0.5 + P.flash, P.strobe);
    }
    if P.spectrum > 0.0 {
        let bands = array<f32, 6>(P.band0, P.band1, P.band2, P.band3, P.band4, P.band5);
        let y = clamp(1.0 - uv.y, 0.0, 1.0) * 5.0; let i = min(u32(y), 4u); let v = mix(bands[i], bands[i + 1u], smoothstep(0.0, 1.0, y - f32(i)));
        wet = 1.0 - (1.0 - clamp(wet, vec3f(0.0), vec3f(1.0))) * (1.0 - rainbow(0.72 * (1.0 - v) + 0.08 * uv.x) * clamp(v, 0.0, 1.0) * P.spectrum);
    }
    var v = mix(clean, max(wet, vec3f(0.0)), clamp(P.level, 0.0, 1.0));
    if P.light > 0.0 {
        let spread = (0.32 + 0.68 * (1.0 - uv.y)) * (0.36 + 0.64 * exp(-24.0 * max(0.0, edge)));
        v = mix(v, vec3f(P.tintR, P.tintG, P.tintB), clamp(P.light * spread, 0.0, 0.54));
    }
    return vec4f(linear(v), 1.0);
}
