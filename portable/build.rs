fn main() {
    let source = "../macos/Sources/ProtokeASS";
    println!("cargo:rerun-if-changed={source}");
    cc::Build::new()
        .include(format!("{source}/include"))
        .file(format!("{source}/ProtokeASS.c"))
        .compile("protoke_ass");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        println!("cargo:rustc-link-lib=dl");
    }
}
