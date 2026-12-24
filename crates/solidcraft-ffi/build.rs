//! Picks up SolidCraft's version so `engine_version()` reports the kernel the app runs on,
//! not the bridge crate's own version.

use std::path::PathBuf;

fn main() {
    let manifest = PathBuf::from(std::env::var_os("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"));
    let upstream = manifest.join("../../solidcraft/Cargo.toml");
    println!("cargo:rerun-if-changed={}", upstream.display());
    let mut version = String::new();
    if let Ok(text) = std::fs::read_to_string(&upstream) {
        let mut in_workspace = false;
        for line in text.lines() {
            let line = line.trim();
            if line.starts_with('[') {
                in_workspace = line == "[workspace.package]";
                continue;
            }
            if in_workspace {
                if let Some(rest) = line.strip_prefix("version") {
                    if let Some((_, value)) = rest.split_once('=') {
                        version = value.trim().trim_matches('"').to_owned();
                        break;
                    }
                }
            }
        }
    }
    if version.is_empty() {
        version = "desconocida".to_owned();
    }
    println!("cargo:rustc-env=SOLIDCRAFT_ENGINE_VERSION={version}");
}
