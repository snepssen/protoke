//! The stage: effects drawn one after another in 16-bit linear light, over an artwork or behind a character.
//!
//! What moves when is decided before a song is drawn, and stands in its score. This only draws.
mod score;
pub mod shaders;

use crate::gpu::Surface;
use anyhow::{Context, Result, bail, ensure};
use bytemuck::{Pod, Zeroable};
use score::Score;
use serde::Deserialize;
use std::{collections::HashMap, path::Path};
use wgpu::*;

const LIGHT: TextureFormat = TextureFormat::Rgba16Float;
const ADD: BlendState = BlendState {
    color: BlendComponent {
        src_factor: BlendFactor::One,
        dst_factor: BlendFactor::OneMinusSrcAlpha,
        operation: BlendOperation::Add,
    },
    alpha: BlendComponent::OVER,
};

/// `stage` of a composition.
#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Doc {
    pub score: String,
    pub effects: Vec<EffectDoc>,
    pub colours: Vec<[f32; 3]>,
    /// Further sets of colours, and the track that moves between them: 0 is `colours`, 1 the first of these.
    #[serde(default)]
    pub moods: Vec<Vec<[f32; 3]>>,
    pub mood: Option<String>,
    /// Tracks that carry the character across the picture, as fractions of it.
    pub cast_x: Option<String>,
    pub cast_y: Option<String>,
    /// The artwork at the size of the picture, how far its parts may move, and its subject and lettering.
    pub art: Option<String>,
    pub regions: Option<String>,
    pub matte: Option<String>,
    /// Where the artwork is written on. Effects that bend all of it leave this still.
    pub letters: Option<String>,
    /// The second of the song at which the stage's own clock starts.
    #[serde(default)]
    pub clock: f64,
    /// The layers below the first equaliser, character or text are the picture the effects begin with, in place of `art`.
    #[serde(default)]
    pub backdrop: bool,
}

#[derive(Clone, Deserialize)]
pub struct EffectDoc {
    pub effect: String,
    #[serde(default)]
    pub values: HashMap<String, f32>,
    #[serde(default)]
    pub tracks: HashMap<String, String>,
    pub events: Option<String>,
    /// Factors for some values, constant or not. Somebody turns these, and no score is made again for them.
    #[serde(default)]
    pub scale: HashMap<String, f32>,
    /// A score of its own, where it does not follow the stage's.
    pub score: Option<String>,
}

impl Doc {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            (1..=32).contains(&self.effects.len())
                && self.moods.len() <= 8
                && std::iter::once(&self.colours).chain(&self.moods).all(|set| {
                    set.len() == shaders::COLOURS && set.iter().flatten().all(|c| (0. ..=16.).contains(c))
                })
                && self.clock.is_finite()
                && !self.score.is_empty(),
            "The stage of this composition is invalid."
        );
        for item in &self.effects {
            let effect = shaders::effect(&item.effect)
                .with_context(|| format!("Unknown stage effect {}.", item.effect))?;
            let known = |name: &String| effect.params.iter().any(|(own, _)| own == name);
            ensure!(
                item.values.keys().all(known)
                    && item.tracks.keys().all(known)
                    && item.scale.keys().all(known)
                    && item.scale.values().all(|v| v.is_finite())
                    && item.values.values().all(|v| v.is_finite()),
                "The stage effect {} was given something it does not have.",
                item.effect
            );
        }
        Ok(())
    }
}

#[derive(Clone, Copy, Pod, Zeroable)]
#[repr(C)]
struct Uniform {
    size: [f32; 2],
    time: f32,
    seed: f32,
    full: [f32; 2],
    frame: f32,
    beat: f32,
    pal: [[f32; 4]; shaders::COLOURS],
    p: [f32; shaders::PARAMS],
    ev: [[f32; 4]; shaders::EVENTS],
}

struct Pass {
    pipeline: RenderPipeline,
    uniform: Buffer,
    out: Option<String>,
    scale: f32,
    inputs: Vec<String>,
}

struct Effect {
    doc: EffectDoc,
    score: Option<Score>,
    params: Vec<(String, f32)>,
    passes: Vec<Pass>,
    particles: u32,
}

/// The pictures a frame is made in, at the size it is drawn at.
struct Room {
    size: (u32, u32),
    light: [TextureView; 2],
    /// By effect and name.
    parts: HashMap<(usize, String), (TextureView, (u32, u32))>,
}

pub struct Stage {
    doc: Doc,
    score: Score,
    layout: BindGroupLayout,
    clamp: Sampler,
    wrap: Sampler,
    begin: RenderPipeline,
    finish: RenderPipeline,
    uniform: Buffer,
    effects: Vec<Effect>,
    black: TextureView,
    art: Option<TextureView>,
    regions: Option<TextureView>,
    matte: Option<TextureView>,
    letters: Option<TextureView>,
    noise: TextureView,
    room: Option<Room>,
}

fn picture(device: &Device, (w, h): (u32, u32), format: TextureFormat) -> (Texture, TextureView) {
    let texture = device.create_texture(&TextureDescriptor {
        label: Some("Stage"),
        size: Extent3d {
            width: w,
            height: h,
            depth_or_array_layers: 1,
        },
        mip_level_count: 1,
        sample_count: 1,
        dimension: TextureDimension::D2,
        format,
        usage: TextureUsages::RENDER_ATTACHMENT
            | TextureUsages::TEXTURE_BINDING
            | TextureUsages::COPY_DST,
        view_formats: &[],
    });
    let view = texture.create_view(&Default::default());
    (texture, view)
}

fn upload(device: &Device, queue: &Queue, size: (u32, u32), data: &[u8]) -> TextureView {
    let (texture, view) = picture(device, size, TextureFormat::Rgba8Unorm);
    queue.write_texture(
        texture.as_image_copy(),
        data,
        TexelCopyBufferLayout {
            offset: 0,
            bytes_per_row: Some(size.0 * 4),
            rows_per_image: Some(size.1),
        },
        texture.size(),
    );
    view
}

impl Stage {
    pub fn new(device: &Device, queue: &Queue, doc: &Doc, base: &Path, output: TextureFormat) -> Result<Self> {
        doc.validate()?;
        let score = Score::open(&base.join(&doc.score))?;
        for name in [&doc.mood, &doc.cast_x, &doc.cast_y].into_iter().flatten() {
            ensure!(score.has(name), "The score has no track {name}.");
        }
        let texture = |binding| BindGroupLayoutEntry {
            binding,
            visibility: ShaderStages::VERTEX_FRAGMENT,
            ty: BindingType::Texture {
                sample_type: TextureSampleType::Float { filterable: true },
                view_dimension: TextureViewDimension::D2,
                multisampled: false,
            },
            count: None,
        };
        let sampling = |binding| BindGroupLayoutEntry {
            binding,
            visibility: ShaderStages::VERTEX_FRAGMENT,
            ty: BindingType::Sampler(SamplerBindingType::Filtering),
            count: None,
        };
        let mut entries = vec![
            BindGroupLayoutEntry {
                binding: 0,
                visibility: ShaderStages::VERTEX_FRAGMENT,
                ty: BindingType::Buffer {
                    ty: BufferBindingType::Uniform,
                    has_dynamic_offset: false,
                    min_binding_size: BufferSize::new(size_of::<Uniform>() as u64),
                },
                count: None,
            },
            sampling(1),
            sampling(2),
        ];
        entries.extend((3..14).map(texture));
        let layout = device.create_bind_group_layout(&BindGroupLayoutDescriptor {
            label: Some("Stage"),
            entries: &entries,
        });
        let shared = device.create_pipeline_layout(&PipelineLayoutDescriptor {
            label: Some("Stage"),
            bind_group_layouts: &[&layout],
            push_constant_ranges: &[],
        });
        let build = |name: &str, code: &str, vertex: &str, fragment: &str, format, blend| {
            let module = device.create_shader_module(ShaderModuleDescriptor {
                label: Some(name),
                source: ShaderSource::Wgsl(code.into()),
            });
            device.create_render_pipeline(&RenderPipelineDescriptor {
                label: Some(name),
                layout: Some(&shared),
                vertex: VertexState {
                    module: &module,
                    entry_point: Some(vertex),
                    compilation_options: Default::default(),
                    buffers: &[],
                },
                primitive: PrimitiveState {
                    topology: if vertex == "screen" {
                        PrimitiveTopology::TriangleList
                    } else {
                        PrimitiveTopology::TriangleStrip
                    },
                    ..Default::default()
                },
                depth_stencil: None,
                multisample: Default::default(),
                fragment: Some(FragmentState {
                    module: &module,
                    entry_point: Some(fragment),
                    compilation_options: Default::default(),
                    targets: &[Some(ColorTargetState {
                        format,
                        blend,
                        write_mask: ColorWrites::ALL,
                    })],
                }),
                multiview: None,
                cache: None,
            })
        };
        let uniform = || {
            device.create_buffer(&BufferDescriptor {
                label: Some("Stage values"),
                size: size_of::<Uniform>() as u64,
                usage: BufferUsages::UNIFORM | BufferUsages::COPY_DST,
                mapped_at_creation: false,
            })
        };
        let mut effects = vec![];
        let mut made = HashMap::<String, Vec<RenderPipeline>>::new();
        for item in &doc.effects {
            let effect = shaders::effect(&item.effect).expect("checked");
            let pipelines = made.entry(item.effect.clone()).or_insert_with(|| {
                if effect.particles > 0 {
                    return vec![build(&item.effect, &effect.code, "dots", "dotted", LIGHT, Some(ADD))];
                }
                (0..effect.passes.len())
                    .map(|k| build(&item.effect, &effect.code, "screen", &format!("stage{k}"), LIGHT, None))
                    .collect()
            });
            let own = item.score.as_ref().map(|path| Score::open(&base.join(path))).transpose()?;
            for name in item.tracks.values() {
                ensure!(own.as_ref().unwrap_or(&score).has(name), "The score has no track {name}.");
            }
            let passes = if effect.particles > 0 { vec![Default::default()] } else { effect.passes };
            effects.push(Effect {
                doc: item.clone(),
                score: own,
                params: effect.params,
                particles: effect.particles,
                passes: passes
                    .into_iter()
                    .zip(pipelines.iter())
                    .map(|(pass, pipeline)| Pass {
                        pipeline: pipeline.clone(),
                        uniform: uniform(),
                        out: pass.out,
                        scale: pass.scale,
                        inputs: pass.inputs,
                    })
                    .collect(),
            });
        }
        let open = |path: &Option<String>| -> Result<Option<TextureView>> {
            let Some(path) = path else { return Ok(None) };
            let path = base.join(path);
            let mut reader = image::ImageReader::open(&path)
                .with_context(|| format!("Opening {}", path.display()))?
                .with_guessed_format()?;
            let mut limits = image::Limits::default();
            limits.max_image_width = Some(4096);
            limits.max_image_height = Some(4096);
            limits.max_alloc = Some(96 * 1024 * 1024);
            reader.limits(limits);
            let image = reader.decode()?.to_rgba8();
            Ok(Some(upload(device, queue, image.dimensions(), image.as_raw())))
        };
        let sampler = |mode| {
            device.create_sampler(&SamplerDescriptor {
                address_mode_u: mode,
                address_mode_v: mode,
                mag_filter: FilterMode::Linear,
                min_filter: FilterMode::Linear,
                ..Default::default()
            })
        };
        Ok(Self {
            art: open(&doc.art)?,
            regions: open(&doc.regions)?,
            matte: open(&doc.matte)?,
            letters: open(&doc.letters)?,
            black: upload(device, queue, (1, 1), &[0, 0, 0, 255]),
            noise: upload(device, queue, (16, 16), &shaders::lattice(score.seed + 7)),
            begin: build("begin", &shaders::begin(), "screen", "begin", LIGHT, None),
            finish: build("finish", &shaders::finish(), "screen", "finish", output, None),
            uniform: uniform(),
            clamp: sampler(AddressMode::ClampToEdge),
            wrap: sampler(AddressMode::Repeat),
            doc: doc.clone(),
            score,
            layout,
            effects,
            room: None,
        })
    }

    fn track(&self, name: &Option<String>, now: i64) -> f32 {
        name.as_ref().map_or(0., |name| self.score.at(name, now))
    }

    /// Where the character stands at a time, away from its own place.
    pub fn cast(&self, now: i64) -> [f32; 2] {
        [self.track(&self.doc.cast_x, now), self.track(&self.doc.cast_y, now)]
    }

    fn room(&mut self, device: &Device, size: (u32, u32)) {
        if self.room.as_ref().is_some_and(|room| room.size == size) {
            return;
        }
        let mut parts = HashMap::new();
        for (i, effect) in self.effects.iter().enumerate() {
            for pass in &effect.passes {
                let Some(name) = &pass.out else { continue };
                let part = shaders::scaled(size, pass.scale);
                parts.insert((i, name.clone()), (picture(device, part, LIGHT).1, part));
            }
        }
        self.room = Some(Room {
            size,
            light: [picture(device, size, LIGHT).1, picture(device, size, LIGHT).1],
            parts,
        });
    }

    /// Draws one frame into `target`: the stage, the character where the effects put it, and the lyrics over it all.
    pub fn draw(
        &mut self,
        device: &Device,
        queue: &Queue,
        commands: &mut CommandEncoder,
        now: i64,
        face: &TextureView,
        lyric: &TextureView,
        backdrop: Option<&TextureView>,
        target: &Surface,
        queries: Option<&QuerySet>,
    ) -> Result<()> {
        let size = (target.area[2].round().max(1.) as u32, target.area[3].round().max(1.) as u32);
        self.room(device, size);
        let room = self.room.as_ref().unwrap();
        let time = now as f64 / 1e6;
        let full = [size.0 as f32, size.1 as f32];
        let mut pal = [[0., 0., 0., 1.]; shaders::COLOURS];
        // Between two sets of colours, part of each.
        let set = |i: usize| if i == 0 { &self.doc.colours } else { &self.doc.moods[i.min(self.doc.moods.len()) - 1] };
        let last = self.doc.moods.len();
        let mood = self.track(&self.doc.mood, now).clamp(0., last as f32);
        let (first, second, part) = (set(mood as usize), set((mood as usize + 1).min(last)), mood.fract());
        for ((slot, a), b) in pal.iter_mut().zip(first).zip(second) {
            for c in 0..3 {
                slot[c] = a[c] + (b[c] - a[c]) * part;
            }
        }
        let base = Uniform {
            size: full,
            time: (time - self.doc.clock) as f32,
            seed: self.score.seed as f32,
            full,
            frame: 0.,
            beat: 0.,
            pal,
            p: [0.; shaders::PARAMS],
            ev: [[-1e6, 0., 0., 0.]; shaders::EVENTS],
        };
        queue.write_buffer(&self.uniform, 0, bytemuck::bytes_of(&base));
        let bind = |uniform: &Buffer, source: &TextureView, named: [&TextureView; 3]| {
            let view = |binding, v| BindGroupEntry {
                binding,
                resource: BindingResource::TextureView(v),
            };
            let black = &self.black;
            device.create_bind_group(&BindGroupDescriptor {
                label: None,
                layout: &self.layout,
                entries: &[
                    BindGroupEntry {
                        binding: 0,
                        resource: uniform.as_entire_binding(),
                    },
                    BindGroupEntry {
                        binding: 1,
                        resource: BindingResource::Sampler(&self.clamp),
                    },
                    BindGroupEntry {
                        binding: 2,
                        resource: BindingResource::Sampler(&self.wrap),
                    },
                    view(3, source),
                    view(4, backdrop.or(self.art.as_ref()).unwrap_or(black)),
                    view(5, self.regions.as_ref().unwrap_or(black)),
                    view(6, self.matte.as_ref().unwrap_or(black)),
                    view(7, &self.noise),
                    view(8, face),
                    view(9, lyric),
                    view(10, named[0]),
                    view(11, named[1]),
                    view(12, named[2]),
                    view(13, self.letters.as_ref().unwrap_or(black)),
                ],
            })
        };
        let mut started = false;
        let mut paint = |pipeline: &RenderPipeline, group: &BindGroup, view: &TextureView, keep: bool, dots: u32, area: Option<[f32; 4]>| {
            // The first pass starts the clock and the last one stops it.
            let first = !std::mem::replace(&mut started, true);
            let writes = queries.filter(|_| first || area.is_some()).map(|query_set| {
                RenderPassTimestampWrites {
                    query_set,
                    beginning_of_pass_write_index: first.then_some(2),
                    end_of_pass_write_index: area.map(|_| 3),
                }
            });
            let mut pass = commands.begin_render_pass(&RenderPassDescriptor {
                label: Some("Stage"),
                timestamp_writes: writes,
                color_attachments: &[Some(RenderPassColorAttachment {
                    view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: Operations {
                        load: if keep { LoadOp::Load } else { LoadOp::Clear(Color::BLACK) },
                        store: StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            if let Some([x, y, w, h]) = area {
                pass.set_viewport(x, y, w, h, 0., 1.);
            }
            pass.set_pipeline(pipeline);
            pass.set_bind_group(0, group, &[]);
            if dots > 0 {
                pass.draw(0..4, 0..dots);
            } else {
                pass.draw(0..3, 0..1);
            }
        };
        let none = [&self.black; 3];
        let mut live = 0;
        paint(&self.begin, &bind(&self.uniform, &self.black, none), &room.light[live], false, 0, None);
        for (i, effect) in self.effects.iter().enumerate() {
            let mut own = base;
            let score = effect.score.as_ref().unwrap_or(&self.score);
            for (slot, (name, standard)) in own.p.iter_mut().zip(&effect.params) {
                *slot = match effect.doc.tracks.get(name) {
                    Some(track) => score.at(track, now),
                    None => effect.doc.values.get(name).copied().unwrap_or(*standard),
                } * effect.doc.scale.get(name).copied().unwrap_or(1.);
            }
            // An effect that gives nothing now costs nothing.
            if effect.params.iter().zip(own.p).any(|((name, _), v)| name == "gain" && v <= 0.) {
                continue;
            }
            if let Some(events) = &effect.doc.events {
                for (slot, event) in own.ev.iter_mut().zip(score.latest(events, time)) {
                    *slot = [(f64::from(event[0]) - self.doc.clock) as f32, event[1], event[2], event[3]];
                }
            }
            for pass in &effect.passes {
                let out = pass.out.as_ref().map(|name| &room.parts[&(i, name.clone())]);
                let (w, h) = out.map_or(size, |(_, size)| *size);
                own.size = [w as f32, h as f32];
                queue.write_buffer(&pass.uniform, 0, bytemuck::bytes_of(&own));
                let mut named = none;
                for (slot, name) in named.iter_mut().zip(&pass.inputs) {
                    let Some((view, _)) = room.parts.get(&(i, name.clone())) else {
                        bail!("{}: no picture {name}", effect.doc.effect);
                    };
                    *slot = view;
                }
                if effect.particles > 0 {
                    let group = bind(&pass.uniform, &room.light[1 - live], named);
                    paint(&pass.pipeline, &group, &room.light[live], true, effect.particles, None);
                    continue;
                }
                let group = bind(&pass.uniform, &room.light[live], named);
                if let Some((view, _)) = out {
                    paint(&pass.pipeline, &group, view, false, 0, None);
                } else {
                    paint(&pass.pipeline, &group, &room.light[1 - live], false, 0, None);
                    live = 1 - live;
                }
            }
        }
        let group = bind(&self.uniform, &room.light[live], none);
        paint(&self.finish, &group, target.view, false, 0, Some(target.area));
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn doc(effect: &str) -> Doc {
        let colours = vec![[1f32; 3]; shaders::COLOURS];
        serde_json::from_value(serde_json::json!({"score": "a.json", "effects": [serde_json::from_str::<serde_json::Value>(effect).unwrap()], "colours": colours})).unwrap()
    }

    #[test]
    fn every_effect_is_known_and_checks_what_it_is_given() {
        for (name, _) in shaders::EFFECTS {
            let effect = shaders::effect(name).unwrap();
            let bare = effect.code.lines().any(|line| line.split("//").next().unwrap().contains("P."));
            assert!(!bare, "{name} has a value without a place");
            assert!(doc(&format!(r#"{{"effect":"{name}"}}"#)).validate().is_ok());
        }
        assert!(doc(r#"{"effect":"nothing"}"#).validate().is_err());
        assert!(doc(r#"{"effect":"bloom","values":{"amount":0.3}}"#).validate().is_ok());
        assert!(doc(r#"{"effect":"bloom","values":{"colour":0.3}}"#).validate().is_err());
        assert!(doc(r#"{"effect":"bloom","tracks":{"colour":"a"}}"#).validate().is_err());
    }

    #[test]
    fn colours_have_all_their_places() {
        let mut bad = doc(r#"{"effect":"bloom"}"#);
        bad.colours.pop();
        assert!(bad.validate().is_err());
        let mut more = doc(r#"{"effect":"bloom"}"#);
        more.moods = vec![vec![[0.5; 3]; shaders::COLOURS]];
        assert!(more.validate().is_ok());
        more.moods[0][3][1] = f32::NAN;
        assert!(more.validate().is_err());
    }
}
