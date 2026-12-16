//! Exact 8 × 8 visor alpha blocks and persistent GPU reconstruction.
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
        self.insert_with_limit(tile, RESIDENT)
    }

    fn insert_with_limit(&mut self, tile: [u8; SAMPLES], limit: usize) -> (u16, u64, u64) {
        if tile == [tile[0]; SAMPLES] {
            return (u16::from(tile[0]), 0, 0);
        }
        if let Some(&id) = self.0.get(&tile) {
            return (id, 0, 0);
        }
        if self.0.len() >= limit {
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

const STREAM_BYTES: u64 = 20 * 1024 * 1024;
const SCRATCH_BYTES: u64 = 24 * 1024 * 1024;
pub const GPU_BYTES: u64 = STREAM_BYTES + SCRATCH_BYTES + (RESIDENT * SAMPLES) as u64;

#[derive(Default)]
pub struct Upload {
    pub bytes: u64,
    pub dictionary_bytes: u64,
    pub preparation_seconds: f64,
    pub dictionary_seconds: f64,
}

pub struct Decoder {
    pipeline: wgpu::ComputePipeline,
    binding: wgpu::BindGroup,
    stream: wgpu::Buffer,
    storage: wgpu::Buffer,
    scratch: wgpu::Buffer,
    dictionary: Dictionary,
    epoch: u64,
    updates: u64,
    resident_limit: usize,
}

impl Decoder {
    pub fn new(device: &wgpu::Device, epoch: u64, resident_limit: usize) -> Self {
        use wgpu::*;
        let buffer = |label, size, usage| {
            device.create_buffer(&BufferDescriptor {
                label: Some(label),
                size,
                usage: usage | BufferUsages::STORAGE,
                mapped_at_creation: false,
            })
        };
        let stream = buffer("Visor tile stream", STREAM_BYTES, BufferUsages::COPY_DST);
        let storage = buffer(
            "Visor resident tiles",
            (RESIDENT * SAMPLES) as u64,
            BufferUsages::COPY_DST,
        );
        let scratch = buffer("Decoded R8 rows", SCRATCH_BYTES, BufferUsages::COPY_SRC);
        let shader = device.create_shader_module(ShaderModuleDescriptor {
            label: Some("Visor alpha reconstruction"),
            source: ShaderSource::Wgsl(include_str!("tile_decode.wgsl").into()),
        });
        let pipeline = device.create_compute_pipeline(&ComputePipelineDescriptor {
            label: Some("Visor alpha reconstruction"),
            layout: None,
            module: &shader,
            entry_point: Some("decode"),
            compilation_options: Default::default(),
            cache: None,
        });
        let binding = device.create_bind_group(&BindGroupDescriptor {
            label: Some("Visor coverage transport"),
            layout: &pipeline.get_bind_group_layout(0),
            entries: &[
                BindGroupEntry {
                    binding: 0,
                    resource: stream.as_entire_binding(),
                },
                BindGroupEntry {
                    binding: 1,
                    resource: storage.as_entire_binding(),
                },
                BindGroupEntry {
                    binding: 2,
                    resource: scratch.as_entire_binding(),
                },
            ],
        });
        Self {
            pipeline,
            binding,
            stream,
            storage,
            scratch,
            dictionary: Dictionary::default(),
            epoch,
            updates: 0,
            resident_limit: resident_limit.min(RESIDENT),
        }
    }

    /// The caller can upload ordinary coverage if a frame exceeds the working
    /// set. Reconstructed pixels have the same atlas addresses as raw pixels.
    pub fn reconstruct(
        &mut self,
        masks: &[ass::Mask<'_>],
        slots: &[(u32, u32)],
        texture: &wgpu::Texture,
        queue: &wgpu::Queue,
        commands: &mut wgpu::CommandEncoder,
        queries: Option<&wgpu::QuerySet>,
    ) -> Option<Upload> {
        use wgpu::*;
        if masks.is_empty() {
            return Some(Upload::default());
        }
        let started = Instant::now();
        let mut words = vec![0u32; 4];
        let mut tiles = 0;
        let mut scratch_offset = 0;
        let mut max_tiles = 0;
        for mask in masks {
            let columns = mask.width().div_ceil(EDGE);
            let rows = mask.height().div_ceil(EDGE);
            let stride = (mask.width().div_ceil(256) * 256) / 4;
            words.extend([tiles, columns, rows, scratch_offset, stride]);
            tiles += columns * rows;
            scratch_offset += stride * rows * EDGE;
            max_tiles = max_tiles.max(columns * rows);
        }
        if u64::from(scratch_offset) * 4 > SCRATCH_BYTES || masks.len() > 16_384 {
            return None;
        }
        if self.epoch > 0 && self.updates.is_multiple_of(self.epoch) {
            self.dictionary.0.clear();
        }
        self.updates += 1;
        let first_tile = self.dictionary.0.len();
        let mut dictionary_updates = Vec::new();
        let mut grid = Vec::with_capacity(tiles as usize);
        let mut escapes: Vec<u32> = Vec::new();
        let mut inline: Vec<u8> = Vec::new();
        let mut blocks = Vec::with_capacity(tiles as usize);
        for mask in masks {
            for y in (0..mask.height()).step_by(EDGE as usize) {
                for x in (0..mask.width()).step_by(EDGE as usize) {
                    blocks.push(block(mask, x, y));
                }
            }
        }
        let dictionary_start = Instant::now();
        for tile in blocks {
            let (code, new, inline_bytes) =
                self.dictionary.insert_with_limit(tile, self.resident_limit);
            if new != 0 {
                dictionary_updates.extend_from_slice(&tile);
            }
            if inline_bytes != 0 {
                escapes.extend([grid.len() as u32, (inline.len() / SAMPLES) as u32]);
                inline.extend_from_slice(&tile);
            }
            grid.push(code);
        }
        let lookup = dictionary_start.elapsed().as_secs_f64();
        words[0] = words.len() as u32;
        words.extend(
            grid.chunks(2)
                .map(|p| u32::from(p[0]) | (u32::from(*p.get(1).unwrap_or(&0)) << 16)),
        );
        words[1] = words.len() as u32;
        words[2] = (escapes.len() / 2) as u32;
        words.extend(escapes);
        words[3] = words.len() as u32;
        let bytes = words.len() as u64 * 4 + inline.len() as u64;
        if bytes > STREAM_BYTES {
            self.dictionary.0.clear();
            return None;
        }
        queue.write_buffer(&self.stream, 0, bytemuck::cast_slice(&words));
        if !inline.is_empty() {
            queue.write_buffer(&self.stream, words.len() as u64 * 4, &inline);
        }
        if !dictionary_updates.is_empty() {
            queue.write_buffer(
                &self.storage,
                (first_tile * SAMPLES) as u64,
                &dictionary_updates,
            );
        }
        {
            let mut pass = commands.begin_compute_pass(&ComputePassDescriptor {
                label: Some("Reconstruct visor R8 coverage"),
                timestamp_writes: queries.map(|query_set| ComputePassTimestampWrites {
                    query_set,
                    beginning_of_pass_write_index: Some(0),
                    end_of_pass_write_index: Some(1),
                }),
            });
            pass.set_pipeline(&self.pipeline);
            pass.set_bind_group(0, &self.binding, &[]);
            pass.dispatch_workgroups(max_tiles.div_ceil(32), masks.len() as u32, 1);
        }
        for ((mask, &(x, y)), desc) in masks.iter().zip(slots).zip(words[4..].chunks_exact(5)) {
            commands.copy_buffer_to_texture(
                TexelCopyBufferInfo {
                    buffer: &self.scratch,
                    layout: TexelCopyBufferLayout {
                        offset: u64::from(desc[3]) * 4,
                        bytes_per_row: Some(desc[4] * 4),
                        rows_per_image: None,
                    },
                },
                TexelCopyTextureInfo {
                    texture,
                    mip_level: 0,
                    origin: Origin3d { x, y, z: 0 },
                    aspect: TextureAspect::All,
                },
                Extent3d {
                    width: mask.width(),
                    height: mask.height(),
                    depth_or_array_layers: 1,
                },
            );
        }
        let dictionary_bytes = dictionary_updates.len() as u64;
        Some(Upload {
            bytes: bytes + dictionary_bytes,
            dictionary_bytes,
            preparation_seconds: started.elapsed().as_secs_f64(),
            dictionary_seconds: lookup,
        })
    }
}
