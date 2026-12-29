//! The curved Matrix visor: one stable surface grid and an interned coverage table for the whole track.
//! The maths is CurvedVisor.swift's. Only the pose changes from frame to frame.
use anyhow::{Context, Result, ensure};
use bytemuck::{Pod, Zeroable};
use serde::Deserialize;
use std::path::Path;

pub const SUFFIX: &str = ".visor.json";

#[derive(Deserialize)]
struct Geometry {
    width: f32,
    height: f32,
    depth: f32,
    taper: f32,
    slope: f32,
    wrap: f32,
    curl: f32,
}

impl Geometry {
    fn valid(&self) -> bool {
        (0.8..=1.5).contains(&self.width)
            && (0.42..=0.8).contains(&self.height)
            && (0.2..=0.8).contains(&self.depth)
            && (0. ..=0.28).contains(&self.taper)
            && (-0.4..=0.4).contains(&self.slope)
            && (0.25..=1.).contains(&self.wrap)
            && (0.25..=1.).contains(&self.curl)
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Track {
    schema: String,
    sample_rate: i64,
    fps: i64,
    columns: u32,
    rows: u32,
    stride: u32,
    pattern_count: u32,
    patterns: String,
    frames: Vec<[f32; 9]>,
    bounds: [f32; 4],
    color: [f32; 3],
    scale: f32,
    placement: f32,
    shell: f32,
    reflectivity: f32,
    horizontal_center: Option<f32>,
    curvature: f32,
    vertical_curvature: f32,
    glow: bool,
    geometry: Option<Geometry>,
}

/// What effects.wgsl calls `Visor`.
#[derive(Clone, Copy, Pod, Zeroable)]
#[repr(C)]
pub struct Light {
    rotation: [f32; 4],
    bounds: [f32; 4],
    appearance: [f32; 4],
    channels: [f32; 4],
    grid: [u32; 4],
    surface: [f32; 4],
    shape: [f32; 4],
}

pub struct Visor {
    track: Track,
    /// The LED levels, two bits each, padded to whole words.
    pub masks: Vec<u8>,
}

pub fn base64(text: &str) -> Option<Vec<u8>> {
    let text = text.trim_end_matches('=').as_bytes();
    let mut out = Vec::with_capacity(text.len() / 4 * 3 + 3);
    for group in text.chunks(4) {
        let mut word = 0u32;
        for (i, &c) in group.iter().enumerate() {
            let value = match c {
                b'A'..=b'Z' => c - b'A',
                b'a'..=b'z' => c - b'a' + 26,
                b'0'..=b'9' => c - b'0' + 52,
                b'+' => 62,
                b'/' => 63,
                _ => return None,
            };
            word |= u32::from(value) << (18 - 6 * i);
        }
        if group.len() == 1 {
            return None;
        }
        out.extend_from_slice(&word.to_be_bytes()[1..group.len()]);
    }
    Some(out)
}

impl Visor {
    pub fn open(path: &Path) -> Result<Self> {
        let size = path
            .metadata()
            .with_context(|| format!("Opening {}", path.display()))?
            .len();
        ensure!(
            size > 0 && size <= 100_000_000,
            "The visor track exceeds its asset budget."
        );
        Self::parse(&std::fs::read(path)?)
    }

    fn parse(data: &[u8]) -> Result<Self> {
        let mut t: Track = serde_json::from_slice(data).context("The visor track is invalid.")?;
        let patterns = base64(&std::mem::take(&mut t.patterns)).unwrap_or_default();
        let unit = 0. ..=1.2;
        ensure!(
            t.schema == "protoke.visor/1"
                && (16_000..=192_000).contains(&t.sample_rate)
                && t.fps == 48
                && (20..=160).contains(&t.columns)
                && (1..=240).contains(&t.rows)
                && t.stride == (t.rows * t.columns).div_ceil(4)
                && (1..=500_000).contains(&t.pattern_count)
                && patterns.len() == t.pattern_count as usize * t.stride as usize
                && (1..=500_000).contains(&t.frames.len())
                && t.frames.iter().all(|row| {
                    row.iter().all(|v| v.is_finite() && v.abs() <= 500_000.)
                        && row[8] == row[8].round()
                        && row[8] >= 0.
                        && row[8] < t.pattern_count as f32
                })
                && t.bounds[0] < t.bounds[2]
                && t.bounds[1] < t.bounds[3]
                && t.horizontal_center
                    .is_none_or(|v| (0. ..=1.).contains(&v))
                && t.geometry.as_ref().is_none_or(Geometry::valid)
                && [
                    t.scale,
                    t.placement,
                    t.shell,
                    t.reflectivity,
                    t.curvature,
                    t.vertical_curvature
                ]
                .iter()
                .all(|v| unit.contains(v)),
            "The visor track is invalid."
        );
        let mut masks = patterns;
        masks.resize(masks.len().next_multiple_of(4), 0);
        Ok(Self { track: t, masks })
    }

    /// Where the face is drawn, its colour, and what the shader needs to know.
    pub fn pose(&self, time: i64, width: u32, height: u32) -> ([f32; 4], [f32; 4], Light) {
        let t = &self.track;
        let sample = (time as f64 * t.sample_rate as f64 / 1_000_000.).max(0.);
        let last = t.frames.len() - 1;
        let position = (sample * t.fps as f64 / t.sample_rate as f64).min(last as f64);
        let index = position as usize;
        let fraction = (position - index as f64) as f32;
        let (a, b) = (&t.frames[index], &t.frames[(index + 1).min(last)]);
        let at = |k: usize| a[k] + (b[k] - a[k]) * fraction;
        let (width, height) = (width as f32, height as f32);
        let scale = width.min(height * 1.35) * t.scale;
        let (sx, sy) = (scale / width, scale / height);
        let cx = t.horizontal_center.unwrap_or(0.5) + at(3) * sx;
        let cy = t.placement + at(4) * sy;
        let (surface, shape) = t.geometry.as_ref().map_or(Default::default(), |g| {
            (
                [g.width, g.height, g.depth, g.taper],
                [g.slope, g.wrap, g.curl, 1.],
            )
        });
        let light = Light {
            rotation: [at(0), at(1), at(2), fraction],
            bounds: t.bounds,
            appearance: [t.shell, t.reflectivity, t.curvature, t.vertical_curvature],
            channels: [at(5), at(6), at(7), f32::from(t.glow)],
            grid: [
                t.columns,
                t.rows,
                a[8] as u32 * t.stride,
                b[8] as u32 * t.stride,
            ],
            surface,
            shape,
        };
        let [r, g, b] = t.color;
        (
            [cx - sx * 0.68, cy - sy * 0.68, sx * 1.36, sy * 1.36],
            [r, g, b, 1.],
            light,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn track(change: impl Fn(&mut serde_json::Value)) -> Result<Visor> {
        let mut doc = serde_json::json!({"schema":"protoke.visor/1","sampleRate":48000,"fps":48,"columns":20,"rows":1,"stride":5,
            "patternCount":2,"patterns":"AAAAAAD/////////"[..14].to_owned(),"frames":[[0,0,0,0,0,1,1,0,0],[0.5,0,0,0.1,0,1,1,0,1]],
            "bounds":[-1,-1,1,1],"color":[0.1,0.8,1],"scale":0.6,"placement":0.5,"shell":0,"reflectivity":0,"curvature":0.5,
            "verticalCurvature":0.5,"glow":true});
        change(&mut doc);
        Visor::parse(&serde_json::to_vec(&doc)?)
    }

    #[test]
    fn base64_matches_the_standard() {
        for (text, bytes) in [
            ("", &b""[..]),
            ("Zg==", b"f"),
            ("Zm8=", b"fo"),
            ("Zm9v", b"foo"),
            ("+/8=", &[251, 255]),
        ] {
            assert_eq!(base64(text).unwrap(), bytes);
        }
        assert!(base64("Zm9v!").is_none() && base64("Zm9vZ").is_none());
    }

    #[test]
    fn pose_moves_between_frames_and_stops_at_the_last() {
        let visor = track(|_| ()).unwrap();
        let half = visor.pose(10_417, 1920, 1080).2;
        assert!((half.rotation[0] - 0.25).abs() < 1e-3 && (half.rotation[3] - 0.5).abs() < 1e-3);
        assert_eq!((half.grid[2], half.grid[3]), (0, 5));
        let end = visor.pose(9_000_000, 1920, 1080).2;
        assert_eq!((end.rotation[0], end.grid[2], end.grid[3]), (0.5, 5, 5));
    }

    #[test]
    fn damaged_tracks_are_refused() {
        assert!(track(|d| d["patterns"] = "AAAA".into()).is_err());
        assert!(track(|d| d["frames"][1][8] = 2.into()).is_err());
        assert!(track(|d| d["frames"][1] = serde_json::json!([0, 0])).is_err());
        assert!(track(|d| d["fps"] = 30.into()).is_err());
        assert!(track(|d| d["geometry"] = serde_json::json!({"width":9,"height":0.5,"depth":0.5,"taper":0.1,"slope":0,"wrap":0.5,"curl":0.5})).is_err());
    }
}
