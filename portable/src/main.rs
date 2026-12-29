mod ass;
mod composition;
mod gpu;
mod preview;
mod stage;
mod tiles;
mod visor;

use anyhow::{Context, Result, bail, ensure};
use composition::Composition;
use gpu::{Devices, Renderer};
use serde_json::json;
use std::{
    collections::HashMap,
    io::{self, Write},
    path::PathBuf,
    time::Instant,
};

fn main() {
    if let Err(error) = run() {
        eprintln!("{error:#}");
        std::process::exit(1);
    }
}

fn run() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let mut opts = HashMap::new();
    let mut recipe = None;
    let mut software = false;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--allow-software" => software = true,
            "--list-devices" | "--probe-json" | "--preview-session" | "--gpu-timing" => {
                opts.insert(arg, String::new());
            }
            "--adapter" | "--metrics" | "--output" | "--frame-time" | "--start-frame"
            | "--frames" | "--state" | "--profile-visor" | "--tile-epoch" | "--coverage"
            | "--tile-slots" => {
                let value = args
                    .next()
                    .with_context(|| format!("{arg} needs a value."))?;
                ensure!(opts.insert(arg, value).is_none(), "Repeated option.");
            }
            _ if !arg.starts_with('-') && recipe.is_none() => recipe = Some(PathBuf::from(arg)),
            _ => bail!("Unknown or repeated argument {arg}."),
        }
    }
    let software = software || std::env::var("PROTOKE_GPU_SOFTWARE").as_deref() == Ok("1");
    let adapter = opts
        .get("--adapter")
        .cloned()
        .or_else(|| std::env::var("PROTOKE_GPU_ADAPTER").ok())
        .map(|x| x.parse())
        .transpose()?;
    if opts.contains_key("--list-devices") {
        println!("{}", serde_json::to_string(&Devices::new().reports())?);
        return Ok(());
    }
    if opts.contains_key("--probe-json") {
        let devices = Devices::new();
        let result = devices.choose(adapter, software);
        let ready = result.as_ref().map(|(_, _, report)| report).ok();
        let coverage = ass::available();
        let problem = result.as_ref().err().map(|e| e.to_string()).or_else(|| {
            (!coverage).then(|| {
                "libass is unavailable. Set PROTOKE_LIBASS to a compatible system library.".into()
            })
        });
        println!(
            "{}",
            json!({"contract":1,"backend":"webgpu","ready":ready.is_some() && coverage,
            "renderer":ready,"devices":devices.reports(),"problem":problem,
            "offscreen":ready.is_some(),"textCoverage":coverage,"interactiveSurface":false,"persistentPreview":ready.is_some() && coverage,
            "previewPresentation":"bounded-bgra-readback","livePatch":ready.is_some() && coverage,"directEncoding":false,
            "coverageTransports":["atlas","tiles"],"visorSurface":true,
            "transport":"bgra-pipe","recipeVersions":[1],
            "layers":["image","text","visor","waveform","solid","particles"],
            "unavailable":["video","mask","frame-warp","vhs","extreme-strobe"],
            "maxSize":4096})
        );
        return Ok(());
    }

    let recipe = recipe.context("Usage: protoke-render RECIPE [--adapter ID] [--allow-software] [--output -] [--start-frame N] [--frames N] [--metrics JSON]")?;
    ensure!(
        recipe.metadata()?.len() <= 64 * 1024 * 1024,
        "Composition is too large."
    );
    let scene: Composition = serde_json::from_slice(&std::fs::read(&recipe)?)?;
    scene.validate()?;
    let base = recipe.parent().unwrap_or_else(|| std::path::Path::new("."));
    if let Some(path) = opts.get("--profile-visor") {
        ensure!(
            !opts.contains_key("--output"),
            "Choose a profile or frame output."
        );
        let epoch = opts
            .get("--tile-epoch")
            .map(|v| v.parse::<i64>())
            .transpose()?
            .unwrap_or(0);
        ensure!(epoch >= 0, "Invalid tile dictionary refresh period.");
        let metrics = tiles::profile(&scene, base, epoch)?;
        std::fs::write(path, serde_json::to_vec_pretty(&metrics)?)?;
        return Ok(());
    }
    let at = opts
        .get("--frame-time")
        .map(|x| x.parse::<i64>())
        .transpose()?;
    if let Some(time) = at {
        ensure!(
            (0..scene.duration).contains(&time),
            "Frame time is outside the composition."
        );
    }
    if let Some(now) = opts.get("--state").map(|x| x.parse::<i64>()).transpose()? {
        ensure!(
            (0..scene.duration).contains(&now),
            "Frame time is outside the composition."
        );
        let mix = scene.automation_intensity.unwrap_or(1.);
        let layers: Vec<_> = scene
            .layers
            .iter()
            .enumerate()
            .map(|(i, layer)| {
                let (quad, particles) = scene.evaluate(i, now, mix, None);
                json!({"kind":layer.kind,"quad":quad,"particles":particles})
            })
            .collect();
        println!(
            "{}",
            json!({"time":now,"frame":scene.frame_rate.frame_at(now),"activeCue":scene.active_cue(now),"layers":layers})
        );
        return Ok(());
    }

    let timeline = CompositionClock::new(&scene, &opts, at)?;
    let pipe = match opts.get("--output").map(String::as_str) {
        Some("-") => true,
        None => false,
        _ => bail!("Portable video frames use --output - (BGRA). Send the stream to your encoder."),
    };
    let env_coverage = std::env::var("PROTOKE_VISOR_COVERAGE").ok();
    let tile_settings = match opts
        .get("--coverage")
        .or(env_coverage.as_ref())
        .map(String::as_str)
    {
        None | Some("atlas") => None,
        Some("tiles") => Some((
            opts.get("--tile-epoch")
                .map(|v| v.parse())
                .transpose()?
                .unwrap_or(60),
            opts.get("--tile-slots")
                .map(|v| v.parse())
                .transpose()?
                .unwrap_or(65_279),
        )),
        Some(other) => bail!("Unknown coverage transport {other}. Choose atlas or tiles."),
    };
    let began = Instant::now();
    let mut render = Renderer::new(
        scene,
        base,
        &Devices::new(),
        adapter,
        software,
        tile_settings,
        opts.contains_key("--gpu-timing"),
    )?;
    if opts.contains_key("--preview-session") {
        return preview::serve(render);
    }
    let load_seconds = began.elapsed().as_secs_f64();
    let began = Instant::now();
    let mut stdout = io::stdout().lock();
    for time in timeline.times() {
        render.frame(time, if pipe { Some(&mut stdout) } else { None })?;
    }
    stdout.flush()?;
    if let Some(path) = opts.get("--metrics") {
        let doc = json!({"adapter":render.report,"loadSeconds":load_seconds,
            "renderSeconds":began.elapsed().as_secs_f64(),"compositor":render.metrics});
        std::fs::write(path, serde_json::to_vec_pretty(&doc)?)?;
    }
    Ok(())
}

struct CompositionClock {
    start: i64,
    end: i64,
    explicit: Option<i64>,
    numerator: i64,
    microstep: i64,
}
impl CompositionClock {
    fn new(
        scene: &Composition,
        opts: &HashMap<String, String>,
        explicit: Option<i64>,
    ) -> Result<Self> {
        let total = scene.frame_rate.frames(scene.duration);
        let start = opts
            .get("--start-frame")
            .map(|n| n.parse::<i64>())
            .transpose()?
            .unwrap_or(0);
        let count = opts
            .get("--frames")
            .map(|n| n.parse::<i64>())
            .transpose()?
            .unwrap_or(total - start);
        ensure!(
            start >= 0 && start < total && count > 0 && count <= total - start,
            "Invalid frame range."
        );
        ensure!(
            explicit.is_none()
                || (!opts.contains_key("--start-frame") && !opts.contains_key("--frames")),
            "Explicit time and frame range are separate controls."
        );
        Ok(Self {
            start,
            end: start + count,
            explicit,
            numerator: scene.frame_rate.numerator,
            microstep: scene.frame_rate.denominator * 1_000_000,
        })
    }
    fn times(self) -> impl Iterator<Item = i64> {
        let one = self.explicit;
        let range = if one.is_some() {
            0..1
        } else {
            self.start..self.end
        };
        range.map(move |frame| one.unwrap_or(frame * self.microstep / self.numerator))
    }
}
