use crate::plist::{self, escape_xml};
use crate::repo_root;
use crate::sha256;
use std::fs;
use std::process::ExitCode;

fn valid_https_url(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("https://") else {
        return false;
    };
    if url.bytes().any(|b| b <= b' ' || b == 0x7f) {
        return false;
    }
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    let host_port = authority.rsplit('@').next().unwrap_or("");
    let host = if host_port.starts_with('[') {
        host_port.split(']').next().map(|s| &s[1..]).unwrap_or("")
    } else {
        host_port.split(':').next().unwrap_or("")
    };
    !host.is_empty()
}

fn decode_base64_strict(input: &str) -> Option<Vec<u8>> {
    let bytes = input.as_bytes();
    if bytes.is_empty() || bytes.len() % 4 != 0 {
        return None;
    }
    fn val(b: u8) -> Option<u8> {
        match b {
            b'A'..=b'Z' => Some(b - b'A'),
            b'a'..=b'z' => Some(b - b'a' + 26),
            b'0'..=b'9' => Some(b - b'0' + 52),
            b'+' => Some(62),
            b'/' => Some(63),
            _ => None,
        }
    }
    let mut out = Vec::with_capacity(bytes.len() / 4 * 3);
    for (idx, chunk) in bytes.chunks_exact(4).enumerate() {
        let last = idx + 1 == bytes.len() / 4;
        let a = val(chunk[0])?;
        let b = val(chunk[1])?;
        match (chunk[2], chunk[3]) {
            (b'=', b'=') if last => {
                if b & 0x0f != 0 {
                    return None;
                }
                out.push((a << 2) | (b >> 4));
            }
            (_, b'=') if last => {
                let c = val(chunk[2])?;
                if c & 0x03 != 0 {
                    return None;
                }
                out.push((a << 2) | (b >> 4));
                out.push((b << 4) | (c >> 2));
            }
            (b'=', _) | (_, b'=') => return None,
            _ => {
                let c = val(chunk[2])?;
                let d = val(chunk[3])?;
                out.push((a << 2) | (b >> 4));
                out.push((b << 4) | (c >> 2));
                out.push((c << 6) | d);
            }
        }
    }
    Some(out)
}

pub fn run(args: &[String]) -> ExitCode {
    let mut url: Option<&str> = None;
    let mut signature: Option<&str> = None;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--url" if i + 1 < args.len() => {
                url = Some(&args[i + 1]);
                i += 2;
            }
            "--signature" if i + 1 < args.len() => {
                signature = Some(&args[i + 1]);
                i += 2;
            }
            _ => {
                eprintln!("Usage: ticker-scripts appcast --url <https-url> --signature <ed25519-base64>");
                return ExitCode::from(2);
            }
        }
    }
    let (Some(url), Some(signature)) = (url, signature) else {
        eprintln!("Usage: ticker-scripts appcast --url <https-url> --signature <ed25519-base64>");
        return ExitCode::from(2);
    };
    if !valid_https_url(url) {
        eprintln!("appcast: error: A public HTTPS archive URL is required");
        return ExitCode::from(2);
    }
    let Some(decoded) = decode_base64_strict(signature) else {
        eprintln!("appcast: error: Invalid base64 signature");
        return ExitCode::from(2);
    };
    if decoded.len() != 64 {
        eprintln!("appcast: error: Expected a 64-byte Ed25519 signature");
        return ExitCode::from(2);
    }

    let out = repo_root().join(".build/distribution");
    let info_path = out.join("Ticker.app/Contents/Info.plist");
    let info = match plist::read_strings(
        &info_path,
        &["CFBundleShortVersionString", "CFBundleVersion", "LSMinimumSystemVersion"],
    ) {
        Ok(m) => m,
        Err(e) => {
            eprintln!("appcast: error: {e}");
            return ExitCode::from(2);
        }
    };
    let short_version = &info["CFBundleShortVersionString"];
    let build_version = &info["CFBundleVersion"];
    let min_system = &info["LSMinimumSystemVersion"];

    let archive = out.join(format!("Ticker-{short_version}.zip"));
    let Ok(meta) = fs::metadata(&archive) else {
        eprintln!("appcast: error: Distribution archive required: {}", archive.display());
        return ExitCode::from(2);
    };
    if !meta.is_file() {
        eprintln!("appcast: error: Distribution archive required: {}", archive.display());
        return ExitCode::from(2);
    }

    let stamp = out.join(format!("Ticker-{short_version}.zip.sha256"));
    let expected = fs::read_to_string(&stamp)
        .ok()
        .and_then(|s| s.split_whitespace().next().map(str::to_owned));
    let actual = sha256::hash_file(&archive).ok();
    if expected.is_none() || expected != actual {
        eprintln!("appcast: error: Archive does not match the digest from the completed notarization stage");
        return ExitCode::from(2);
    }

    let xml = format!(
        "<?xml version='1.0' encoding='utf-8'?>\n\
         <rss xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\" version=\"2.0\">\n\
         \x20 <channel>\n\
         \x20   <title>Ticker updates</title>\n\
         \x20   <item>\n\
         \x20     <title>Ticker {short}</title>\n\
         \x20     <sparkle:version>{build}</sparkle:version>\n\
         \x20     <sparkle:shortVersionString>{short}</sparkle:shortVersionString>\n\
         \x20     <sparkle:minimumSystemVersion>{min_sys}</sparkle:minimumSystemVersion>\n\
         \x20     <enclosure url=\"{url}\" length=\"{len}\" type=\"application/octet-stream\" sparkle:edSignature=\"{sig}\" />\n\
         \x20   </item>\n\
         \x20 </channel>\n\
         </rss>\n",
        short = escape_xml(short_version),
        build = escape_xml(build_version),
        min_sys = escape_xml(min_system),
        url = escape_xml(url),
        len = meta.len(),
        sig = escape_xml(signature),
    );

    let appcast_path = out.join("appcast.xml");
    if let Err(e) = fs::write(&appcast_path, xml) {
        eprintln!("appcast: {e}");
        return ExitCode::from(1);
    }
    println!("{}", appcast_path.display());
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_base64_and_url() {
        let sig = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==";
        assert_eq!(decode_base64_strict(sig).unwrap().len(), 64);
        assert!(decode_base64_strict("not-valid!").is_none());
        assert!(valid_https_url("https://example.com/Ticker-1.0.zip"));
        assert!(!valid_https_url("http://example.com/Ticker-1.0.zip"));
        assert!(!valid_https_url("https:///Ticker-1.0.zip"));
    }
}
