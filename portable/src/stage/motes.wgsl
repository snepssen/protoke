/*{
 "about": "Drifting flakes or dust at many depths; far ones pass behind the subject.",
 "params": {"amount": 0.6, "fall": 0, "wind": 0, "size": 1, "swirl": 0.5, "share": 0.6, "colour": 0, "tint": 0.15, "glint": 0, "behind": 1},
 "particles": 900}*/
// Drifting flakes or embers at many depths. Far ones pass behind the subject. Where each one is follows from the distance travelled alone.
fn spark(n: u32) -> Spark {
    let i = f32(n); let who = n + 7919u * u32(u.seed); let r = rnd2(who, 0u); let depth = rnd(who, 2u); if rnd(who, 3u) > P.share { return Spark(vec2f(9.0), vec2f(0.0), 0.0, vec4f(0.0), 0.0); }
    let near = mix(0.25, 1.0, depth * depth); var y = fract(r.y + P.fall * (0.05 + 0.12 * near)); var x = fract(r.x + P.wind * (0.02 + 0.05 * near));
    let sway = wave4(vec2f(r.x * 7.0 + P.fall * 0.013, r.y * 5.0 + P.wind * 0.01)).rg * 2.0 - 1.0;
    let at = vec2f((x * 2.3 - 1.15) * aspect(), y * 2.3 - 1.15) + sway * P.swirl * 0.22 * near; let wide = P.size * mix(0.0030, 0.0110, near * near); let big = f32(depth > 0.965) * P.size * 0.02;
    let c0 = mix(vec3f(0.9, 0.95, 1.0), palette(P.colour + r.x * 0.3), P.tint); let wink = 1.0 + P.glint * pow(0.5 + 0.5 * sin(i * 12.9 + P.fall * 9.0), 8.0);
    return Spark(at, vec2f(0.0), wide + big, vec4f(c0 * P.amount * mix(0.3, 0.95, near) * wink * select(1.0, 0.16, big > 0.0), 0.0), near + big);
}
fn shade(l: vec2f, c0: vec4f, near: f32, uv: vec2f) -> vec4f { let d = dot(l, l); let soft = exp(-d * 3.2) * step(d, 1.0); let hide = select(1.0, 1.0 - P.behind * subject(uv), near < 0.6); return vec4f(c0.rgb * soft * hide * (1.0 - 0.6 * protect(uv)), 0.0); }
