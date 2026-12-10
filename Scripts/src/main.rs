mod appcast;
mod bench;
mod plist;
mod release;
mod sha256;
mod version;

use std::env;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

pub fn repo_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("repository root")
        .to_path_buf()
}

fn main() -> ExitCode {
    let mut args = env::args().skip(1);
    let Some(cmd) = args.next() else {
        eprintln!("Usage: ticker-scripts <bench|release|appcast|sha256|version> [args...]");
        return ExitCode::from(2);
    };
    let rest: Vec<String> = args.collect();
    match cmd.as_str() {
        "bench" => bench::run(&rest),
        "release" => release::run(&rest),
        "appcast" => appcast::run(&rest),
        "version" => version::run(&rest),
        "sha256" => {
            if rest.len() != 1 {
                eprintln!("Usage: ticker-scripts sha256 <file>");
                return ExitCode::from(2);
            }
            match sha256::hash_file(Path::new(&rest[0])) {
                Ok(hex) => {
                    println!("{hex}");
                    ExitCode::SUCCESS
                }
                Err(err) => {
                    eprintln!("sha256: {err}");
                    ExitCode::from(1)
                }
            }
        }
        _ => {
            eprintln!("Unknown command '{cmd}'. Expected bench, release, appcast, sha256, or version.");
            ExitCode::from(2)
        }
    }
}
