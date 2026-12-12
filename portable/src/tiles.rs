//! Lossless coverage transport experiment. It measures the bytes a persistent
//! dictionary would upload. The production renderer still uses the ASS atlas.
use crate::{
    ass,
    composition::{Composition, Kind},
};
use anyhow::{Result, ensure};
use serde::Serialize;
use std::{
    collections::{BTreeMap, HashMap},
    path::Path,
    time::Instant,
};

const EDGE: u32 = 8;
const SAMPLES: usize = (EDGE * EDGE) as usize;
const RESIDENT: usize = 65_279;

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CoverageProfile {
    frames: u64,
    atlas_bytes: u64,
    peak_atlas_frame_bytes: u64,
    tile_bytes: u64,
    peak_tile_frame_bytes: u64,
    tile_index_bytes: u64,
    new_tile_bytes: u64,
    inline_tile_bytes: u64,
    peak_resident_tiles: u64,
    tile_epoch_frames: i64,
    tile_epochs: u64,
    width: u32,
    height: u32,
    analysis_seconds: f64,
    libass_seconds: f64,
    tile_seconds: f64,
    source_bytes_by_image_type: BTreeMap<i32, u64>,
    source_bytes_by_vertical_third: [u64; 3],
}

#[derive(Default)]
struct Dictionary(HashMap<[u8; SAMPLES], u16>);

impl Dictionary {
    fn insert(&mut self, tile: [u8; SAMPLES]) -> (u16, u64, u64) {
        if tile.iter().all(|&value| value == tile[0]) {
            return (u16::from(tile[0]), 0, 0);
        }
        if let Some(&id) = self.0.get(&tile) {
            return (id, 0, 0);
        }
        if self.0.len() >= RESIDENT {
            return (u16::MAX, 0, SAMPLES as u64);
        }
        let id = (256 + self.0.len()) as u16;
        self.0.insert(tile, id);
        (id, SAMPLES as u64, 0)
    }
}

fn block(mask: &ass::Mask<'_>, x: u32, y: u32) -> [u8; SAMPLES] {
    let count = (mask.width() - x).min(EDGE) as usize;
    let mut tile = [0; SAMPLES];
    for dy in 0..(mask.height() - y).min(EDGE) {
        let start = (dy * EDGE) as usize;
        tile[start..start + count]
            .copy_from_slice(&mask.row(y + dy)[x as usize..x as usize + count]);
    }
    tile
}

pub fn profile(scene: &Composition, base: &Path, epoch: i64) -> Result<CoverageProfile> {
    let position = scene
        .layers
        .iter()
        .position(|layer| layer.kind == Kind::Visor);
    ensure!(
        position.is_some(),
        "The coverage profile requires a visor layer."
    );
    let mut ass = ass::open_track(
        &base.join(scene.layers[position.unwrap()].asset.as_deref().unwrap()),
        scene.width,
        scene.height,
    )?;
    let mut report = CoverageProfile {
        width: scene.width,
        height: scene.height,
        tile_epoch_frames: epoch,
        tile_epochs: 1,
        ..Default::default()
    };
    let mut sizes = vec![];
    let mut dictionary = Dictionary::default();
    let began = Instant::now();
    let mut next_epoch = epoch;
    for frame in 0..scene.frame_rate.frames(scene.duration) {
        let clock = scene.frame_rate.time(frame);
        let stage = Instant::now();
        let (changed, masks) = ass.frame(clock)?;
        report.libass_seconds += stage.elapsed().as_secs_f64();
        report.frames += 1;
        if changed == 0 {
            continue;
        }
        let actual: Vec<_> = masks.iter().map(|m| (m.width(), m.height())).collect();
        if changed == 1 && actual == sizes {
            continue;
        }
        sizes = actual;
        if epoch > 0 && frame >= next_epoch {
            dictionary.0.clear();
            next_epoch = frame + epoch;
            report.tile_epochs += 1;
        }
        let mut pixels = 0;
        let mut upload = 0;
        let stage = Instant::now();
        for mask in &masks {
            let bytes = u64::from(mask.width() * mask.height());
            pixels += bytes;
            *report
                .source_bytes_by_image_type
                .entry(mask.kind())
                .or_default() += bytes;
            let center = mask.y() + mask.height() as i32 / 2;
            let third = (center * 3 / scene.height as i32).clamp(0, 2) as usize;
            report.source_bytes_by_vertical_third[third] += bytes;
            for y in (0..mask.height()).step_by(EDGE as usize) {
                for x in (0..mask.width()).step_by(EDGE as usize) {
                    let (id, new, inline) = dictionary.insert(block(mask, x, y));
                    // Two-byte grid indices, and a four-byte reference for
                    // escaped blocks in the frame's inline data buffer.
                    let index = if id == u16::MAX { 6 } else { 2 };
                    report.tile_index_bytes += index;
                    report.new_tile_bytes += new;
                    report.inline_tile_bytes += inline;
                    upload += index + new + inline;
                }
            }
        }
        report.peak_resident_tiles = report.peak_resident_tiles.max(dictionary.0.len() as u64);
        report.tile_seconds += stage.elapsed().as_secs_f64();
        report.atlas_bytes += pixels;
        report.peak_atlas_frame_bytes = report.peak_atlas_frame_bytes.max(pixels);
        report.tile_bytes += upload;
        report.peak_tile_frame_bytes = report.peak_tile_frame_bytes.max(upload);
    }
    report.analysis_seconds = began.elapsed().as_secs_f64();
    Ok(report)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn tile_codes_preserve_every_alpha_byte() {
        let mut d = Dictionary::default();
        for alpha in 0..=u8::MAX {
            assert_eq!(d.insert([alpha; 64]), (alpha.into(), 0, 0));
        }
        let edge = std::array::from_fn(|p| (p * p) as u8);
        let (index, bytes, _) = d.insert(edge);
        assert_eq!((index, bytes), (256, 64));
        assert_eq!(d.insert(edge), (256, 0, 0));
        assert!(d.0.iter().any(|(tile, &id)| *tile == edge && id == index));
    }
}
