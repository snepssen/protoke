//! Translates the stage's shaders to Metal and writes them for the Mac app:
//!
//!   cargo run --example stage_shaders -- ../macos/Sources/ProtokeMetal/StageShaders.swift
//!
//! Without a path the file is only compared, which `cargo test` does too.
#[path = "../src/stage/shaders.rs"]
mod shaders;

use naga::{back::msl, front::wgsl, valid};
use std::fmt::Write;

/// The places of `prelude.wgsl` in Metal: the values, two samplers, and the pictures in their order.
fn metal(name: &str, code: &str) -> String {
    let module = wgsl::parse_str(code).unwrap_or_else(|e| panic!("{name}: {}", e.emit_to_string(code)));
    let info = valid::Validator::new(valid::ValidationFlags::all(), valid::Capabilities::empty())
        .validate(&module)
        .unwrap_or_else(|e| panic!("{name}: {e:?}"));
    let mut places = msl::EntryPointResources::default();
    for binding in 0..14u32 {
        let slot = |n: u32| n as u8;
        let target = match binding {
            0 => msl::BindTarget { buffer: Some(0), ..Default::default() },
            1 | 2 => msl::BindTarget { sampler: Some(msl::BindSamplerTarget::Resource(slot(binding - 1))), ..Default::default() },
            _ => msl::BindTarget { texture: Some(slot(binding - 3)), ..Default::default() },
        };
        places.resources.insert(naga::ResourceBinding { group: 0, binding }, target);
    }
    let options = msl::Options {
        lang_version: (2, 4),
        per_entry_point_map: module.entry_points.iter().map(|e| (e.name.clone(), places.clone())).collect(),
        fake_missing_bindings: false,
        ..Default::default()
    };
    msl::write_string(&module, &info, &options, &msl::PipelineOptions::default())
        .unwrap_or_else(|e| panic!("{name}: {e:?}"))
        .0
}

pub fn swift() -> String {
    let mut out = String::from(
        "// Written by portable/examples/stage_shaders.rs from portable/src/stage/*.wgsl. Change those, not this file.\n\n\
         /// The stage's shaders, and what each effect takes, in the order of its values.\nenum StageShaders {\n    \
         struct Pass { let out: String?, scale: Float, inputs: [String] }\n    \
         struct Effect { let source: String, params: [(String, Float)], passes: [Pass], particles: Int }\n\n",
    );
    writeln!(out, "    static let places = {}, events = {}, colours = {}\n", shaders::PARAMS, shaders::EVENTS, shaders::COLOURS).unwrap();
    for (name, code) in [("begin", shaders::begin()), ("finish", shaders::finish())] {
        writeln!(out, "    static let {name} = #\"\"\"\n{}\n\"\"\"#\n", metal(name, &code).trim_end()).unwrap();
    }
    out += "    static let effects: [String: Effect] = [\n";
    for (name, _) in shaders::EFFECTS {
        let e = shaders::effect(name).unwrap();
        let params: Vec<_> = e.params.iter().map(|(k, v)| format!("(\"{k}\", {v:?})")).collect();
        let passes: Vec<_> = e
            .passes
            .iter()
            .map(|p| {
                let out = p.out.as_ref().map_or("nil".into(), |o| format!("\"{o}\""));
                format!("Pass(out: {out}, scale: {:?}, inputs: {:?})", p.scale, p.inputs)
            })
            .collect();
        writeln!(
            out,
            "        \"{name}\": Effect(source: #\"\"\"\n{}\n\"\"\"#,\n            params: [{}],\n            passes: [{}], particles: {}),",
            metal(name, &e.code).trim_end(),
            params.join(", "),
            passes.join(", "),
            e.particles
        )
        .unwrap();
    }
    out + "    ]\n}\n"
}

const WRITTEN: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../macos/Sources/ProtokeMetal/StageShaders.swift");

fn main() {
    let text = swift();
    match std::env::args().nth(1) {
        Some(path) => std::fs::write(path, text).unwrap(),
        None => assert!(std::fs::read_to_string(WRITTEN).unwrap().replace("\r\n", "\n") == text, "StageShaders.swift is out of date"),
    }
    let _ = (shaders::lattice(1), shaders::scaled((2, 2), 1.));
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_mac_app_has_these_shaders() {
        let written = std::fs::read_to_string(super::WRITTEN).unwrap().replace("\r\n", "\n");
        assert!(written == super::swift(), "Run: cargo run --example stage_shaders -- ../macos/Sources/ProtokeMetal/StageShaders.swift");
    }
}
