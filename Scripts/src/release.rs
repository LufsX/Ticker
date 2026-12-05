use crate::plist;
use crate::repo_root;
use crate::sha256;
use std::env;
use std::fs;
use std::path::Path;
use std::process::{Command, ExitCode};

fn run_checked(cmd: &mut Command) -> Result<(), String> {
    let prog = format!("{cmd:?}");
    let status = cmd.status().map_err(|e| format!("{prog}: {e}"))?;
    if status.success() {
        Ok(())
    } else {
        Err(format!("{prog} exited with {status}"))
    }
}

fn zip_app(app: &Path, archive: &Path) -> Result<(), String> {
    let _ = fs::remove_file(archive);
    run_checked(
        Command::new("/usr/bin/ditto")
            .args(["-c", "-k", "--zlibCompressionLevel", "9", "--keepParent", "--sequesterRsrc"])
            .arg(app)
            .arg(archive),
    )
}

fn stage(root: &Path, app: &Path) -> Result<(), String> {
    run_checked(Command::new("make").arg("bundle").current_dir(root))?;
    if app.exists() {
        fs::remove_dir_all(app).map_err(|e| e.to_string())?;
    }
    run_checked(
        Command::new("/usr/bin/ditto")
            .arg(root.join("Ticker.app"))
            .arg(app),
    )?;
    run_checked(
        Command::new("/usr/bin/codesign")
            .args(["--verify", "--strict"])
            .arg(app),
    )
}

pub fn run(args: &[String]) -> ExitCode {
    let mode = args.first().map_or("local", String::as_str);
    if args.len() > 1 || !matches!(mode, "local" | "signed" | "notarize") {
        eprintln!("Usage: ticker-scripts release local|signed|notarize");
        return ExitCode::from(2);
    }

    let root = repo_root();
    let out = root.join(".build/distribution");
    let tmp = root.join(".build/tmp");
    if let Err(e) = fs::create_dir_all(&out).and_then(|_| fs::create_dir_all(&tmp)) {
        eprintln!("release: {e}");
        return ExitCode::from(1);
    }
    let info = match plist::read_strings(&root.join("Resources/Info.plist"), &["CFBundleShortVersionString"]) {
        Ok(m) => m,
        Err(e) => {
            eprintln!("release: {e}");
            return ExitCode::from(1);
        }
    };
    let version = &info["CFBundleShortVersionString"];
    let app = out.join("Ticker.app");
    let archive = out.join(format!("Ticker-{version}.zip"));

    let res: Result<(), (String, u8)> = match mode {
        "local" => (|| {
            stage(&root, &app).map_err(|e| (e, 1))?;
            let full_ver = plist::read_strings(&app.join("Contents/Info.plist"), &["TickerFullVersion"])
                .ok()
                .and_then(|mut m| m.remove("TickerFullVersion"))
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| version.clone());
            let local_zip = out.join(format!("Ticker-{full_ver}-local.zip"));
            zip_app(&app, &local_zip).map_err(|e| (e, 1))?;
            println!("Local ad-hoc archive only: {}", local_zip.display());
            Ok(())
        })(),
        "signed" => (|| {
            let dev_id = env::var("DEVELOPER_ID").ok().filter(|s| !s.is_empty()).ok_or_else(|| {
                (
                    "DEVELOPER_ID: set to a Developer ID Application identity in the login keychain"
                        .to_string(),
                    1,
                )
            })?;
            let identities = Command::new("/usr/bin/security")
                .args(["find-identity", "-v", "-p", "codesigning"])
                .output()
                .map_err(|e| (format!("security find-identity: {e}"), 1))?;
            let listing = String::from_utf8_lossy(&identities.stdout);
            if !dev_id.starts_with("Developer ID Application: ")
                || !listing.contains(&format!("\"{dev_id}\""))
            {
                return Err((
                    "No matching Developer ID Application identity; no distribution archive created."
                        .to_string(),
                    1,
                ));
            }
            if env::var("ALLOW_APPLE_NETWORK").as_deref() != Ok("1") {
                return Err((
                    "Timestamping requires Apple network access; not signed.".to_string(),
                    2,
                ));
            }
            stage(&root, &app).map_err(|e| (e, 1))?;
            run_checked(
                Command::new("/usr/bin/codesign")
                    .args(["--force", "--options", "runtime", "--timestamp", "--sign", &dev_id])
                    .arg(&app),
            )
            .map_err(|e| (e, 1))?;
            run_checked(
                Command::new("/usr/bin/codesign")
                    .args(["--verify", "--strict"])
                    .arg(&app),
            )
            .map_err(|e| (e, 1))?;
            zip_app(&app, &archive).map_err(|e| (e, 1))?;
            println!("Signed (not notarized): {}", archive.display());
            Ok(())
        })(),
        "notarize" => (|| {
            let profile = env::var("NOTARY_PROFILE").ok().filter(|s| !s.is_empty()).ok_or_else(|| {
                (
                    "NOTARY_PROFILE: configure a notarytool keychain profile".to_string(),
                    1,
                )
            })?;
            if env::var("ALLOW_APPLE_NETWORK").as_deref() != Ok("1") {
                return Err((
                    "Not submitted. Set ALLOW_APPLE_NETWORK=1 explicitly on the release host."
                        .to_string(),
                    2,
                ));
            }
            if !app.is_dir() {
                return Err(("Run the signed stage first.".to_string(), 1));
            }
            run_checked(
                Command::new("/usr/bin/codesign")
                    .args([
                        "--verify",
                        "--strict",
                        "-R=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists",
                    ])
                    .arg(&app),
            )
            .map_err(|e| (e, 1))?;
            zip_app(&app, &archive).map_err(|e| (e, 1))?;
            let reply = out.join("notarization.json");
            let submit = Command::new("/usr/bin/xcrun")
                .args(["notarytool", "submit"])
                .arg(&archive)
                .args(["--keychain-profile", &profile, "--wait", "--output-format", "json"])
                .output()
                .map_err(|e| (format!("notarytool: {e}"), 1))?;
            fs::write(&reply, &submit.stdout).map_err(|e| (e.to_string(), 1))?;
            if !submit.status.success() {
                return Err((format!("Not accepted. See {}", reply.display()), 1));
            }
            let status_out = Command::new("/usr/bin/plutil")
                .args(["-extract", "status", "raw", "-o", "-"])
                .arg(&reply)
                .output()
                .map_err(|e| (format!("plutil: {e}"), 1))?;
            if String::from_utf8_lossy(&status_out.stdout).trim() != "Accepted" {
                return Err((format!("Not accepted. See {}", reply.display()), 1));
            }
            run_checked(Command::new("/usr/bin/xcrun").args(["stapler", "staple"]).arg(&app))
                .map_err(|e| (e, 1))?;
            run_checked(Command::new("/usr/bin/xcrun").args(["stapler", "validate"]).arg(&app))
                .map_err(|e| (e, 1))?;
            run_checked(
                Command::new("/usr/sbin/spctl")
                    .args(["--assess", "--type", "execute", "-v"])
                    .arg(&app),
            )
            .map_err(|e| (e, 1))?;
            zip_app(&app, &archive).map_err(|e| (e, 1))?;
            let digest = sha256::hash_file(&archive).map_err(|e| (e.to_string(), 1))?;
            let line = format!("{digest}  {}\n", archive.display());
            let stamp = out.join(format!("Ticker-{version}.zip.sha256"));
            fs::write(stamp, &line).map_err(|e| (e.to_string(), 1))?;
            print!("{line}");
            Ok(())
        })(),
        _ => unreachable!(),
    };

    match res {
        Ok(()) => ExitCode::SUCCESS,
        Err((msg, code)) => {
            eprintln!("{msg}");
            ExitCode::from(code)
        }
    }
}
