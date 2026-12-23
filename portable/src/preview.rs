use crate::{composition::AutomationPatch, gpu::Renderer};
use anyhow::{Result, ensure};
use serde::Deserialize;
use serde_json::json;
use std::{
    io::{self, BufRead, Read, Write},
    time::Instant,
};

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "lowercase")]
enum Request {
    Frame {
        id: u64,
        time: i64,
        size: Option<[u32; 2]>,
        intensity: Option<f64>,
    },
    Patch {
        id: u64,
        patch: AutomationPatch,
    },
    Close,
}

pub fn serve(mut renderer: Renderer) -> Result<()> {
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    let mut command = String::new();
    let mut pixels = Vec::new();
    loop {
        const MAX_SIDE: u32 = 4096;
        const COMMAND_LIMIT: u64 = 20 * 1024 * 1024;
        command.clear();
        let bytes = (&mut input).take(COMMAND_LIMIT).read_line(&mut command)?;
        if bytes == 0 {
            return Ok(());
        }
        ensure!(
            command.ends_with('\n'),
            "Incomplete or oversized preview request."
        );
        let request = match serde_json::from_str(&command) {
            Ok(request) => request,
            Err(_) => {
                writeln!(
                    output,
                    "{}",
                    json!({"id":null,"error":"PREVIEW.INVALID_REQUEST"})
                )?;
                output.flush()?;
                continue;
            }
        };
        match request {
            Request::Close => return Ok(()),
            Request::Patch { id, patch } => match renderer.apply_patch(patch) {
                Ok(()) => writeln!(output, "{}", json!({"id":id,"patched":true}))?,
                Err(_) => writeln!(
                    output,
                    "{}",
                    json!({"id":id,"error":"PREVIEW.INVALID_PATCH"})
                )?,
            },
            Request::Frame {
                id,
                time,
                size,
                intensity,
            } => {
                let [width, height] = size.unwrap_or(renderer.dimensions().into());
                if !(1..=MAX_SIDE).contains(&width)
                    || !(1..=MAX_SIDE).contains(&height)
                    || !(0..renderer.duration()).contains(&time)
                {
                    writeln!(
                        output,
                        "{}",
                        json!({"id":id,"error":"PREVIEW.INVALID_FRAME"})
                    )?;
                    output.flush()?;
                    continue;
                }
                let began = Instant::now();
                renderer.resize(width, height);
                if let Some(value) = intensity {
                    renderer.set_intensity(value);
                }
                pixels.clear();
                renderer.frame(time, Some(&mut pixels))?;
                writeln!(
                    output,
                    "{}",
                    json!({"id":id,"time":time,"width":width,"height":height,
                    "bytes":pixels.len(),"renderMilliseconds":began.elapsed().as_secs_f64()*1000.})
                )?;
                output.write_all(&pixels)?;
            }
        }
        output.flush()?;
    }
}
