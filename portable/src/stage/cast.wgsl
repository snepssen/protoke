/*{
 "about": "Puts the character on the stage. The character rig has posed it already.",
 "params": {"light": 1}}*/
fn pass0(uv: vec2f) -> vec4f {
    let f = tex(face, uv);
    let led = linear(clamp(f.rgb / max(f.a, .001), vec3f(0.), vec3f(1.)));
    return vec4f(tex(src, uv).rgb * (1. - f.a) + f.a * led * P.light, 1.);
}
