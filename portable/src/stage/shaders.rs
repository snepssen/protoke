//! The effects' shaders put together. Used by the renderer, and by `examples/stage_shaders.rs`, which translates them for the Mac app.
use anyhow::{Context, Result};
use serde::Deserialize;

pub const PARAMS: usize = 48;
pub const EVENTS: usize = 24;
pub const COLOURS: usize = 24;

const PRELUDE: &str = include_str!("prelude.wgsl");
const BLENDS: &str = include_str!("blends.wgsl");
macro_rules! effects { ($($name:literal),*) => { &[$(($name, include_str!(concat!($name, ".wgsl")))),*] } }
pub const EFFECTS: &[(&str, &str)] = effects!(
    "velvet", "ribbons", "towers", "cast", "illustration", "window", "fountains", "motes", "atmosphere", "bloom", "quietlyrics", "motion"
);

const PARTICLES: &str = "
struct Spark { at: vec2f, axis: vec2f, wide: f32, colour: vec4f, extra: f32 }   // at and axis in centred units; axis is half the length
struct Dot { @builtin(position) at: vec4f, @location(0) local: vec2f, @location(1) @interpolate(flat) colour: vec4f, @location(2) @interpolate(flat) extra: f32, @location(3) uv: vec2f }
@vertex fn dots(@builtin(vertex_index) i: u32, @builtin(instance_index) n: u32) -> Dot {
    let s = spark(n); let q = vec2f(f32(i & 1u), f32(i >> 1u)) * 2.0 - 1.0;
    let len = length(s.axis); let dir = select(vec2f(1.0, 0.0), s.axis / max(len, 1e-6), len > 1e-6); let side = vec2f(-dir.y, dir.x);
    let p = s.at + dir * q.x * (len + s.wide) + side * q.y * s.wide;
    let clip = p / vec2f(aspect(), 1.0);
    if s.colour.a <= 0.0 && luma(s.colour.rgb) <= 0.0 { return Dot(vec4f(2.0, 2.0, 2.0, 1.0), q, vec4f(0.0), 0.0, vec2f(0.0)); }
    return Dot(vec4f(clip.x, -clip.y, 0.0, 1.0), q, s.colour, s.extra, clip * 0.5 + 0.5);
}
@fragment fn dotted(d: Dot) -> @location(0) vec4f { return shade(d.local, d.colour, d.extra, d.uv); }
";
const BEGIN: &str = "@fragment fn begin(i: Screen) -> @location(0) vec4f { return vec4f(linear(tex(art, i.uv).rgb), 1.0); }";
const FINISH: &str = "
@fragment fn finish(i: Screen) -> @location(0) vec4f {
    var v = max(tex(src, i.uv).rgb, vec3f(0.0));
    // Light brighter than white turns white instead of clipping to a wrong colour.
    let top = max(v.r, max(v.g, v.b));
    if top > 1.0 { let over = 1.0 - 1.0 / top; v = mix(v / top, vec3f(1.0), over * over); }
    var s = select(1.055 * pow(v, vec3f(1.0 / 2.4)) - 0.055, v * 12.92, v <= vec3f(0.0031308));
    // Less than one step of noise keeps dark gradients smooth. Artwork that nothing has changed stays as it is.
    let cell = vec2u(i.uv * u.full);
    s += (rnd(cell.x + 4096u * cell.y, 1u) - rnd(cell.x + 4096u * cell.y, 2u)) * 0.5 / 255.0 * step(0.0005, abs(luma(v) - luma(linear(tex(art, i.uv).rgb))));
    let t = tex(lyric, i.uv);
    return vec4f(clamp(s * (1.0 - t.a) + t.rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
";

#[derive(Clone, Deserialize)]
pub struct Pass {
    pub out: Option<String>,
    #[serde(default = "whole")]
    pub scale: f32,
    #[serde(default, rename = "in")]
    pub inputs: Vec<String>,
}
fn whole() -> f32 {
    1.
}
impl Default for Pass {
    fn default() -> Self {
        Self { out: None, scale: 1., inputs: vec![] }
    }
}

#[derive(Deserialize)]
struct Head {
    params: serde_json::Map<String, serde_json::Value>,
    #[serde(default)]
    passes: Vec<Pass>,
    #[serde(default)]
    particles: u32,
    #[serde(default)]
    uses: Vec<String>,
}

pub struct Effect {
    pub code: String,
    /// Names and standard values, in the order of their places in `Stage.p`.
    pub params: Vec<(String, f32)>,
    pub passes: Vec<Pass>,
    pub particles: u32,
}

pub fn effect(name: &str) -> Result<Effect> {
    let text = EFFECTS.iter().find(|e| e.0 == name).context("unknown")?.1;
    let end = text.find("}*/").context("An effect starts with /*{ its description }*/")?;
    let head: Head = serde_json::from_str(&text[2..end + 1]).with_context(|| name.to_string())?;
    let params: Vec<(String, f32)> =
        head.params.iter().map(|(k, v)| (k.clone(), v.as_f64().unwrap_or(0.) as f32)).collect();
    assert!(params.len() <= PARAMS, "{name}: too many parameters");
    let mut body = text[end + 3..].to_string();
    let mut places: Vec<_> = params.iter().enumerate().map(|(i, (k, _))| (k.clone(), i)).collect();
    places.sort_by_key(|p| std::cmp::Reverse(p.0.len()));
    for (k, i) in places {
        body = body.replace(&format!("P.{k}"), &format!("u.p[{}].{}", i / 4, ["x", "y", "z", "w"][i % 4]));
    }
    let mut code = PRELUDE.to_string();
    if head.uses.iter().any(|u| u == "blends") {
        code += BLENDS;
    }
    code += &format!("\n{body}\n");
    let mut passes = head.passes;
    if head.particles > 0 {
        code += PARTICLES;
    } else {
        if passes.is_empty() {
            passes.push(Pass::default());
        }
        for k in 0..passes.len() {
            code += &format!("@fragment fn stage{k}(i: Screen) -> @location(0) vec4f {{ return pass{k}(i.uv); }}\n");
        }
    }
    Ok(Effect { code, params, passes, particles: head.particles })
}

pub fn begin() -> String {
    format!("{PRELUDE}{BEGIN}")
}
pub fn finish() -> String {
    format!("{PRELUDE}{FINISH}")
}

/// The size of a pass that draws smaller than the picture.
pub fn scaled((w, h): (u32, u32), scale: f32) -> (u32, u32) {
    let part = |v: u32| ((v as f32 * scale).round() as u32).max(2);
    (part(w), part(h))
}

/// The lattice of four smooth noises, 16 × 16: `wave4` draws the curves between its points.
pub fn lattice(seed: u32) -> Vec<u8> {
    let mut out = vec![0u8; 16 * 16 * 4];
    for ch in 0..4 {
        let mut s = seed.wrapping_mul(747_796_405).wrapping_add(2_891_336_453u32.wrapping_mul(ch as u32 + 1));
        for cell in 0..256 {
            s ^= s << 13;
            s ^= s >> 17;
            s ^= s << 5;
            out[cell * 4 + ch] = (s >> 24) as u8;
        }
    }
    out
}
