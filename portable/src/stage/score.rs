//! A performance score, `protoke.performance/1`: curves on one clock and dated events, made before the song is drawn.
use crate::visor::base64;
use anyhow::{Context, Result, ensure};
use serde::Deserialize;
use std::{collections::HashMap, path::Path};

const LIMIT: u64 = 256 * 1024 * 1024;

#[derive(Deserialize)]
struct Row {
    at: usize,
    low: Option<f32>,
    high: Option<f32>,
}
#[derive(Deserialize)]
struct File {
    schema: String,
    rate: u32,
    count: usize,
    seed: u32,
    tracks: HashMap<String, Row>,
    #[serde(default)]
    events: HashMap<String, Vec<[f32; 4]>>,
    data: String,
}

pub struct Score {
    pub seed: u32,
    rate: i64,
    tracks: HashMap<String, Vec<f32>>,
    events: HashMap<String, Vec<[f32; 4]>>,
}

impl Score {
    pub fn open(path: &Path) -> Result<Self> {
        let size = path.metadata().with_context(|| format!("Opening {}", path.display()))?.len();
        ensure!(size <= LIMIT, "The performance score exceeds its budget.");
        Self::parse(&std::fs::read(path)?)
    }

    fn parse(bytes: &[u8]) -> Result<Self> {
        let file: File = serde_json::from_slice(bytes).context("The performance score is invalid.")?;
        let data = base64(&file.data).unwrap_or_default();
        ensure!(
            file.schema == "protoke.performance/1" && (1..=240).contains(&file.rate) && (1..=20_000_000).contains(&file.count) && file.tracks.len() <= 1024
                && file.events.values().flatten().flatten().all(|v| v.is_finite())
                && file.events.values().all(|rows| rows.windows(2).all(|w| w[0][0] <= w[1][0])),
            "The performance score is invalid."
        );
        let mut tracks = HashMap::new();
        for (name, row) in file.tracks {
            // Bounded curves are 16-bit steps between their ends; running distances are floats.
            let wide = if row.low.is_some() { 2 } else { 4 };
            let end = file.count.checked_mul(wide).and_then(|n| n.checked_add(row.at));
            let part = end.and_then(|end| data.get(row.at..end)).context("The performance score is incomplete.")?;
            let values: Vec<f32> = match (row.low, row.high) {
                (Some(low), Some(high)) => part
                    .chunks_exact(2)
                    .map(|b| low + (high - low) * (f32::from(u16::from_le_bytes([b[0], b[1]])) / 65535.))
                    .collect(),
                _ => part.chunks_exact(4).map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]])).collect(),
            };
            ensure!(values.iter().all(|v| v.is_finite()), "The performance score is invalid.");
            tracks.insert(name, values);
        }
        Ok(Self { seed: file.seed, rate: file.rate.into(), tracks, events: file.events })
    }

    pub fn has(&self, track: &str) -> bool {
        self.tracks.contains_key(track)
    }

    /// The value at a time in microseconds, on a straight line between two samples.
    pub fn at(&self, track: &str, now: i64) -> f32 {
        let values = &self.tracks[track];
        let place = now.max(0) * self.rate;
        let index = (place / 1_000_000) as usize;
        if index + 1 >= values.len() {
            return values[values.len() - 1];
        }
        let part = (place % 1_000_000) as f32 / 1_000_000.;
        values[index] + (values[index + 1] - values[index]) * part
    }

    /// The events up to a time, the latest first.
    pub fn latest(&self, name: &str, time: f64) -> impl Iterator<Item = [f32; 4]> + '_ {
        let rows = self.events.get(name).map_or(&[][..], Vec::as_slice);
        let until = rows.partition_point(|e| f64::from(e[0]) <= time);
        rows[..until].iter().rev().copied()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_both_kinds_of_track_between_samples() {
        // 0, 65535, 0 as 16-bit steps between -1 and 1, then 10, 20, 30 as floats.
        let text = r#"{"schema":"protoke.performance/1","rate":60,"count":3,"seed":5,"tracks":{"a":{"at":0,"low":-1,"high":1},"b":{"at":6}},
            "events":{"hits":[[0.5,1,0,0],[1.5,2,0,0]]},"data":"AAD//wAAAAAgQQAAoEEAAPBB"}"#;
        let score = Score::parse(text.as_bytes()).unwrap();
        assert_eq!(score.at("a", 0), -1.);
        assert!(score.at("a", 8_333).abs() < 1e-4);
        assert!((score.at("b", 16_667) - 20.).abs() < 1e-3);
        assert_eq!(score.at("b", 9_000_000), 30.);
        assert_eq!(score.latest("hits", 1.6).map(|e| e[1]).collect::<Vec<_>>(), [2., 1.]);
        assert_eq!(score.latest("none", 9.).count(), 0);
    }

    #[test]
    fn refuses_a_score_that_is_cut_short() {
        let text = r#"{"schema":"protoke.performance/1","rate":60,"count":9,"seed":5,"tracks":{"a":{"at":0}},"data":"AAD//w=="}"#;
        assert!(Score::parse(text.as_bytes()).is_err());
    }
}
