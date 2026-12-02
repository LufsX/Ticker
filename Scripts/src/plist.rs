use std::collections::HashMap;
use std::path::Path;
use std::process::Command;

/// Reads string values from an XML or binary plist on macOS without external crates.
pub fn read_strings(path: &Path, keys: &[&str]) -> Result<HashMap<String, String>, String> {
    let raw = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let xml = if raw.starts_with(b"bplist") {
        let out = Command::new("/usr/bin/plutil")
            .args(["-convert", "xml1", "-o", "-"])
            .arg(path)
            .output()
            .map_err(|e| format!("plutil failed: {e}"))?;
        if !out.status.success() {
            return Err(format!("plutil failed on {}", path.display()));
        }
        String::from_utf8(out.stdout).map_err(|e| e.to_string())?
    } else {
        String::from_utf8(raw).map_err(|e| e.to_string())?
    };

    let mut map = HashMap::new();
    let mut rest = xml.as_str();
    while let Some(k_start) = rest.find("<key>") {
        rest = &rest[k_start + 5..];
        let Some(k_end) = rest.find("</key>") else {
            break;
        };
        let key = unescape_xml(rest[..k_end].trim());
        rest = &rest[k_end + 6..];
        let trimmed = rest.trim_start();
        if let Some(after_open) = trimmed.strip_prefix("<string>")
            && let Some(s_end) = after_open.find("</string>")
        {
            if keys.contains(&key.as_str()) {
                map.insert(key, unescape_xml(&after_open[..s_end]));
            }
            rest = &after_open[s_end + 9..];
        }
    }
    for &k in keys {
        if !map.contains_key(k) {
            return Err(format!("missing key '{k}' in {}", path.display()));
        }
    }
    Ok(map)
}

fn unescape_xml(input: &str) -> String {
    input
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}

pub fn escape_xml(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            _ => out.push(ch),
        }
    }
    out
}
