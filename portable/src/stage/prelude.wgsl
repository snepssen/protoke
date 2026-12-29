// What every effect of the stage can use. Colours are linear light; 1 is the white of the picture, more is allowed.
struct Stage {
    size: vec2f, time: f32, seed: f32,          // size of the picture written now, in pixels
    full: vec2f, frame: f32, beat: f32,         // size of the whole picture; beats since the start, with fraction
    pal: array<vec4f, 24>,                      // the stage's colours, linear: `StageColours` in the director names them
    p: array<vec4f, 12>,                        // this effect's parameters: write P.name
    ev: array<vec4f, 24>,                       // latest events: time, strength, kind, random. time < -1000 is empty
}
@group(0) @binding(0) var<uniform> u: Stage;
@group(0) @binding(1) var clampy: sampler;
@group(0) @binding(2) var wrappy: sampler;
@group(0) @binding(3) var src: texture_2d<f32>;      // the picture so far
@group(0) @binding(4) var art: texture_2d<f32>;      // the artwork, full frame, as stored (sRGB values)
@group(0) @binding(5) var plate: texture_2d<f32>;    // r, g how much each subject may move, b how much light lettering takes
@group(0) @binding(6) var matte: texture_2d<f32>;    // r subject, g protected lettering, b the subject seen broadly
@group(0) @binding(7) var noise: texture_2d<f32>;    // their lattice, 16 × 16
@group(0) @binding(8) var face: texture_2d<f32>;     // the character, premultiplied
@group(0) @binding(9) var lyric: texture_2d<f32>;    // the lyrics, premultiplied
@group(0) @binding(10) var a: texture_2d<f32>;       // this pass's named inputs
@group(0) @binding(11) var b: texture_2d<f32>;
@group(0) @binding(12) var c: texture_2d<f32>;
@group(0) @binding(13) var letters: texture_2d<f32>;  // r where the artwork is written on, with a soft edge around it

const PI = 3.14159265;
struct Screen { @builtin(position) at: vec4f, @location(0) uv: vec2f }
@vertex fn screen(@builtin(vertex_index) i: u32) -> Screen {
    let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u));
    return Screen(vec4f(p.x * 2.0 - 1.0, 1.0 - p.y * 2.0, 0.0, 1.0), p);
}
fn tex(t: texture_2d<f32>, uv: vec2f) -> vec4f { return textureSampleLevel(t, clampy, uv, 0.0); }
fn aspect() -> f32 { return u.full.x / u.full.y; }
/// Centred coordinates: y from -1 at the top to 1, x wider by the aspect.
fn centred(uv: vec2f) -> vec2f { return (uv * 2.0 - 1.0) * vec2f(aspect(), 1.0); }
fn linear(v: vec3f) -> vec3f { return select(pow((v + 0.055) / 1.055, vec3f(2.4)), v / 12.92, v <= vec3f(0.04045)); }
fn luma(v: vec3f) -> f32 { return dot(v, vec3f(0.2126, 0.7152, 0.0722)); }
fn turn(v: vec2f, r: f32) -> vec2f { let s = sin(r); let q = cos(r); return vec2f(q * v.x - s * v.y, s * v.x + q * v.y); }
// Random numbers from whole numbers only, so that every graphics card draws the same ones (PCG, O'Neill 2014).
fn pcg(v: u32) -> u32 { let s = v * 747796405u + 2891336453u; let w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u; return (w >> 22u) ^ w; }
fn rnd(i: u32, k: u32) -> f32 { return f32(pcg(pcg(i) + k) >> 8u) / 16777216.0; }
fn rnd2(i: u32, k: u32) -> vec2f { return vec2f(rnd(i, k), rnd(i, k + 1u)); }
/// Four independent smooth noises, tiling at 1. The curve between lattice points is worked out here: filtering hardware
/// rounds its weights in its own way, and a flow taken from that would differ from card to card.
fn wave4(p: vec2f) -> vec4f {
    let q = p * 16.0; let i = vec2i(floor(q)); let f = q - floor(q); let w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    let v00 = textureLoad(noise, i & vec2i(15), 0); let v10 = textureLoad(noise, (i + vec2i(1, 0)) & vec2i(15), 0); let v01 = textureLoad(noise, (i + vec2i(0, 1)) & vec2i(15), 0); let v11 = textureLoad(noise, (i + vec2i(1, 1)) & vec2i(15), 0);
    return mix(mix(v00, v10, w.x), mix(v01, v11, w.x), w.y);
}
/// The song's own colours, the first five, as one smooth loop.
fn palette(t: f32) -> vec3f {
    let x = fract(t) * 5.0; let i = u32(x); let f = smoothstep(0.0, 1.0, fract(x));
    return mix(u.pal[i % 5u].rgb, u.pal[(i + 1u) % 5u].rgb, f);
}
fn protect(uv: vec2f) -> f32 { return tex(matte, uv).g; }
fn written(uv: vec2f) -> f32 { return tex(letters, uv).r; }
fn subject(uv: vec2f) -> f32 { return tex(matte, uv).r; }
