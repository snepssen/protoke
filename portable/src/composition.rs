use anyhow::{Result, ensure};
use bytemuck::{Pod, Zeroable};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use unicode_segmentation::UnicodeSegmentation;

#[derive(Clone, Copy, Deserialize, Serialize, Debug, Eq, PartialEq, Hash)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Image,
    Video,
    Text,
    Visor,
    Waveform,
    Solid,
    Particles,
}

impl Kind {
    pub fn coverage(self) -> bool {
        matches!(self, Self::Text | Self::Visor | Self::Waveform)
    }
}

#[derive(Clone, Copy, Deserialize, Debug, Eq, PartialEq, Hash)]
#[serde(rename_all = "lowercase")]
enum Parameter {
    X,
    Y,
    Scale,
    Rotation,
    Opacity,
    Glow,
    Distortion,
    Blur,
    Emission,
    Exposure,
    Contrast,
    Saturation,
    Hue,
    Vignette,
    Light,
    Fall,
}

impl Parameter {
    fn default_value(self) -> f64 {
        if matches!(self, Self::Scale | Self::Opacity | Self::Emission) {
            1.0
        } else {
            0.0
        }
    }
    fn bounds(self) -> (f64, f64) {
        use Parameter::*;
        match self {
            X | Y => (-0.5, 0.5),
            Scale => (0.1, 4.0),
            Rotation => (-3.15, 3.15),
            Opacity | Vignette | Light => (0.0, 1.0),
            Glow | Emission => (0.0, 2.0),
            Distortion => (-6.0, 6.0),
            Blur => (0.0, 12.0),
            Exposure => (-0.65, 0.65),
            Contrast | Saturation => (-0.85, 1.5),
            Hue => (-6.3, 6.3),
            Fall => (-2.0, 2.0),
        }
    }
}

#[derive(Clone, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Combine {
    Add,
    Multiply,
    Max,
    Min,
    Replace,
}

#[derive(Clone, Deserialize)]
pub struct Route {
    signal: String,
    parameter: Parameter,
    combine: Combine,
    amount: f64,
    #[serde(default)]
    automated: bool,
}

#[derive(Clone, Deserialize)]
struct Point {
    time: i64,
    value: f64,
}

fn sample(points: &[Point], time: i64) -> f64 {
    let at = points.partition_point(|p| p.time <= time);
    if at == 0 {
        return points[0].value;
    }
    let a = &points[at - 1];
    if at == points.len() {
        return a.value;
    }
    let b = &points[at];
    a.value + (b.value - a.value) * (time - a.time) as f64 / (b.time - a.time) as f64
}

#[derive(Clone, Deserialize)]
pub struct Signal {
    id: String,
    values: Vec<Point>,
}

#[derive(Deserialize)]
pub struct Rate {
    pub numerator: i64,
    pub denominator: i64,
}
impl Rate {
    pub fn time(&self, frame: i64) -> i64 {
        frame * self.denominator * 1_000_000 / self.numerator
    }
    pub fn frames(&self, duration: i64) -> i64 {
        let scale = self.denominator * 1_000_000;
        (duration * self.numerator + scale - 1) / scale
    }
    pub fn frame_at(&self, time: i64) -> i64 {
        ((time.max(0) + 1) * self.numerator - 1) / (self.denominator * 1_000_000)
    }
}

#[derive(Deserialize)]
pub struct Cue {
    word: i64,
    text: String,
    start: i64,
    end: i64,
    offset: usize,
    length: usize,
}
impl Cue {
    fn active(&self) -> Option<&str> {
        let end = self.offset.checked_add(self.length)?;
        let text = self.text.get(self.offset..end)?;
        let boundary =
            |n| n == self.text.len() || self.text.grapheme_indices(true).any(|(i, _)| i == n);
        if text.is_empty() || !boundary(self.offset) || !boundary(end) {
            return None;
        }
        Some(text)
    }
}

#[derive(Deserialize)]
pub struct AutomationPatch {
    signals: Vec<Signal>,
    routes: HashMap<Kind, Vec<Route>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Layer {
    pub kind: Kind,
    pub asset: Option<String>,
    rect: Option<[f32; 4]>,
    color: Option<[f32; 4]>,
    values: Option<HashMap<Parameter, f64>>,
    curves: Option<HashMap<Parameter, Vec<Point>>>,
    routes: Option<Vec<Route>>,
    blend: Option<String>,
    mask: Option<String>,
    ambient: Option<bool>,
    light_color: Option<[f32; 3]>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Composition {
    version: u32,
    pub width: u32,
    pub height: u32,
    pub duration: i64,
    pub frame_rate: Rate,
    seed: u32,
    pub layers: Vec<Layer>,
    signals: Option<Vec<Signal>>,
    cues: Option<Vec<Cue>>,
    pub automation_intensity: Option<f64>,
    /// Effects drawn over the artwork or behind the character. A composition with a stage is of version 2.
    pub stage: Option<crate::stage::Doc>,
}

#[derive(Clone, Copy, Debug, Serialize, Pod, Zeroable)]
#[repr(C)]
pub struct Quad {
    pub rect: [f32; 4],
    pub uv: [f32; 4],
    pub color: [f32; 4],
    pub effects: [f32; 4],
    pub grading: [f32; 4],
    pub light: [f32; 4],
    pub tint: [f32; 4],
}

impl Quad {
    pub fn new(rect: [f32; 4], color: [f32; 4]) -> Self {
        Self {
            rect,
            color,
            uv: [0., 0., 1., 1.],
            ..Self::zeroed()
        }
    }

    pub fn transform_mask(&mut self, transform: &Self, ratio: f32) {
        let [bx, by, bw, bh] = transform.rect;
        let [x, y, w, h] = self.rect;
        let width = w * bw;
        let height = h * bh;
        let px = (x + w / 2. - 0.5) * bw * ratio;
        let py = (y + h / 2. - 0.5) * bh;
        let (s, c) = transform.effects[0].sin_cos();
        self.rect = [
            bx + bw / 2. + (px * c - py * s) / ratio - width / 2.,
            by + bh / 2. + px * s + py * c - height / 2.,
            width,
            height,
        ];
        for (c, tint) in self.color.iter_mut().zip(transform.color) {
            *c *= tint;
        }
        self.effects = transform.effects;
    }
}

impl Layer {
    fn value(
        &self,
        parameter: Parameter,
        time: i64,
        signals: &HashMap<&str, &[Point]>,
        intensity: f64,
    ) -> f32 {
        let default = parameter.default_value();
        let base = self
            .values
            .as_ref()
            .and_then(|v| v.get(&parameter))
            .copied()
            .unwrap_or(default);
        let mut value = self
            .curves
            .as_ref()
            .and_then(|c| c.get(&parameter))
            .map_or(base, |p| sample(p, time));
        for route in self
            .routes
            .iter()
            .flatten()
            .filter(|r| r.parameter == parameter)
        {
            let effect = sample(signals[route.signal.as_str()], time) * route.amount;
            let next = match route.combine {
                Combine::Add => value + effect,
                Combine::Multiply => value * (1. + effect),
                Combine::Max => value.max(effect),
                Combine::Min => value.min(effect),
                Combine::Replace => effect,
            };
            value += (next - value) * if route.automated { intensity } else { 1. };
        }
        let (min, max) = parameter.bounds();
        if value.is_finite() {
            value.clamp(min, max) as f32
        } else {
            default as f32
        }
    }

    pub fn transforms_mask(&self) -> bool {
        self.rect.is_some()
            || self.color.is_some()
            || self.values.is_some()
            || self.curves.is_some()
            || self
                .routes
                .as_ref()
                .is_some_and(|routes| !routes.is_empty())
    }

    pub fn falling(&self) -> bool {
        self.values
            .as_ref()
            .is_some_and(|v| v.contains_key(&Parameter::Fall))
    }
}

impl Composition {
    /// How many layers, from the first, are the picture a stage begins with.
    pub fn front(&self) -> usize {
        if !self.stage.as_ref().is_some_and(|stage| stage.backdrop) {
            return 0;
        }
        let over = |layer: &Layer| matches!(layer.kind, Kind::Waveform | Kind::Visor | Kind::Text);
        self.layers.iter().position(over).unwrap_or(self.layers.len())
    }

    pub fn validate(&self) -> Result<()> {
        let rate = &self.frame_rate;
        ensure!(
            self.version == if self.stage.is_some() { 2 } else { 1 }
                && (2..=4096).contains(&self.width)
                && (2..=4096).contains(&self.height)
                && self.width % 2 == 0
                && self.height % 2 == 0
                && (1..=240_000).contains(&rate.numerator)
                && (1..=10_000).contains(&rate.denominator)
                && rate.numerator <= 240 * rate.denominator
                && (1..=43_200_000_000).contains(&self.duration)
                && (1..=64).contains(&self.layers.len())
                && self.automation_intensity.is_none_or(|v| v.is_finite()),
            "Invalid version, dimensions, timebase or layer count."
        );
        if let Some(stage) = &self.stage {
            stage.validate()?;
        }
        let valid_curve = |p: &[Point]| {
            !p.is_empty()
                && p.iter()
                    .all(|v| v.time >= 0 && v.value.is_finite() && v.value.abs() <= 64.)
                && p.windows(2).all(|s| s[0].time < s[1].time)
        };
        let mut ids = HashSet::new();
        for signal in self.signals.iter().flatten() {
            ensure!(
                !signal.id.is_empty() && ids.insert(&signal.id) && valid_curve(&signal.values),
                "Invalid or duplicate signal."
            );
        }
        for (i, layer) in self.layers.iter().enumerate() {
            ensure!(
                layer.kind != Kind::Video
                    && layer.mask.is_none()
                    && layer.blend.as_deref().is_none_or(|b| b == "normal"),
                "Layer {} requires an unsupported blend, mask or video asset.",
                i + 1
            );
            ensure!(
                !(layer.kind == Kind::Image || layer.kind.coverage())
                    || layer.asset.as_ref().is_some_and(|a| !a.is_empty()),
                "Layer {} has no asset.",
                i + 1
            );
            ensure!(
                layer
                    .rect
                    .is_none_or(|a| a.iter().all(|v| v.abs() <= 16.) && a[2] > 0. && a[3] > 0.)
                    && layer
                        .color
                        .is_none_or(|a| a.iter().all(|v| (0. ..=1.).contains(v)))
                    && layer
                        .light_color
                        .is_none_or(|a| a.iter().all(|v| (0. ..=1.).contains(v)))
                    && layer
                        .values
                        .iter()
                        .flat_map(|v| v.values())
                        .all(|v| v.abs() <= 64.)
                    && layer
                        .curves
                        .iter()
                        .flat_map(|v| v.values())
                        .all(|v| valid_curve(v))
                    && layer.routes.as_ref().is_none_or(|r| r.len() <= 48
                        && r.iter()
                            .all(|v| ids.contains(&v.signal) && v.amount.abs() <= 64.)),
                "Invalid geometry or modulation on layer {}.",
                i + 1
            );
        }
        for cue in self.cues.iter().flatten() {
            ensure!(
                0 <= cue.start
                    && cue.start < cue.end
                    && cue.end <= self.duration
                    && cue.word >= 0
                    && cue.active().is_some(),
                "Invalid lyric cue, time or UTF-8 grapheme boundary."
            );
        }
        Ok(())
    }

    pub fn apply_patch(&mut self, patch: AutomationPatch) -> Result<()> {
        let baseline_ids: HashSet<_> = self
            .layers
            .iter()
            .flat_map(|layer| layer.routes.iter().flatten())
            .filter(|route| !route.automated)
            .map(|route| route.signal.as_str())
            .collect();
        let latest_ids: HashSet<_> = patch
            .signals
            .iter()
            .map(|signal| signal.id.as_str())
            .collect();
        let mut signals: Vec<_> = self
            .signals
            .iter()
            .flatten()
            .filter(|signal| {
                baseline_ids.contains(signal.id.as_str())
                    && !latest_ids.contains(signal.id.as_str())
            })
            .cloned()
            .collect();
        signals.extend(patch.signals);
        let mut previous = Vec::with_capacity(self.layers.len());
        for layer in &mut self.layers {
            let mut routes: Vec<_> = layer
                .routes
                .iter()
                .flatten()
                .filter(|route| !route.automated)
                .cloned()
                .collect();
            routes.extend(
                patch
                    .routes
                    .get(&layer.kind)
                    .into_iter()
                    .flatten()
                    .cloned()
                    .map(|mut route| {
                        route.automated = true;
                        route
                    }),
            );
            previous.push(std::mem::replace(&mut layer.routes, Some(routes)));
        }
        let old_signals = self.signals.replace(signals);
        if let Err(error) = self.validate() {
            self.signals = old_signals;
            for (layer, routes) in self.layers.iter_mut().zip(previous) {
                layer.routes = routes;
            }
            return Err(error);
        }
        Ok(())
    }

    pub fn active_cue(&self, now: i64) -> Option<&str> {
        self.cues
            .as_ref()?
            .iter()
            .rev()
            .find(|c| c.start <= now && now < c.end)?
            .active()
    }

    pub fn evaluate(
        &self,
        index: usize,
        time: i64,
        intensity: f64,
        texture: Option<(u32, u32)>,
    ) -> (Quad, Vec<Quad>) {
        use Parameter::*;
        let layer = &self.layers[index];
        let signals = self
            .signals
            .iter()
            .flatten()
            .map(|s| (s.id.as_str(), s.values.as_slice()))
            .collect();
        let value = |p| layer.value(p, time, &signals, intensity.clamp(0., 1.5));
        let [mut x, mut y, mut w, mut h] = layer.rect.unwrap_or([0., 0., 1., 1.]);
        let ambient = layer.ambient.unwrap_or(false);
        let tick = time as f32 * 0.00006;
        let scale = value(Scale)
            * if ambient {
                1.035 + 0.006 * (tick / 55.).sin()
            } else {
                1.
            };
        let dx = if ambient {
            -(tick / 49.).sin() * 5. / self.width as f32
        } else {
            0.
        };
        let dy = if ambient {
            -(tick / 61.).cos() * 5. / self.height as f32
        } else {
            0.
        };
        x += value(X) + dx - (scale - 1.) * w / 2.;
        y += value(Y) + dy - (scale - 1.) * h / 2.;
        w *= scale;
        h *= scale;
        let mut color = layer.color.unwrap_or([1.; 4]);
        color[3] *= value(Opacity);
        let mut quad = Quad::new([x, y, w, h], color);
        if let Some((tw, th)) = texture {
            let input = tw as f32 / th as f32;
            let output = w * self.width as f32 / (h * self.height as f32);
            let u = (output / input).min(1.);
            let v = (input / output).min(1.);
            quad.uv = [(1. - u) / 2., (1. - v) / 2., u, v];
        }
        let exposure = value(Exposure)
            + if ambient {
                0.014 * (tick / 60. * 2. * std::f32::consts::PI / 4.2).sin()
            } else {
                0.
            };
        quad.grading = [exposure, value(Contrast), value(Saturation), value(Hue)];
        quad.effects = [value(Rotation), value(Glow), value(Distortion), value(Blur)];
        quad.light = [
            value(Light),
            value(Vignette),
            if ambient { 0.08 } else { 0. },
            0.,
        ];
        if let Some([r, g, b]) = layer.light_color {
            quad.tint = [r, g, b, 1.];
        }
        if layer.kind != Kind::Particles {
            return (quad, vec![]);
        }
        let mut seed = self.seed;
        let mut random = || {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 8) as f32 / 16_777_216.
        };
        let seconds = time as f32 / 1_000_000.;
        let fall = if layer.falling() { value(Fall) } else { -1. };
        let count = (value(Emission) * 48.) as usize;
        let particles = (0..count)
            .map(|_| {
                let u = random();
                let v = random();
                let size = 0.002 + 0.008 * random();
                let speed = 0.02 + 0.11 * random();
                let rise = v + seconds * speed * fall;
                let drift = if layer.falling() {
                    (seconds * speed * 7. + v * 20.).sin() * 0.022
                } else {
                    0.
                };
                let mut item = Quad::new(
                    [
                        x + (u + drift) * w,
                        y + (rise - rise.floor()) * h,
                        size,
                        size,
                    ],
                    color,
                );
                item.effects = quad.effects;
                item
            })
            .collect();
        (quad, particles)
    }
}
