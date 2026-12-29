use crate::{
    ass,
    composition::{Composition, Kind, Quad},
    stage, tiles, visor,
};
use anyhow::{Context, Result, bail, ensure};
use serde::Serialize;
use std::{
    collections::HashMap,
    io::Write,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, mpsc},
    time::{Duration, Instant},
};
use wgpu::*;

const SIDE: u32 = 4096;
const MAX_TEXTURE_BYTES: u64 = 256 * 1024 * 1024;
const MAX_QUADS: usize = 16_384;
const OUTPUT: TextureFormat = TextureFormat::Bgra8Unorm;
type Fault = Arc<Mutex<Option<String>>>;

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AdapterReport {
    id: usize,
    name: String,
    backend: String,
    device_type: String,
    driver: String,
    driver_info: String,
    vendor: u32,
    device: u32,
    software: bool,
    max_texture: u32,
}

pub struct Devices {
    _instance: Instance,
    adapters: Vec<Adapter>,
}

impl Devices {
    pub fn new() -> Self {
        let backends = if cfg!(target_os = "macos") {
            Backends::METAL
        } else if cfg!(target_os = "windows") {
            Backends::DX12 | Backends::VULKAN
        } else {
            Backends::VULKAN
        };
        let instance = Instance::new(&InstanceDescriptor {
            backends,
            ..Default::default()
        });
        let mut adapters = instance.enumerate_adapters(backends);
        adapters.sort_by_key(|adapter| {
            let info = adapter.get_info();
            let vendor_rank = match info.device_type {
                DeviceType::DiscreteGpu => 0,
                DeviceType::IntegratedGpu => 1,
                DeviceType::VirtualGpu => 2,
                DeviceType::Other => 3,
                DeviceType::Cpu => 4,
            };
            (
                vendor_rank,
                info.backend != Backend::Dx12,
                info.vendor,
                info.device,
                info.name,
            )
        });
        Self {
            _instance: instance,
            adapters,
        }
    }

    pub fn reports(&self) -> Vec<AdapterReport> {
        self.adapters
            .iter()
            .enumerate()
            .map(|(id, item)| {
                let info = item.get_info();
                AdapterReport {
                    id,
                    name: info.name,
                    backend: format!("{:?}", info.backend),
                    device_type: format!("{:?}", info.device_type),
                    driver: info.driver,
                    driver_info: info.driver_info,
                    vendor: info.vendor,
                    device: info.device,
                    software: info.device_type == DeviceType::Cpu,
                    max_texture: item.limits().max_texture_dimension_2d,
                }
            })
            .collect()
    }

    pub fn choose(
        &self,
        id: Option<usize>,
        software: bool,
    ) -> Result<(Device, Queue, AdapterReport)> {
        self.choose_with_timing(id, software, false)
    }

    fn choose_with_timing(
        &self,
        id: Option<usize>,
        software: bool,
        timing: bool,
    ) -> Result<(Device, Queue, AdapterReport)> {
        let reports = self.reports();
        if let Some(request) = id {
            ensure!(
                request < reports.len(),
                "GPU adapter {request} is unavailable."
            );
        }
        let mut failure = None;
        for report in reports {
            if id.is_some_and(|id| id != report.id)
                || (!software && report.software)
                || report.max_texture < SIDE
            {
                continue;
            }
            let adapter = &self.adapters[report.id];
            let features = if timing {
                adapter.features() & Features::TIMESTAMP_QUERY
            } else {
                Features::empty()
            };
            let request = DeviceDescriptor {
                label: Some("Protoke"),
                required_features: features,
                required_limits: Limits {
                    max_texture_dimension_2d: SIDE,
                    ..Limits::downlevel_defaults()
                },
                ..Default::default()
            };
            match pollster::block_on(adapter.request_device(&request)) {
                Ok((device, queue)) => return Ok((device, queue, report)),
                Err(err) => failure = Some(err.to_string()),
            }
        }
        bail!("No suitable WebGPU device initialised. {}", failure.as_deref().unwrap_or(
            "Use --list-devices to inspect adapters. Software adapters require --allow-software."))
    }
}

/// Where a frame goes: a picture, and the part of it that the composition fills, in pixels.
pub struct Surface<'a> {
    pub view: &'a TextureView,
    pub area: [f32; 4],
}

struct Sampled {
    texture: Texture,
    binding: BindGroup,
}

struct Gpu {
    device: Device,
    queue: Queue,
    sampler: Sampler,
    textures: BindGroupLayout,
    uniforms: BindGroupLayout,
    pipeline: RenderPipeline,
    visor: BindGroupLayout,
    visor_pipeline: RenderPipeline,
    fault: Fault,
}

impl Gpu {
    fn new(device: Device, queue: Queue) -> Self {
        let fault: Fault = Default::default();
        let log = fault.clone();
        device.on_uncaptured_error(Arc::new(move |err: Error| {
            *log.lock().unwrap() = Some(err.to_string());
        }));
        let log = fault.clone();
        device.set_device_lost_callback(move |reason, message| {
            *log.lock().unwrap() = Some(format!("GPU device lost ({reason:?}): {message}"));
        });
        let textures = device.create_bind_group_layout(&BindGroupLayoutDescriptor {
            label: Some("Layer texture"),
            entries: &[
                BindGroupLayoutEntry {
                    binding: 0,
                    visibility: ShaderStages::FRAGMENT,
                    ty: BindingType::Texture {
                        sample_type: TextureSampleType::Float { filterable: true },
                        view_dimension: TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                BindGroupLayoutEntry {
                    binding: 1,
                    visibility: ShaderStages::FRAGMENT,
                    ty: BindingType::Sampler(SamplerBindingType::Filtering),
                    count: None,
                },
            ],
        });
        let uniforms = device.create_bind_group_layout(&BindGroupLayoutDescriptor {
            label: Some("Layer uniforms"),
            entries: &[BindGroupLayoutEntry {
                binding: 0,
                visibility: ShaderStages::VERTEX_FRAGMENT,
                ty: BindingType::Buffer {
                    ty: BufferBindingType::Uniform,
                    has_dynamic_offset: false,
                    min_binding_size: BufferSize::new(32),
                },
                count: None,
            }],
        });
        let sampler = device.create_sampler(&SamplerDescriptor {
            mag_filter: FilterMode::Linear,
            min_filter: FilterMode::Linear,
            ..Default::default()
        });
        let shader = device.create_shader_module(ShaderModuleDescriptor {
            label: Some("Protoke effects"),
            source: ShaderSource::Wgsl(include_str!("effects.wgsl").into()),
        });
        let layout = device.create_pipeline_layout(&PipelineLayoutDescriptor {
            label: Some("Composition pipeline"),
            bind_group_layouts: &[&textures, &uniforms],
            push_constant_ranges: &[],
        });
        let attributes = vertex_attr_array![0 => Float32x4, 1 => Float32x4, 2 => Float32x4,
            3 => Float32x4, 4 => Float32x4, 5 => Float32x4, 6 => Float32x4];
        let vertices = [VertexBufferLayout {
            array_stride: std::mem::size_of::<Quad>() as u64,
            step_mode: VertexStepMode::Instance,
            attributes: &attributes,
        }];
        let build = |layout: &PipelineLayout, paint| device.create_render_pipeline(&RenderPipelineDescriptor {
            label: Some("Protoke compositor"),
            layout: Some(layout),
            vertex: VertexState {
                module: &shader,
                entry_point: Some("quad"),
                compilation_options: Default::default(),
                buffers: &vertices,
            },
            primitive: PrimitiveState {
                topology: PrimitiveTopology::TriangleStrip,
                ..Default::default()
            },
            depth_stencil: None,
            multisample: Default::default(),
            fragment: Some(FragmentState {
                module: &shader,
                entry_point: Some(paint),
                compilation_options: Default::default(),
                targets: &[Some(ColorTargetState {
                    format: OUTPUT,
                    blend: Some(BlendState::ALPHA_BLENDING),
                    write_mask: ColorWrites::ALL,
                })],
            }),
            multiview: None,
            cache: None,
        });
        let pipeline = build(&layout, "paint");
        let entry = |binding, ty, size| BindGroupLayoutEntry {
            binding,
            visibility: ShaderStages::FRAGMENT,
            ty: BindingType::Buffer {
                ty,
                has_dynamic_offset: false,
                min_binding_size: BufferSize::new(size),
            },
            count: None,
        };
        let visor = device.create_bind_group_layout(&BindGroupLayoutDescriptor {
            label: Some("Curved visor"),
            entries: &[
                entry(
                    0,
                    BufferBindingType::Uniform,
                    std::mem::size_of::<visor::Light>() as u64,
                ),
                entry(1, BufferBindingType::Storage { read_only: true }, 4),
            ],
        });
        let layout = device.create_pipeline_layout(&PipelineLayoutDescriptor {
            label: Some("Curved visor pipeline"),
            bind_group_layouts: &[&textures, &uniforms, &visor],
            push_constant_ranges: &[],
        });
        let visor_pipeline = build(&layout, "paint_visor");
        Self {
            device,
            queue,
            sampler,
            textures,
            uniforms,
            pipeline,
            visor,
            visor_pipeline,
            fault,
        }
    }

    fn error(&self) -> Result<()> {
        if let Some(reason) = self.fault.lock().unwrap().as_ref() {
            bail!("WebGPU error: {reason}");
        }
        Ok(())
    }

    fn texture(&self, label: &str, width: u32, height: u32, format: TextureFormat) -> Sampled {
        let texture = self.device.create_texture(&TextureDescriptor {
            label: Some(label),
            size: extent(width, height),
            mip_level_count: 1,
            sample_count: 1,
            dimension: TextureDimension::D2,
            format,
            usage: TextureUsages::TEXTURE_BINDING | TextureUsages::COPY_DST,
            view_formats: &[],
        });
        let view = texture.create_view(&Default::default());
        let binding = self.device.create_bind_group(&BindGroupDescriptor {
            label: Some(label),
            layout: &self.textures,
            entries: &[
                BindGroupEntry {
                    binding: 0,
                    resource: BindingResource::TextureView(&view),
                },
                BindGroupEntry {
                    binding: 1,
                    resource: BindingResource::Sampler(&self.sampler),
                },
            ],
        });
        Sampled { texture, binding }
    }

    fn upload(&self, dst: &Texture, origin: Origin3d, size: Extent3d, stride: u32, data: &[u8]) {
        self.queue.write_texture(
            TexelCopyTextureInfo {
                texture: dst,
                origin,
                mip_level: 0,
                aspect: TextureAspect::All,
            },
            data,
            TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(stride),
                rows_per_image: Some(size.height),
            },
            size,
        );
    }
}

fn extent(width: u32, height: u32) -> Extent3d {
    Extent3d {
        width,
        height,
        depth_or_array_layers: 1,
    }
}

#[derive(Default)]
struct Atlas {
    texture: Option<Sampled>,
    quads: Vec<Quad>,
    sizes: Vec<(u32, u32)>,
    scratch: Vec<u8>,
}
struct Coverage {
    ass: ass::Ass,
    atlas: Atlas,
    tiles: Option<tiles::Decoder>,
}

impl Coverage {
    fn update(
        &mut self,
        gpu: &Gpu,
        time: i64,
        dimensions: (u32, u32),
        metrics: &mut Metrics,
        commands: &mut CommandEncoder,
        queries: Option<&QuerySet>,
    ) -> Result<u64> {
        let began = Instant::now();
        let (changed, masks) = self.ass.frame(time)?;
        metrics.raster_seconds += began.elapsed().as_secs_f64();
        let atlas = &mut self.atlas;
        if changed == 0 && atlas.texture.is_some() {
            return Ok(0);
        }
        let sizes: Vec<_> = masks.iter().map(|m| (m.width(), m.height())).collect();
        let mut x = 0;
        let mut y = 0;
        let mut row = 0;
        let slots: Vec<_> = sizes
            .iter()
            .map(|&(w, h)| {
                if x + w > SIDE {
                    x = 0;
                    y += row;
                    row = 0;
                }
                let slot = (x, y);
                x += w;
                row = row.max(h);
                slot
            })
            .collect();
        let required = y + row;
        ensure!(
            required <= SIDE,
            "Subtitle coverage exceeds its atlas budget."
        );
        let old_height = atlas.texture.as_ref().map_or(0, |t| t.texture.height());
        let grow = old_height < required;
        if grow {
            let height = (2 * required).clamp(128, SIDE);
            let extra = u64::from(SIDE * (height - old_height));
            ensure!(
                metrics.asset_and_atlas_bytes + extra <= MAX_TEXTURE_BYTES,
                "Composition textures exceed 256 MiB."
            );
            metrics.asset_and_atlas_bytes += extra;
            atlas.texture = Some(gpu.texture("Coverage", SIDE, height, TextureFormat::R8Unorm));
        }
        let upload = grow || changed != 1 || sizes != atlas.sizes;
        atlas.sizes = sizes;
        atlas.quads.clear();
        let Some(texture) = &atlas.texture else {
            return Ok(0);
        };
        let mut raw = upload;
        let mut bytes = 0;
        if let Some(decoder) = &mut self.tiles
            && upload
        {
            if let Some(result) = decoder.reconstruct(
                &masks,
                &slots,
                &texture.texture,
                &gpu.queue,
                commands,
                queries,
            ) {
                raw = false;
                bytes = result.bytes;
                metrics.tile_upload_bytes += result.bytes;
                metrics.tile_dictionary_upload_bytes += result.dictionary_bytes;
                metrics.tile_preparation_seconds += result.preparation_seconds;
                metrics.tile_dictionary_seconds += result.dictionary_seconds;
            } else {
                metrics.tile_atlas_fallbacks += 1;
            }
        }
        let (width, height) = (dimensions.0 as f32, dimensions.1 as f32);
        for (mask, (x, y)) in masks.iter().zip(slots) {
            let (w, h) = (mask.width(), mask.height());
            if raw {
                atlas.scratch.clear();
                atlas.scratch.reserve((w * h) as usize);
                for line in 0..h {
                    atlas.scratch.extend_from_slice(mask.row(line));
                }
                gpu.upload(
                    &texture.texture,
                    Origin3d { x, y, z: 0 },
                    extent(w, h),
                    w,
                    &atlas.scratch,
                );
                bytes += u64::from(w * h);
            }
            let mut item = Quad::new(
                [
                    mask.x() as f32 / width,
                    mask.y() as f32 / height,
                    w as f32 / width,
                    h as f32 / height,
                ],
                mask.color(),
            );
            item.uv = [
                x as f32 / SIDE as f32,
                y as f32 / texture.texture.height() as f32,
                w as f32 / SIDE as f32,
                h as f32 / texture.texture.height() as f32,
            ];
            atlas.quads.push(item);
        }
        Ok(bytes)
    }
}

enum Source {
    Image(Arc<Sampled>),
    Ass(Box<Coverage>),
    Curved(Box<Curved>),
    Solid,
    Particles,
}

struct Curved {
    visor: visor::Visor,
    light: Buffer,
    binding: BindGroup,
}

impl Curved {
    /// The LED table goes to the GPU once. A frame sends only its pose.
    fn new(gpu: &Gpu, mut visor: visor::Visor) -> Self {
        let masks = std::mem::take(&mut visor.masks);
        let buffer = |label, size, usage| {
            gpu.device.create_buffer(&BufferDescriptor {
                label: Some(label),
                size,
                usage: usage | BufferUsages::COPY_DST,
                mapped_at_creation: false,
            })
        };
        let cover = buffer("Visor LEDs", masks.len() as u64, BufferUsages::STORAGE);
        gpu.queue.write_buffer(&cover, 0, &masks);
        let light = buffer(
            "Visor pose",
            std::mem::size_of::<visor::Light>() as u64,
            BufferUsages::UNIFORM,
        );
        let binding = gpu.device.create_bind_group(&BindGroupDescriptor {
            label: Some("Curved visor"),
            layout: &gpu.visor,
            entries: &[
                BindGroupEntry {
                    binding: 0,
                    resource: light.as_entire_binding(),
                },
                BindGroupEntry {
                    binding: 1,
                    resource: cover.as_entire_binding(),
                },
            ],
        });
        Self {
            visor,
            light,
            binding,
        }
    }
}

struct PreparedLayer {
    source: Source,
    uniform: Buffer,
    binding: BindGroup,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Metrics {
    pub frame_count: u64,
    pub layer_uploads_bytes: u64,
    pub peak_frame_upload_bytes: u64,
    pub asset_and_atlas_bytes: u64,
    pub app_readback_bytes: u64,
    pub coverage_seconds: f64,
    pub raster_seconds: f64,
    pub tile_preparation_seconds: f64,
    pub tile_dictionary_seconds: f64,
    pub tile_upload_bytes: u64,
    pub tile_dictionary_upload_bytes: u64,
    pub tile_resource_bytes: u64,
    pub visor_geometry_bytes: u64,
    pub tile_atlas_fallbacks: u64,
    pub gpu_reconstruct_seconds: Option<f64>,
    pub gpu_sampling_and_blend_seconds: Option<f64>,
    pub submit_and_readback_seconds: f64,
    pub pipe_write_seconds: f64,
}

struct Timing {
    query: QuerySet,
    resolve: Buffer,
    readback: Buffer,
}

impl Timing {
    fn new(device: &Device) -> Self {
        let buffer = |label, usage| {
            device.create_buffer(&BufferDescriptor {
                label: Some(label),
                size: 32,
                usage,
                mapped_at_creation: false,
            })
        };
        Self {
            query: device.create_query_set(&QuerySetDescriptor {
                label: Some("Coverage compute and composition timestamps"),
                ty: QueryType::Timestamp,
                count: 4,
            }),
            resolve: buffer(
                "Timestamp results",
                BufferUsages::QUERY_RESOLVE | BufferUsages::COPY_SRC,
            ),
            readback: buffer(
                "Host timestamps",
                BufferUsages::COPY_DST | BufferUsages::MAP_READ,
            ),
        }
    }
}

pub struct Renderer {
    pub report: AdapterReport,
    pub metrics: Metrics,
    gpu: Gpu,
    scene: Composition,
    layers: Vec<PreparedLayer>,
    blank: Sampled,
    target: Texture,
    view: TextureView,
    readback: Buffer,
    stride: u32,
    instances: Buffer,
    quads: Vec<Quad>,
    segments: Vec<std::ops::Range<u32>>,
    timing: Option<Timing>,
    stage: Option<Box<stage::Stage>>,
    /// The character and the lyrics on their own, for a stage. They have the size of the composition's part of the target.
    /// The third is the picture its effects begin with, where ordinary layers draw that.
    cast: Option<((u32, u32), [TextureView; 3])>,
}

impl Renderer {
    pub fn new(
        scene: Composition,
        base: &Path,
        devices: &Devices,
        adapter: Option<usize>,
        software: bool,
        tile_settings: Option<(u64, usize)>,
        timing: bool,
    ) -> Result<Self> {
        scene.validate()?;
        let (device, queue, report) = devices.choose_with_timing(adapter, software, timing)?;
        let timing = device
            .features()
            .contains(Features::TIMESTAMP_QUERY)
            .then(|| Timing::new(&device));
        let gpu = Gpu::new(device, queue);
        gpu.error()?;
        let blank = gpu.texture("White", 1, 1, TextureFormat::R8Unorm);
        gpu.upload(&blank.texture, Origin3d::ZERO, extent(1, 1), 1, &[255]);
        let mut cached = HashMap::<PathBuf, Arc<Sampled>>::new();
        let mut layers = Vec::new();
        let mut bytes = 0;
        let mut tile_settings = tile_settings;
        let mut tile_resource_bytes = 0;
        let mut visor_geometry_bytes = 0;
        for layer in &scene.layers {
            let asset = || base.join(layer.asset.as_ref().unwrap());
            let source = match layer.kind {
                Kind::Image => {
                    let path = asset();
                    if let Some(value) = cached.get(&path) {
                        Source::Image(value.clone())
                    } else {
                        let mut reader = image::ImageReader::open(&path)
                            .with_context(|| format!("Opening {}", path.display()))?
                            .with_guessed_format()?;
                        let mut limits = image::Limits::default();
                        limits.max_image_width = Some(SIDE);
                        limits.max_image_height = Some(SIDE);
                        limits.max_alloc = Some(96 * 1024 * 1024);
                        reader.limits(limits);
                        let rgba = reader.decode()?.to_rgba8();
                        let (w, h) = rgba.dimensions();
                        bytes += u64::from(w * h * 4);
                        ensure!(
                            bytes <= MAX_TEXTURE_BYTES,
                            "Composition artwork exceeds 256 MiB."
                        );
                        let tex = Arc::new(gpu.texture("Artwork", w, h, TextureFormat::Rgba8Unorm));
                        gpu.upload(
                            &tex.texture,
                            Origin3d::ZERO,
                            extent(w, h),
                            w * 4,
                            rgba.as_raw(),
                        );
                        cached.insert(path, tex.clone());
                        Source::Image(tex)
                    }
                }
                Kind::Visor if layer.asset.as_ref().unwrap().ends_with(visor::SUFFIX) => {
                    let track = visor::Visor::open(&asset())?;
                    visor_geometry_bytes += track.masks.len() as u64;
                    Source::Curved(Box::new(Curved::new(&gpu, track)))
                }
                Kind::Text | Kind::Visor | Kind::Waveform => Source::Ass(Box::new(Coverage {
                    ass: ass::open_track(&asset(), scene.width, scene.height)?,
                    atlas: Atlas::default(),
                    tiles: if layer.kind == Kind::Visor {
                        tile_settings.take().map(|(epoch, slots)| {
                            tile_resource_bytes = tiles::GPU_BYTES;
                            tiles::Decoder::new(&gpu.device, epoch, slots)
                        })
                    } else {
                        None
                    },
                })),
                Kind::Solid => Source::Solid,
                Kind::Particles => Source::Particles,
                Kind::Video => unreachable!("checked by recipe validation"),
            };
            let uniform = gpu.device.create_buffer(&BufferDescriptor {
                label: Some("Frame time and layer mode"),
                size: 32,
                usage: BufferUsages::UNIFORM | BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            let binding = gpu.device.create_bind_group(&BindGroupDescriptor {
                label: Some("Layer clock"),
                layout: &gpu.uniforms,
                entries: &[BindGroupEntry {
                    binding: 0,
                    resource: uniform.as_entire_binding(),
                }],
            });
            layers.push(PreparedLayer {
                source,
                uniform,
                binding,
            });
        }
        let stage = scene
            .stage
            .as_ref()
            .map(|doc| stage::Stage::new(&gpu.device, &gpu.queue, doc, base, OUTPUT).map(Box::new))
            .transpose()?;
        let (target, view, readback, stride) =
            Self::surface(&gpu.device, scene.width, scene.height);
        let instances = gpu.device.create_buffer(&BufferDescriptor {
            label: Some("Bounded quad list"),
            size: (MAX_QUADS * std::mem::size_of::<Quad>()) as u64,
            usage: BufferUsages::VERTEX | BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        gpu.error()?;
        Ok(Self {
            report,
            gpu,
            scene,
            layers,
            blank,
            target,
            view,
            readback,
            stride,
            instances,
            quads: Vec::new(),
            segments: Vec::new(),
            metrics: Metrics {
                gpu_reconstruct_seconds: timing.as_ref().map(|_| 0.),
                gpu_sampling_and_blend_seconds: timing.as_ref().map(|_| 0.),
                asset_and_atlas_bytes: bytes,
                tile_resource_bytes,
                visor_geometry_bytes,
                ..Default::default()
            },
            timing,
            stage,
            cast: None,
        })
    }

    fn surface(device: &Device, width: u32, height: u32) -> (Texture, TextureView, Buffer, u32) {
        let target = device.create_texture(&TextureDescriptor {
            label: Some("Composition output"),
            size: extent(width, height),
            mip_level_count: 1,
            sample_count: 1,
            dimension: TextureDimension::D2,
            format: OUTPUT,
            usage: TextureUsages::RENDER_ATTACHMENT | TextureUsages::COPY_SRC,
            view_formats: &[],
        });
        let view = target.create_view(&Default::default());
        let stride = (width * 4).next_multiple_of(COPY_BYTES_PER_ROW_ALIGNMENT);
        let readback = device.create_buffer(&BufferDescriptor {
            label: Some("One frame readback"),
            size: u64::from(stride * height),
            usage: BufferUsages::MAP_READ | BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        (target, view, readback, stride)
    }

    pub fn resize(&mut self, width: u32, height: u32) {
        if (width, height) != (self.target.width(), self.target.height()) {
            (self.target, self.view, self.readback, self.stride) =
                Self::surface(&self.gpu.device, width, height);
        }
    }

    pub fn duration(&self) -> i64 {
        self.scene.duration
    }

    pub fn dimensions(&self) -> (u32, u32) {
        (self.target.width(), self.target.height())
    }

    pub fn set_intensity(&mut self, value: f64) {
        self.scene.automation_intensity = Some(value.clamp(0., 1.5));
    }

    pub fn apply_patch(&mut self, patch: crate::composition::AutomationPatch) -> Result<()> {
        self.scene.apply_patch(patch)
    }

    fn transparent(&self, (width, height): (u32, u32)) -> TextureView {
        let texture = self.gpu.device.create_texture(&TextureDescriptor {
            label: Some("Cast"),
            size: extent(width, height),
            mip_level_count: 1,
            sample_count: 1,
            dimension: TextureDimension::D2,
            format: OUTPUT,
            usage: TextureUsages::RENDER_ATTACHMENT | TextureUsages::TEXTURE_BINDING,
            view_formats: &[],
        });
        texture.create_view(&Default::default())
    }

    /// Draws layers in their order into a picture.
    fn paint(
        &self,
        commands: &mut CommandEncoder,
        surface: &Surface,
        framed: bool,
        background: Color,
        layers: &[usize],
        queries: Option<&QuerySet>,
    ) {
        let mut pass = commands.begin_render_pass(&RenderPassDescriptor {
            label: Some("Ordered composition"),
            timestamp_writes: queries.map(|query_set| RenderPassTimestampWrites {
                query_set,
                beginning_of_pass_write_index: Some(2),
                end_of_pass_write_index: Some(3),
            }),
            color_attachments: &[Some(RenderPassColorAttachment {
                view: surface.view,
                depth_slice: None,
                resolve_target: None,
                ops: Operations {
                    load: LoadOp::Clear(background),
                    store: StoreOp::Store,
                },
            })],
            ..Default::default()
        });
        if framed {
            let [x, y, w, h] = surface.area;
            pass.set_viewport(x, y, w, h, 0., 1.);
        }
        pass.set_pipeline(&self.gpu.pipeline);
        pass.set_vertex_buffer(0, self.instances.slice(..));
        for &i in layers {
            let (layer, segment) = (&self.layers[i], &self.segments[i]);
            if segment.is_empty() {
                continue;
            }
            let texture = match &layer.source {
                Source::Image(t) => t,
                Source::Ass(t) => t.atlas.texture.as_ref().unwrap(),
                _ => &self.blank,
            };
            pass.set_bind_group(0, &texture.binding, &[]);
            pass.set_bind_group(1, &layer.binding, &[]);
            if let Source::Curved(curved) = &layer.source {
                pass.set_pipeline(&self.gpu.visor_pipeline);
                pass.set_bind_group(2, &curved.binding, &[]);
                pass.draw(0..4, segment.clone());
                pass.set_pipeline(&self.gpu.pipeline);
                continue;
            }
            pass.draw(0..4, segment.clone());
        }
    }

    pub fn frame(&mut self, now: i64, mut output: Option<&mut dyn Write>) -> Result<()> {
        self.gpu.error()?;
        let (width, height) = (self.scene.width, self.scene.height);
        let ratio = width as f32 / height as f32;
        let mix = self.scene.automation_intensity.unwrap_or(1.);
        let (w, h) = (self.target.width() as f32, self.target.height() as f32);
        let scale = (w / width as f32).min(h / height as f32);
        let (active_w, active_h) = (width as f32 * scale, height as f32 * scale);
        let area = [(w - active_w) / 2., (h - active_h) / 2., active_w, active_h];
        self.quads.clear();
        self.segments.clear();
        let mut upload = 0;
        let tile_upload_before = self.metrics.tile_upload_bytes;
        let queries = self.timing.as_ref().map(|timing| &timing.query);
        let mut commands = self
            .gpu
            .device
            .create_command_encoder(&CommandEncoderDescriptor {
                label: Some("Composition frame"),
            });
        let started = Instant::now();
        let place = self.stage.as_ref().map_or([0.; 2], |stage| stage.cast(now));
        for (i, layer) in self.layers.iter_mut().enumerate() {
            let from = self.quads.len();
            let doc = &self.scene.layers[i];
            let mode = match &mut layer.source {
                Source::Image(t) => {
                    self.quads.push(
                        self.scene
                            .evaluate(i, now, mix, Some((t.texture.width(), t.texture.height())))
                            .0,
                    );
                    0.
                }
                Source::Ass(ass) => {
                    upload += ass.update(
                        &self.gpu,
                        now,
                        (width, height),
                        &mut self.metrics,
                        &mut commands,
                        queries,
                    )?;
                    if doc.transforms_mask() {
                        let transform = self.scene.evaluate(i, now, mix, None).0;
                        self.quads.extend(ass.atlas.quads.iter().map(|q| {
                            let mut item = *q;
                            item.transform_mask(&transform, ratio);
                            item
                        }));
                    } else {
                        self.quads.extend_from_slice(&ass.atlas.quads);
                    }
                    1.
                }
                Source::Curved(curved) => {
                    let (rect, mut color, light) = curved.visor.pose(now, width, height);
                    let look = self.scene.evaluate(i, now, mix, None).0;
                    for (c, tint) in color.iter_mut().zip(look.color) {
                        *c *= tint;
                    }
                    self.quads.push(Quad::new(rect, color));
                    self.gpu
                        .queue
                        .write_buffer(&curved.light, 0, bytemuck::bytes_of(&light));
                    0.
                }
                Source::Solid => {
                    self.quads.push(self.scene.evaluate(i, now, mix, None).0);
                    2.
                }
                Source::Particles => {
                    self.quads.extend(self.scene.evaluate(i, now, mix, None).1);
                    if doc.falling() { 3. } else { 2. }
                }
            };
            if doc.kind == Kind::Visor && place != [0.; 2] {
                for quad in &mut self.quads[from..] {
                    quad.rect[0] += place[0];
                    quad.rect[1] += place[1];
                }
            }
            ensure!(
                self.quads.len() <= MAX_QUADS,
                "Composition exceeds {MAX_QUADS} instances in one frame."
            );
            self.segments.push(from as u32..self.quads.len() as u32);
            self.gpu.queue.write_buffer(
                &layer.uniform,
                0,
                bytemuck::cast_slice(&[[ratio, now as f32 / 1_000_000., mode, 0.], area]),
            );
        }
        self.metrics.coverage_seconds += started.elapsed().as_secs_f64();
        self.metrics.layer_uploads_bytes += upload;
        self.metrics.peak_frame_upload_bytes = self.metrics.peak_frame_upload_bytes.max(upload);
        self.gpu
            .queue
            .write_buffer(&self.instances, 0, bytemuck::cast_slice(&self.quads));
        let started = Instant::now();

        let whole = 0..self.layers.len();
        if let Some(mut stage) = self.stage.take() {
            let size = (active_w.round() as u32, active_h.round() as u32);
            if self.cast.as_ref().is_none_or(|(known, _)| *known != size) {
                self.cast = Some((size, [(); 3].map(|_| self.transparent(size))));
            }
            let views = self.cast.as_ref().unwrap().1.clone();
            let front = self.scene.front();
            for (part, view) in views.iter().enumerate() {
                let layers: Vec<_> = whole
                    .clone()
                    .filter(|&i| match part {
                        _ if i < front => part == 2,
                        0 => self.scene.layers[i].kind == Kind::Visor,
                        1 => self.scene.layers[i].kind != Kind::Visor,
                        _ => false,
                    })
                    .collect();
                if part == 2 && front == 0 {
                    continue;
                }
                let area = [0., 0., size.0 as f32, size.1 as f32];
                let ground = if part == 2 { Color::BLACK } else { Color::TRANSPARENT };
                self.paint(&mut commands, &Surface { view, area }, false, ground, &layers, None);
            }
            let target = Surface { view: &self.view, area };
            stage.draw(&self.gpu.device, &self.gpu.queue, &mut commands, now, &views[0], &views[1], (front > 0).then_some(&views[2]), &target, queries)?;
            self.stage = Some(stage);
        } else {
            let framed = (self.target.width(), self.target.height()) != (width, height);
            let layers: Vec<_> = whole.collect();
            self.paint(&mut commands, &Surface { view: &self.view, area }, framed, Color::BLACK, &layers, queries);
        }
        let (width, height) = self.dimensions();
        if output.is_some() {
            commands.copy_texture_to_buffer(
                self.target.as_image_copy(),
                TexelCopyBufferInfo {
                    buffer: &self.readback,
                    layout: TexelCopyBufferLayout {
                        offset: 0,
                        bytes_per_row: Some(self.stride),
                        rows_per_image: Some(height),
                    },
                },
                extent(width, height),
            );
        }
        let reconstruction = self.metrics.tile_upload_bytes > tile_upload_before;
        let timings = self.timing.as_ref().map(|timing| {
            let start = if reconstruction { 0 } else { 2 };
            let bytes = u64::from(4 - start) * 8;
            commands.resolve_query_set(&timing.query, start..4, &timing.resolve, 0);
            commands.copy_buffer_to_buffer(&timing.resolve, 0, &timing.readback, 0, bytes);
            let slice = timing.readback.slice(..bytes);
            (slice, &timing.readback)
        });
        let submission_index = self.gpu.queue.submit([commands.finish()]);
        let timestamp_read = timings.map(|(slice, buffer)| {
            let (send, receive) = mpsc::sync_channel(1);
            slice.map_async(MapMode::Read, move |status| {
                let _ = send.send(status);
            });
            (slice, buffer, receive)
        });
        let poll = PollType::Wait {
            submission_index: Some(submission_index),
            timeout: Some(Duration::from_secs(30)),
        };
        if let Some(out) = output.take() {
            let slice = self.readback.slice(..);
            let (send, receive) = mpsc::sync_channel(1);
            slice.map_async(MapMode::Read, move |status| {
                let _ = send.send(status);
            });
            self.gpu.device.poll(poll)?;
            receive.recv_timeout(Duration::from_secs(30))??;
            self.metrics.submit_and_readback_seconds += started.elapsed().as_secs_f64();
            let write = Instant::now();
            let bytes = slice.get_mapped_range();
            let result = if self.stride == width * 4 {
                out.write_all(&bytes)
            } else {
                bytes
                    .chunks_exact(self.stride as usize)
                    .try_for_each(|line| out.write_all(&line[..(width * 4) as usize]))
            };
            drop(bytes);
            self.readback.unmap();
            self.metrics.pipe_write_seconds += write.elapsed().as_secs_f64();
            result?;
            self.metrics.app_readback_bytes += u64::from(self.stride * height);
        } else {
            self.gpu.device.poll(poll)?;
            self.metrics.submit_and_readback_seconds += started.elapsed().as_secs_f64();
        }
        if let Some((slice, buffer, receive)) = timestamp_read {
            receive.recv_timeout(Duration::from_secs(30))??;
            let data = slice.get_mapped_range();
            let stamps: &[u64] = bytemuck::cast_slice(&data);
            let scale = self.gpu.queue.get_timestamp_period() as f64 * 1e-9;
            let delta = |i: usize| stamps[i + 1].saturating_sub(stamps[i]) as f64 * scale;
            let render = if reconstruction { 2 } else { 0 };
            *self
                .metrics
                .gpu_sampling_and_blend_seconds
                .as_mut()
                .unwrap() += delta(render);
            if reconstruction {
                *self.metrics.gpu_reconstruct_seconds.as_mut().unwrap() += delta(0);
            }
            drop(data);
            buffer.unmap();
        }
        self.gpu.error()?;
        self.metrics.frame_count += 1;
        Ok(())
    }
}
