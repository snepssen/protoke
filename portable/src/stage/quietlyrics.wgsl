/*{
 "about": "Holds back only what is too bright behind the lyrics.",
 "params": {"amount": 0.6, "level": 0.16},
 "passes": [{"out": "s1", "scale": 0.0625}, {"out": "s2", "scale": 0.0625, "in": ["s1"]}, {"in": ["s2"]}]}*/
// Behind the words the picture may not be brighter than `level`: only what is too bright there is held back, with no box to be seen.
fn soft(t: texture_2d<f32>, uv: vec2f, d: vec2f, ch: i32) -> f32 { var v = 0.0; var w = 0.0; for (var i = -7; i <= 7; i++) { let k = exp(-f32(i * i) / 18.0); v += tex(t, uv + d * f32(i))[ch] * k; w += k; } return v / w; }
fn pass0(uv: vec2f) -> vec4f { return vec4f(soft(lyric, uv, vec2f(0.011, 0.0), 3), 0.0, 0.0, 1.0); }
fn pass1(uv: vec2f) -> vec4f { return vec4f(clamp(soft(a, uv, vec2f(0.0, 0.014), 0) * 3.0, 0.0, 1.0), 0.0, 0.0, 1.0); }
fn pass2(uv: vec2f) -> vec4f { let v = tex(src, uv).rgb; let k = tex(a, uv).r * P.amount; let l = luma(v); let held = v * min(1.0, (P.level + 0.25 * max(l - P.level, 0.0)) / max(l, 1e-4)); return vec4f(mix(v, held, k), 1.0); }
