use crate::repo_root;
use std::fmt;
use std::fs;
use std::io::{self, IsTerminal, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};

const INFO_PLIST_REL: &str = "Resources/Info.plist";

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
struct SemVer {
    major: u64,
    minor: u64,
    patch: u64,
}

impl SemVer {
    fn parse(raw: &str) -> Result<Self, String> {
        let s = raw.trim();
        let mut parts = s.split('.');
        let major = parse_numeric_part(parts.next(), raw)?;
        let minor = parse_numeric_part(parts.next(), raw)?;
        let patch = parse_numeric_part(parts.next(), raw)?;
        if parts.next().is_some() {
            return Err(format!("invalid version '{raw}': expected MAJOR.MINOR.PATCH"));
        }
        Ok(Self { major, minor, patch })
    }

    fn parse_input(raw: &str) -> Result<Self, String> {
        let trimmed = raw.trim();
        let stripped = trimmed
            .strip_prefix('v')
            .or_else(|| trimmed.strip_prefix('V'))
            .unwrap_or(trimmed);
        Self::parse(stripped)
    }

    fn parse_tag_base(tag: &str) -> Result<Self, String> {
        let trimmed = tag.trim();
        let stripped = trimmed
            .strip_prefix('v')
            .ok_or_else(|| format!("release tag '{trimmed}' must start with 'v' (e.g. v0.2.0)"))?;
        let (core, pre) = match stripped.split_once('-') {
            Some((c, p)) => (c, Some(p)),
            None => (stripped, None),
        };
        if let Some(p) = pre
            && (p.is_empty()
                || !p
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-'))
        {
            return Err(format!("invalid prerelease suffix in tag '{trimmed}'"));
        }
        Self::parse(core)
    }

    fn bump_major(self) -> Self {
        Self { major: self.major + 1, minor: 0, patch: 0 }
    }

    fn bump_minor(self) -> Self {
        Self { major: self.major, minor: self.minor + 1, patch: 0 }
    }

    fn bump_patch(self) -> Self {
        Self { major: self.major, minor: self.minor, patch: self.patch + 1 }
    }
}

impl fmt::Display for SemVer {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}.{}.{}", self.major, self.minor, self.patch)
    }
}

fn parse_numeric_part(part: Option<&str>, original: &str) -> Result<u64, String> {
    let Some(p) = part else {
        return Err(format!("invalid version '{original}': expected MAJOR.MINOR.PATCH"));
    };
    if p.is_empty() || !p.bytes().all(|b| b.is_ascii_digit()) {
        return Err(format!("invalid version '{original}': non-numeric component '{p}'"));
    }
    if p.len() > 1 && p.starts_with('0') {
        return Err(format!("invalid version '{original}': leading zero in '{p}'"));
    }
    p.parse::<u64>()
        .map_err(|_| format!("invalid version '{original}': numeric overflow"))
}

struct ChangelogSpec {
    rel_path: &'static str,
    dev_heading: &'static str,
}

const CHANGELOG_FILES: &[ChangelogSpec] = &[
    ChangelogSpec { rel_path: "CHANGELOG.md", dev_heading: "## Dev 开发中" },
    ChangelogSpec { rel_path: "docs/en/CHANGELOG.md", dev_heading: "## Dev" },
];

fn read_plist_version(content: &str) -> Result<String, String> {
    let key = "<key>CFBundleShortVersionString</key>";
    let key_idx = content
        .find(key)
        .ok_or_else(|| "missing CFBundleShortVersionString key".to_string())?;
    let after_key = &content[key_idx + key.len()..];
    let open = "<string>";
    let open_rel = after_key
        .find(open)
        .ok_or_else(|| "missing <string> after CFBundleShortVersionString".to_string())?;
    let val_start = open_rel + open.len();
    let val_rest = &after_key[val_start..];
    let close_rel = val_rest
        .find("</string>")
        .ok_or_else(|| "missing </string> for CFBundleShortVersionString".to_string())?;
    Ok(val_rest[..close_rel].trim().to_string())
}

fn replace_plist_version(content: &str, new_ver: &str) -> Result<String, String> {
    let key = "<key>CFBundleShortVersionString</key>";
    let key_idx = content
        .find(key)
        .ok_or_else(|| "missing CFBundleShortVersionString key".to_string())?;
    let after_key_idx = key_idx + key.len();
    let after_key = &content[after_key_idx..];
    let open = "<string>";
    let open_rel = after_key
        .find(open)
        .ok_or_else(|| "missing <string> after CFBundleShortVersionString".to_string())?;
    let val_start = after_key_idx + open_rel + open.len();
    let close_rel = content[val_start..]
        .find("</string>")
        .ok_or_else(|| "missing </string> for CFBundleShortVersionString".to_string())?;
    let val_end = val_start + close_rel;

    let mut out = String::with_capacity(content.len() + new_ver.len());
    out.push_str(&content[..val_start]);
    out.push_str(new_ver);
    out.push_str(&content[val_end..]);
    Ok(out)
}

fn read_current_version(root: &Path) -> Result<SemVer, String> {
    let path = root.join(INFO_PLIST_REL);
    let content = fs::read_to_string(&path).map_err(|e| format!("{INFO_PLIST_REL}: {e}"))?;
    let raw = read_plist_version(&content).map_err(|e| format!("{INFO_PLIST_REL}: {e}"))?;
    SemVer::parse(&raw).map_err(|e| format!("{INFO_PLIST_REL}: {e}"))
}

#[derive(Debug, PartialEq, Eq)]
enum PromoteOutcome {
    Updated(String),
    AlreadyExists,
    EmptyDev,
    MissingDev,
}

fn promote_changelog(content: &str, dev_heading: &str, new_ver: SemVer) -> PromoteOutcome {
    let version_heading = format!("## v{new_ver}");
    if content.lines().any(|l| l.trim() == version_heading) {
        return PromoteOutcome::AlreadyExists;
    }

    let lines: Vec<&str> = content.split_inclusive('\n').collect();
    let Some(dev_idx) = lines.iter().position(|seg| seg.trim() == dev_heading) else {
        return PromoteOutcome::MissingDev;
    };

    let mut next_heading_idx = lines.len();
    for (idx, seg) in lines.iter().enumerate().skip(dev_idx + 1) {
        if seg.trim_start().starts_with("## ") {
            next_heading_idx = idx;
            break;
        }
    }

    let has_entries = lines[dev_idx + 1..next_heading_idx].iter().any(|seg| {
        let t = seg.trim();
        !t.is_empty() && t != "---"
    });
    if !has_entries {
        return PromoteOutcome::EmptyDev;
    }

    let line_ending = if lines[dev_idx].ends_with("\r\n") { "\r\n" } else { "\n" };
    let mut out = String::with_capacity(content.len() + version_heading.len() + 32);
    for seg in &lines[..dev_idx] {
        out.push_str(seg);
    }
    out.push_str(dev_heading);
    out.push_str(line_ending);
    out.push_str(line_ending);
    out.push_str("---");
    out.push_str(line_ending);
    out.push_str(line_ending);
    out.push_str(&version_heading);
    out.push_str(line_ending);
    for seg in &lines[dev_idx + 1..] {
        out.push_str(seg);
    }
    PromoteOutcome::Updated(out)
}

#[derive(Debug, PartialEq, Eq)]
struct DevChangelogSummary {
    dates: Vec<String>,
    bullet_count: usize,
    sample_bullets: Vec<String>,
}

fn summarize_dev_changelog(content: &str, dev_heading: &str, max_samples: usize) -> Option<DevChangelogSummary> {
    let lines: Vec<&str> = content.lines().collect();
    let dev_idx = lines.iter().position(|l| l.trim() == dev_heading)?;
    let mut end_idx = lines.len();
    for (idx, line) in lines.iter().enumerate().skip(dev_idx + 1) {
        if line.trim_start().starts_with("## ") {
            end_idx = idx;
            break;
        }
    }

    let mut dates = Vec::new();
    let mut bullet_count = 0usize;
    let mut sample_bullets = Vec::new();
    let mut has_any = false;

    for line in &lines[dev_idx + 1..end_idx] {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed == "---" {
            continue;
        }
        has_any = true;
        if let Some(date) = trimmed.strip_prefix("### ") {
            dates.push(date.trim().to_string());
        } else if let Some(item) = trimmed.strip_prefix("- ") {
            bullet_count += 1;
            if sample_bullets.len() < max_samples {
                sample_bullets.push(truncate_chars(item.trim(), 60));
            }
        }
    }

    if !has_any {
        return None;
    }

    Some(DevChangelogSummary { dates, bullet_count, sample_bullets })
}

fn truncate_chars(s: &str, max_chars: usize) -> String {
    let mut chars = s.chars();
    let collected: String = chars.by_ref().take(max_chars).collect();
    if chars.next().is_some() {
        format!("{collected}…")
    } else {
        collected
    }
}

fn extract_changelog_section(content: &str, tag: &str) -> Option<String> {
    let trimmed = tag.trim();
    let normalized = if trimmed.starts_with('v') {
        trimmed.to_string()
    } else {
        format!("v{trimmed}")
    };
    let mut candidates = vec![format!("## {normalized}")];
    if let Some((core, _)) = normalized.split_once('-') {
        candidates.push(format!("## {core}"));
    }

    let lines: Vec<&str> = content.lines().collect();
    for target in candidates {
        let Some(start_idx) = lines.iter().position(|l| l.trim() == target) else {
            continue;
        };
        let mut end_idx = lines.len();
        for (idx, line) in lines.iter().enumerate().skip(start_idx + 1) {
            if line.trim_start().starts_with("## ") {
                end_idx = idx;
                break;
            }
        }
        let mut slice = &lines[start_idx + 1..end_idx];
        while let Some(&first) = slice.first() {
            if first.trim().is_empty() {
                slice = &slice[1..];
            } else {
                break;
            }
        }
        while let Some(&last) = slice.last() {
            let t = last.trim();
            if t.is_empty() || t == "---" {
                slice = &slice[..slice.len() - 1];
            } else {
                break;
            }
        }
        if !slice.is_empty() {
            return Some(slice.join("\n"));
        }
    }
    None
}

fn git_output(root: &Path, args: &[&str]) -> Option<String> {
    let out = Command::new("git")
        .args(args)
        .current_dir(root)
        .stderr(Stdio::null())
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let s = String::from_utf8(out.stdout).ok()?;
    let trimmed = s.trim();
    if trimmed.is_empty() { None } else { Some(trimmed.to_string()) }
}

fn git_status_porcelain(root: &Path) -> Result<Vec<String>, String> {
    let out = Command::new("git")
        .args(["status", "--porcelain"])
        .current_dir(root)
        .output()
        .map_err(|e| format!("git status: {e}"))?;
    if !out.status.success() {
        return Err("git status failed".to_string());
    }
    let text = String::from_utf8_lossy(&out.stdout);
    Ok(text
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(str::to_string)
        .collect())
}

fn git_tag_exists(root: &Path, tag: &str) -> bool {
    let ref_name = format!("refs/tags/{tag}");
    Command::new("git")
        .args(["rev-parse", "-q", "--verify", &ref_name])
        .current_dir(root)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|s| s.success())
}

fn github_repo_url(root: &Path) -> Option<String> {
    let url = git_output(root, &["remote", "get-url", "origin"])?;
    let path = if let Some(rest) = url.strip_prefix("git@github.com:") {
        rest
    } else if let Some(rest) = url.strip_prefix("https://github.com/") {
        rest
    } else {
        return None;
    };
    let clean = path.strip_suffix(".git").unwrap_or(path).trim_end_matches('/');
    if clean.contains('/') {
        Some(format!("https://github.com/{clean}"))
    } else {
        None
    }
}

fn run_checked_in(root: &Path, program: &str, args: &[&str]) -> Result<(), String> {
    let out = Command::new(program)
        .args(args)
        .current_dir(root)
        .output()
        .map_err(|e| format!("{program}: {e}"))?;
    if out.status.success() {
        Ok(())
    } else {
        let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
        let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
        let detail = if !stderr.is_empty() { stderr } else { stdout };
        Err(format!("{program} {} failed: {detail}", args.join(" ")))
    }
}

struct RepoContext {
    current: SemVer,
    rev: String,
    hash: String,
    branch: Option<String>,
    latest_tag: Option<String>,
    commits_since_tag: Option<String>,
    dirty_files: Vec<String>,
    dev_summary: Option<DevChangelogSummary>,
}

fn gather_context(root: &Path) -> Result<RepoContext, String> {
    let current = read_current_version(root)?;
    let rev = git_output(root, &["rev-list", "--count", "HEAD"]).unwrap_or_else(|| "0".to_string());
    let hash = git_output(root, &["rev-parse", "--short", "HEAD"]).unwrap_or_else(|| "unknown".to_string());
    let branch = git_output(root, &["symbolic-ref", "--short", "HEAD"]);
    let latest_tag = git_output(root, &["describe", "--tags", "--abbrev=0", "--match", "v*"]);
    let commits_since_tag = latest_tag
        .as_deref()
        .and_then(|tag| git_output(root, &["rev-list", "--count", &format!("{tag}..HEAD")]));
    let dirty_files = git_status_porcelain(root).unwrap_or_default();
    let dev_summary = fs::read_to_string(root.join(CHANGELOG_FILES[0].rel_path))
        .ok()
        .and_then(|s| summarize_dev_changelog(&s, CHANGELOG_FILES[0].dev_heading, 4));

    Ok(RepoContext {
        current,
        rev,
        hash,
        branch,
        latest_tag,
        commits_since_tag,
        dirty_files,
        dev_summary,
    })
}

fn print_context_overview(ctx: &RepoContext, show_samples: bool) {
    let tty = io::stdout().is_terminal();
    let bold = if tty { "\x1b[1m" } else { "" };
    let dim = if tty { "\x1b[2m" } else { "" };
    let yellow = if tty { "\x1b[33m" } else { "" };
    let green = if tty { "\x1b[32m" } else { "" };
    let reset = if tty { "\x1b[0m" } else { "" };

    println!("{bold}Ticker 版本状态{reset}");
    println!("  当前版本  : {green}{}{reset}  {dim}({}-r{}-{}){reset}", ctx.current, ctx.current, ctx.rev, ctx.hash);
    match (&ctx.latest_tag, &ctx.commits_since_tag) {
        (Some(tag), Some(cnt)) => println!("  最近标签  : {tag}  {dim}(之后新增 {cnt} 次提交){reset}"),
        (Some(tag), None) => println!("  最近标签  : {tag}"),
        (None, _) => println!("  最近标签  : {dim}(无){reset}"),
    }
    if let Some(branch) = &ctx.branch {
        println!("  当前分支  : {branch}");
    } else {
        println!("  当前分支  : {yellow}(detached HEAD){reset}");
    }
    println!("  版本源    : {INFO_PLIST_REL}");

    if let Some(summary) = &ctx.dev_summary {
        let dates_text = if summary.dates.is_empty() {
            String::new()
        } else {
            format!(" · {}", summary.dates.join(", "))
        };
        println!("  待发日志  : {} 条记录{dim}{dates_text}{reset}", summary.bullet_count);
        if show_samples {
            for item in &summary.sample_bullets {
                println!("              {dim}· {item}{reset}");
            }
            if summary.bullet_count > summary.sample_bullets.len() {
                println!(
                    "              {dim}· … 其余 {} 条{reset}",
                    summary.bullet_count - summary.sample_bullets.len()
                );
            }
        }
    } else {
        println!("  待发日志  : {yellow}CHANGELOG.md 的 Dev 区块为空{reset}");
    }

    if !ctx.dirty_files.is_empty() {
        println!(
            "  工作区    : {yellow}存在 {} 处未提交改动（自动提交与打标签将被禁用）{reset}",
            ctx.dirty_files.len()
        );
    }
}

fn cmd_status(args: &[String]) -> ExitCode {
    let mut check_only = false;
    let mut tag: Option<&str> = None;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--check" => {
                check_only = true;
                i += 1;
            }
            "--tag" if i + 1 < args.len() => {
                tag = Some(&args[i + 1]);
                i += 2;
            }
            "-h" | "--help" => {
                print_usage();
                return ExitCode::SUCCESS;
            }
            other => {
                eprintln!("version: unknown argument '{other}'");
                print_usage();
                return ExitCode::from(2);
            }
        }
    }

    let root = repo_root();
    let current = match read_current_version(&root) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("version: {e}");
            return ExitCode::from(1);
        }
    };

    if let Some(tag) = tag {
        let tag_base = match SemVer::parse_tag_base(tag) {
            Ok(v) => v,
            Err(e) => {
                eprintln!("version: {e}");
                return ExitCode::from(1);
            }
        };
        if tag_base != current {
            eprintln!(
                "version: tag '{tag}' expects base version {tag_base}, but {INFO_PLIST_REL} is at {current}. \
                 Run `make release` (or `make release TO={tag_base}`) before tagging."
            );
            return ExitCode::from(1);
        }
        if check_only {
            println!("version check ok: {current} (tag {tag})");
            return ExitCode::SUCCESS;
        }
    } else if check_only {
        println!("version check ok: {current}");
        return ExitCode::SUCCESS;
    }

    match gather_context(&root) {
        Ok(ctx) => {
            print_context_overview(&ctx, false);
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("version: {e}");
            ExitCode::from(1)
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
enum VersionChoice {
    Target(SemVer),
    PromptCustom,
    Cancel,
}

fn parse_version_choice(input: &str, current: SemVer) -> Result<VersionChoice, String> {
    let trimmed = input.trim();
    match trimmed.to_ascii_lowercase().as_str() {
        "" | "q" | "quit" | "exit" => Ok(VersionChoice::Cancel),
        "1" | "patch" => Ok(VersionChoice::Target(current.bump_patch())),
        "2" | "minor" => Ok(VersionChoice::Target(current.bump_minor())),
        "3" | "major" => Ok(VersionChoice::Target(current.bump_major())),
        "4" | "custom" => Ok(VersionChoice::PromptCustom),
        _ => SemVer::parse_input(trimmed).map(VersionChoice::Target),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ReleaseAction {
    FilesOnly,
    CommitOnly,
    CommitAndTag,
    CommitTagAndPush,
}

fn prompt_line(prompt: &str) -> Result<Option<String>, String> {
    print!("{prompt}");
    io::stdout().flush().map_err(|e| e.to_string())?;
    let mut line = String::new();
    let n = io::stdin().read_line(&mut line).map_err(|e| e.to_string())?;
    if n == 0 {
        return Ok(None);
    }
    Ok(Some(line.trim().to_string()))
}

struct PlannedWrite {
    rel_path: &'static str,
    abs_path: PathBuf,
    content: String,
    note: String,
}

fn build_plan(
    root: &Path,
    current: SemVer,
    next: SemVer,
    update_changelog: bool,
) -> Result<(Vec<PlannedWrite>, Vec<String>), String> {
    let mut writes = Vec::new();
    let mut notes = Vec::new();
    let next_str = next.to_string();
    let tag_name = format!("v{next}");

    let plist_path = root.join(INFO_PLIST_REL);
    let plist_original = fs::read_to_string(&plist_path)
        .map_err(|e| format!("{INFO_PLIST_REL}: {e}"))?;
    let plist_updated = replace_plist_version(&plist_original, &next_str)
        .map_err(|e| format!("{INFO_PLIST_REL}: {e}"))?;
    writes.push(PlannedWrite {
        rel_path: INFO_PLIST_REL,
        abs_path: plist_path,
        content: plist_updated,
        note: format!("{current} -> {next}"),
    });

    if update_changelog {
        for spec in CHANGELOG_FILES {
            let abs_path = root.join(spec.rel_path);
            let Ok(original) = fs::read_to_string(&abs_path) else {
                continue;
            };
            match promote_changelog(&original, spec.dev_heading, next) {
                PromoteOutcome::Updated(updated) => {
                    writes.push(PlannedWrite {
                        rel_path: spec.rel_path,
                        abs_path,
                        content: updated,
                        note: format!("归档 '{}' -> '## {tag_name}'", spec.dev_heading),
                    });
                }
                PromoteOutcome::AlreadyExists => {
                    notes.push(format!("{}: 已存在 '## {tag_name}'（跳过）", spec.rel_path));
                }
                PromoteOutcome::EmptyDev => {
                    notes.push(format!("{}: '{}' 暂无记录（跳过）", spec.rel_path, spec.dev_heading));
                }
                PromoteOutcome::MissingDev => {
                    notes.push(format!("{}: 未找到 '{}' 标题（跳过）", spec.rel_path, spec.dev_heading));
                }
            }
        }
    }

    Ok((writes, notes))
}

fn execute_release(
    root: &Path,
    branch: Option<&str>,
    current: SemVer,
    next: SemVer,
    writes: &[PlannedWrite],
    notes: &[String],
    action: ReleaseAction,
    dry_run: bool,
) -> Result<(), String> {
    let tag_name = format!("v{next}");
    let prefix = if dry_run { "[dry-run] " } else { "" };

    println!("\n{prefix}版本升级: {current} -> {next} ({tag_name})");
    for w in writes {
        println!("  {prefix}更新 {} ({})", w.rel_path, w.note);
    }
    for note in notes {
        println!("  {prefix}提示 {note}");
    }

    let needs_commit = matches!(
        action,
        ReleaseAction::CommitOnly | ReleaseAction::CommitAndTag | ReleaseAction::CommitTagAndPush
    );
    let needs_tag = matches!(
        action,
        ReleaseAction::CommitAndTag | ReleaseAction::CommitTagAndPush
    );
    let needs_push = matches!(action, ReleaseAction::CommitTagAndPush);

    if dry_run {
        if needs_commit {
            println!("  [dry-run] git commit -m \"chore(release): 升级版本至 {tag_name}\"");
        }
        if needs_tag {
            println!("  [dry-run] git tag -a {tag_name} -m \"Ticker {tag_name}\"");
        }
        if needs_push {
            let b = branch.unwrap_or("main");
            println!("  [dry-run] git push origin {b} {tag_name}");
        }
        return Ok(());
    }

    for w in writes {
        fs::write(&w.abs_path, &w.content)
            .map_err(|e| format!("failed to write {}: {e}", w.rel_path))?;
    }

    run_checked_in(root, "/usr/bin/plutil", &["-lint", INFO_PLIST_REL])?;

    if !needs_commit {
        let b = branch.unwrap_or("main");
        println!("\n已完成文件更新，后续可按需执行：");
        println!("  git diff");
        println!("  git add -u && git commit -m \"chore(release): 升级版本至 {tag_name}\"");
        println!("  git tag -a {tag_name} -m \"Ticker {tag_name}\" && git push origin {b} {tag_name}");
        return Ok(());
    }

    let mut add_args = vec!["add", "--"];
    for w in writes {
        add_args.push(w.rel_path);
    }
    run_checked_in(root, "git", &add_args)?;

    let commit_msg = format!("chore(release): 升级版本至 {tag_name}");
    run_checked_in(root, "git", &["commit", "-m", &commit_msg])?;
    println!("\n已提交  : {commit_msg}");

    if needs_tag {
        let tag_msg = format!("Ticker {tag_name}");
        run_checked_in(root, "git", &["tag", "-a", &tag_name, "-m", &tag_msg])?;
        println!("已打标签: {tag_name}");
    }

    if needs_push {
        let target_branch = branch.ok_or_else(|| {
            "cannot push from detached HEAD; checkout a branch and push manually".to_string()
        })?;
        println!("正在推送到 origin ({target_branch}, {tag_name})...");
        run_checked_in(root, "git", &["push", "origin", target_branch, &tag_name])?;
        println!("已推送  : origin {target_branch} + {tag_name}");
        if let Some(repo_url) = github_repo_url(root) {
            println!("发布进度: {repo_url}/actions");
        }
    } else if needs_tag {
        let b = branch.unwrap_or("main");
        println!("\n下一步（推送后自动触发 GitHub Release）：");
        println!("  git push origin {b} {tag_name}");
        println!("如需撤回本次提交与标签：");
        println!("  git tag -d {tag_name} && git reset --soft HEAD~1");
    } else {
        let b = branch.unwrap_or("main");
        println!("\n下一步：");
        println!("  git tag -a {tag_name} -m \"Ticker {tag_name}\"");
        println!("  git push origin {b} {tag_name}");
    }

    Ok(())
}

fn run_interactive_wizard(root: &Path, dry_run: bool) -> ExitCode {
    let ctx = match gather_context(root) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("release: {e}");
            return ExitCode::from(1);
        }
    };

    print_context_overview(&ctx, true);
    println!();

    let patch = ctx.current.bump_patch();
    let minor = ctx.current.bump_minor();
    let major = ctx.current.bump_major();

    let next = loop {
        println!("选择新版本（也可直接输入版本号如 0.2.0）：");
        println!("  1) patch  -> {patch}");
        println!("  2) minor  -> {minor}");
        println!("  3) major  -> {major}");
        println!("  4) 自定义版本号");
        println!("  q) 取消");

        let answer = match prompt_line("> [1-4/q]: ") {
            Ok(Some(s)) => s,
            Ok(None) => {
                println!("\n已取消。");
                return ExitCode::SUCCESS;
            }
            Err(e) => {
                eprintln!("release: {e}");
                return ExitCode::from(1);
            }
        };

        let candidate = match parse_version_choice(&answer, ctx.current) {
            Ok(VersionChoice::Cancel) => {
                println!("已取消。");
                return ExitCode::SUCCESS;
            }
            Ok(VersionChoice::Target(v)) => v,
            Ok(VersionChoice::PromptCustom) => match prompt_line("输入目标版本号 (MAJOR.MINOR.PATCH): ") {
                Ok(Some(s)) if !s.is_empty() => match SemVer::parse_input(&s) {
                    Ok(v) => v,
                    Err(e) => {
                        println!("  {e}\n");
                        continue;
                    }
                },
                Ok(_) => {
                    println!("已取消。");
                    return ExitCode::SUCCESS;
                }
                Err(e) => {
                    eprintln!("release: {e}");
                    return ExitCode::from(1);
                }
            },
            Err(e) => {
                println!("  无效输入：{e}\n");
                continue;
            }
        };

        if candidate <= ctx.current {
            println!("  目标版本 {candidate} 必须大于当前版本 {}。\n", ctx.current);
            continue;
        }
        let tag_name = format!("v{candidate}");
        if git_tag_exists(root, &tag_name) {
            println!("  本地已存在标签 {tag_name}，请选择其他版本。\n");
            continue;
        }
        break candidate;
    };

    let update_changelog = if ctx.dev_summary.is_some() {
        match prompt_line(&format!("\n同步归档中英文 CHANGELOG 的 Dev 区块为 v{next}？[Y/n]: ")) {
            Ok(Some(s)) => !matches!(s.to_ascii_lowercase().as_str(), "n" | "no"),
            Ok(None) => {
                println!("\n已取消。");
                return ExitCode::SUCCESS;
            }
            Err(e) => {
                eprintln!("release: {e}");
                return ExitCode::from(1);
            }
        }
    } else {
        false
    };

    let (writes, notes) = match build_plan(root, ctx.current, next, update_changelog) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("release: {e}");
            return ExitCode::from(1);
        }
    };

    println!("\n变更预览（{} -> {}）：", ctx.current, next);
    for w in &writes {
        println!("  · {} ({})", w.rel_path, w.note);
    }
    for note in &notes {
        println!("  · [跳过] {note}");
    }

    let can_git_commit = ctx.dirty_files.is_empty();
    let can_git_push = can_git_commit && ctx.branch.is_some();
    let action = loop {
        println!("\n选择执行方式：");
        if can_git_push {
            let b = ctx.branch.as_deref().unwrap_or("main");
            println!("  1) 更新文件 + 提交 + 打标签 v{next} + 推送 origin/{b} 触发发布");
            println!("  2) 更新文件 + 提交 + 打标签 v{next}（暂不推送，默认）");
            println!("  3) 仅更新文件（稍后自行检查与提交）");
            println!("  q) 取消");
            let choice = match prompt_line("> [1-3/q] (默认 2): ") {
                Ok(Some(s)) => s,
                Ok(None) => {
                    println!("\n已取消。");
                    return ExitCode::SUCCESS;
                }
                Err(e) => {
                    eprintln!("release: {e}");
                    return ExitCode::from(1);
                }
            };
            match choice.to_ascii_lowercase().as_str() {
                "" | "2" => break ReleaseAction::CommitAndTag,
                "1" => break ReleaseAction::CommitTagAndPush,
                "3" => break ReleaseAction::FilesOnly,
                "q" | "quit" => {
                    println!("已取消。");
                    return ExitCode::SUCCESS;
                }
                _ => println!("  请输入 1、2、3 或 q。"),
            }
        } else if can_git_commit {
            println!("  1) 更新文件 + 提交 + 打标签 v{next}（detached HEAD，不自动推送）");
            println!("  2) 仅更新文件（默认）");
            println!("  q) 取消");
            let choice = match prompt_line("> [1-2/q] (默认 2): ") {
                Ok(Some(s)) => s,
                Ok(None) => {
                    println!("\n已取消。");
                    return ExitCode::SUCCESS;
                }
                Err(e) => {
                    eprintln!("release: {e}");
                    return ExitCode::from(1);
                }
            };
            match choice.to_ascii_lowercase().as_str() {
                "1" => break ReleaseAction::CommitAndTag,
                "" | "2" => break ReleaseAction::FilesOnly,
                "q" | "quit" => {
                    println!("已取消。");
                    return ExitCode::SUCCESS;
                }
                _ => println!("  请输入 1、2 或 q。"),
            }
        } else {
            println!("  1) 仅更新文件（工作区有未提交改动，已禁用自动提交与打标签）");
            println!("  q) 取消");
            let choice = match prompt_line("> [1/q] (默认 1): ") {
                Ok(Some(s)) => s,
                Ok(None) => {
                    println!("\n已取消。");
                    return ExitCode::SUCCESS;
                }
                Err(e) => {
                    eprintln!("release: {e}");
                    return ExitCode::from(1);
                }
            };
            match choice.to_ascii_lowercase().as_str() {
                "" | "1" => break ReleaseAction::FilesOnly,
                "q" | "quit" => {
                    println!("已取消。");
                    return ExitCode::SUCCESS;
                }
                _ => println!("  请输入 1 或 q。"),
            }
        }
    };

    match execute_release(
        root,
        ctx.branch.as_deref(),
        ctx.current,
        next,
        &writes,
        &notes,
        action,
        dry_run,
    ) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("release: {e}");
            ExitCode::from(1)
        }
    }
}

fn cmd_release(args: &[String]) -> ExitCode {
    let mut target: Option<&str> = None;
    let mut dry_run = false;
    let mut update_changelog = true;
    let mut do_commit = false;
    let mut do_tag = false;
    let mut do_push = false;
    let mut allow_downgrade = false;

    for arg in args {
        match arg.as_str() {
            "--dry-run" => dry_run = true,
            "--no-changelog" => update_changelog = false,
            "--commit" => do_commit = true,
            "--tag" => {
                do_commit = true;
                do_tag = true;
            }
            "--push" => {
                do_commit = true;
                do_tag = true;
                do_push = true;
            }
            "--allow-downgrade" => allow_downgrade = true,
            "-h" | "--help" => {
                print_usage();
                return ExitCode::SUCCESS;
            }
            s if s.starts_with('-') => {
                eprintln!("version release: unknown flag '{s}'");
                print_usage();
                return ExitCode::from(2);
            }
            s => {
                if target.is_some() {
                    eprintln!("version release: unexpected extra argument '{s}'");
                    return ExitCode::from(2);
                }
                target = Some(s);
            }
        }
    }

    let root = repo_root();
    let Some(target) = target else {
        return run_interactive_wizard(&root, dry_run);
    };

    let ctx = match gather_context(&root) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("version release: {e}");
            return ExitCode::from(1);
        }
    };

    let next = match target {
        "patch" => ctx.current.bump_patch(),
        "minor" => ctx.current.bump_minor(),
        "major" => ctx.current.bump_major(),
        explicit => match SemVer::parse_input(explicit) {
            Ok(v) => v,
            Err(e) => {
                eprintln!("version release: {e}");
                return ExitCode::from(2);
            }
        },
    };

    if next < ctx.current && !allow_downgrade {
        eprintln!(
            "version release: target {next} is older than current {} (pass --allow-downgrade to override)",
            ctx.current
        );
        return ExitCode::from(1);
    }
    if next == ctx.current {
        eprintln!("version release: already at {}", ctx.current);
        return ExitCode::from(1);
    }

    let tag_name = format!("v{next}");
    if do_tag && git_tag_exists(&root, &tag_name) {
        eprintln!("version release: git tag '{tag_name}' already exists");
        return ExitCode::from(1);
    }
    if do_commit && !ctx.dirty_files.is_empty() {
        eprintln!(
            "version release: working tree has uncommitted changes; commit or stash them before using --commit/--tag/--push:"
        );
        for line in ctx.dirty_files.iter().take(10) {
            eprintln!("  {line}");
        }
        return ExitCode::from(1);
    }

    let (writes, notes) = match build_plan(&root, ctx.current, next, update_changelog) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("version release: {e}");
            return ExitCode::from(1);
        }
    };

    let action = if do_push {
        ReleaseAction::CommitTagAndPush
    } else if do_tag {
        ReleaseAction::CommitAndTag
    } else if do_commit {
        ReleaseAction::CommitOnly
    } else {
        ReleaseAction::FilesOnly
    };

    match execute_release(
        &root,
        ctx.branch.as_deref(),
        ctx.current,
        next,
        &writes,
        &notes,
        action,
        dry_run,
    ) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("version release: {e}");
            ExitCode::from(1)
        }
    }
}

fn cmd_changelog(args: &[String]) -> ExitCode {
    if args.len() != 1 || matches!(args[0].as_str(), "-h" | "--help") {
        eprintln!("Usage: ticker-scripts version changelog <tag>");
        return ExitCode::from(2);
    }
    let tag = &args[0];
    let path = repo_root().join("CHANGELOG.md");
    let content = match fs::read_to_string(&path) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("version changelog: {}: {e}", path.display());
            return ExitCode::from(1);
        }
    };
    match extract_changelog_section(&content, tag) {
        Some(section) => {
            println!("{section}");
            ExitCode::SUCCESS
        }
        None => {
            eprintln!("version changelog: no section found for '{tag}' in CHANGELOG.md");
            ExitCode::from(1)
        }
    }
}

fn print_usage() {
    eprintln!(
        "Usage:\n\
         \x20 ticker-scripts version [--check] [--tag <vX.Y.Z[-pre]>]\n\
         \x20 ticker-scripts version release [<patch|minor|major|X.Y.Z>] [--dry-run] [--no-changelog] [--commit] [--tag] [--push] [--allow-downgrade]\n\
         \x20 ticker-scripts version changelog <tag>"
    );
}

pub fn run(args: &[String]) -> ExitCode {
    let Some(first) = args.first() else {
        return cmd_status(&[]);
    };
    match first.as_str() {
        "release" | "bump" => cmd_release(&args[1..]),
        "changelog" => cmd_changelog(&args[1..]),
        "status" => cmd_status(&args[1..]),
        _ => cmd_status(args),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_and_bumps_semver() {
        let v = SemVer::parse("0.1.0").unwrap();
        assert_eq!(v.bump_patch().to_string(), "0.1.1");
        assert_eq!(v.bump_minor().to_string(), "0.2.0");
        assert_eq!(v.bump_major().to_string(), "1.0.0");
        assert_eq!(SemVer::parse_input("v1.2.3").unwrap().to_string(), "1.2.3");
        assert!(SemVer::parse("01.2.3").is_err());
        assert!(SemVer::parse("1.2").is_err());
        assert!(SemVer::parse("1.2.3.4").is_err());
        assert!(SemVer::parse("1.2.3-beta.1").is_err());
    }

    #[test]
    fn parses_release_tags() {
        assert_eq!(SemVer::parse_tag_base("v0.2.0").unwrap().to_string(), "0.2.0");
        assert_eq!(SemVer::parse_tag_base("v0.2.0-beta.1").unwrap().to_string(), "0.2.0");
        assert!(SemVer::parse_tag_base("0.2.0").is_err());
        assert!(SemVer::parse_tag_base("v0.2.0-").is_err());
        assert!(SemVer::parse_tag_base("v0.2.0-bad!").is_err());
    }

    #[test]
    fn parses_interactive_version_choices() {
        let cur = SemVer::parse("0.1.0").unwrap();
        assert_eq!(
            parse_version_choice("1", cur).unwrap(),
            VersionChoice::Target(SemVer::parse("0.1.1").unwrap())
        );
        assert_eq!(
            parse_version_choice("minor", cur).unwrap(),
            VersionChoice::Target(SemVer::parse("0.2.0").unwrap())
        );
        assert_eq!(
            parse_version_choice("v0.3.0", cur).unwrap(),
            VersionChoice::Target(SemVer::parse("0.3.0").unwrap())
        );
        assert_eq!(parse_version_choice("4", cur).unwrap(), VersionChoice::PromptCustom);
        assert_eq!(parse_version_choice("q", cur).unwrap(), VersionChoice::Cancel);
        assert_eq!(parse_version_choice("", cur).unwrap(), VersionChoice::Cancel);
        assert!(parse_version_choice("nope", cur).is_err());
    }

    #[test]
    fn replaces_plist_version_preserving_layout() {
        let sample = "\t<key>CFBundleShortVersionString</key>\n\t<string>0.1.0</string>\n\t<key>CFBundleVersion</key>\n\t<string>1</string>\n";
        assert_eq!(read_plist_version(sample).unwrap(), "0.1.0");
        let updated = replace_plist_version(sample, "0.2.0").unwrap();
        assert_eq!(
            updated,
            "\t<key>CFBundleShortVersionString</key>\n\t<string>0.2.0</string>\n\t<key>CFBundleVersion</key>\n\t<string>1</string>\n"
        );
    }

    #[test]
    fn summarizes_promotes_and_extracts_changelog() {
        let sample = "# 更新日志\n\n## Dev 开发中\n\n### 2026-12-09\n\n- 新增功能 A。\n- 优化性能 B。\n\n---\n\n## v0.1.0\n\n- 首个版本。\n";
        let summary = summarize_dev_changelog(sample, "## Dev 开发中", 1).unwrap();
        assert_eq!(summary.dates, vec!["2026-12-09"]);
        assert_eq!(summary.bullet_count, 2);
        assert_eq!(summary.sample_bullets, vec!["新增功能 A。"]);

        let PromoteOutcome::Updated(promoted) =
            promote_changelog(sample, "## Dev 开发中", SemVer::parse("0.2.0").unwrap())
        else {
            panic!("expected Updated");
        };
        assert!(promoted.contains("## Dev 开发中\n\n---\n\n## v0.2.0\n\n### 2026-12-09"));
        assert!(summarize_dev_changelog(&promoted, "## Dev 开发中", 4).is_none());
        assert_eq!(
            promote_changelog(&promoted, "## Dev 开发中", SemVer::parse("0.3.0").unwrap()),
            PromoteOutcome::EmptyDev
        );
        assert_eq!(
            promote_changelog(&promoted, "## Dev 开发中", SemVer::parse("0.2.0").unwrap()),
            PromoteOutcome::AlreadyExists
        );

        let extracted = extract_changelog_section(&promoted, "v0.2.0").unwrap();
        assert_eq!(extracted, "### 2026-12-09\n\n- 新增功能 A。\n- 优化性能 B。");
        let fallback = extract_changelog_section(&promoted, "v0.2.0-rc.1").unwrap();
        assert_eq!(fallback, extracted);
        assert!(extract_changelog_section(&promoted, "v9.9.9").is_none());
    }
}
