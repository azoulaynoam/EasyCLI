use std::collections::HashMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde::Serialize;

use crate::paths::{self, config_dir};

const DEFAULT_REPO: &str = "https://github.com/azoulaynoam/EasyCLI.git";
const DEFAULT_BRANCH: &str = "main";
const DEFAULT_REMOTE_RAW_BASE: &str =
    "https://raw.githubusercontent.com/azoulaynoam/EasyCLI/main";

#[derive(Debug, Clone, Serialize)]
pub struct UpdateStatus {
    pub local_version: String,
    pub remote_version: String,
    pub local_commit: Option<String>,
    pub remote_commit: Option<String>,
    pub update_available: bool,
    pub source_root: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

pub fn local_version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

pub fn check_update() -> UpdateStatus {
    let meta = load_install_meta();
    let local_version = local_version().to_string();
    let local_commit = meta.get("EASYCLI_INSTALLED_COMMIT").cloned();
    let source_root = meta.get("EASYCLI_SOURCE_ROOT").cloned();

    let branch = meta
        .get("EASYCLI_BRANCH")
        .map(String::as_str)
        .unwrap_or(DEFAULT_BRANCH);
    let repo = meta
        .get("EASYCLI_REPO")
        .map(String::as_str)
        .unwrap_or(DEFAULT_REPO);

    let remote_raw = meta
        .get("EASYCLI_REMOTE_RAW")
        .cloned()
        .unwrap_or_else(|| format!("https://raw.githubusercontent.com/azoulaynoam/EasyCLI/{branch}"));

    let (remote_version, remote_commit, error) =
        match fetch_remote_info(&remote_raw, repo, branch) {
            Ok(v) => (v.0, v.1, None),
            Err(e) => (String::new(), None, Some(e.to_string())),
        };

    let version_newer = !remote_version.is_empty() && remote_version != local_version;
    let commit_ahead = matches!(
        (local_commit.as_deref(), remote_commit.as_deref()),
        (Some(local), Some(remote)) if local != remote
    );
    // Ignore remote-only commit when local commit is unknown (avoids 1.0.2 → 1.0.2).
    let update_available = error.is_none() && (version_newer || commit_ahead);

    UpdateStatus {
        local_version,
        remote_version,
        local_commit,
        remote_commit,
        update_available,
        source_root,
        error,
    }
}

/// Pull the install source and run `install/install.sh` (used by the menu bar app).
pub fn run_update(detach: bool) -> io::Result<()> {
    if detach {
        return spawn_detached_update();
    }
    run_update_sync()
}

fn run_update_sync() -> io::Result<()> {
    let meta = load_install_meta();
    let root = ensure_source_tree(&meta)?;
    let install_sh = root.join("install").join("install.sh");
    if !install_sh.is_file() {
        return Err(io::Error::new(
            io::ErrorKind::NotFound,
            format!("missing {}", install_sh.display()),
        ));
    }

    record_install_meta(&root, &meta)?;

    let status = Command::new("bash")
        .arg(&install_sh)
        .current_dir(&root)
        .env(
            "PATH",
            augmented_path(),
        )
        .status()?;
    if status.success() {
        Ok(())
    } else {
        Err(io::Error::new(
            io::ErrorKind::Other,
            format!("install.sh exited with {status}"),
        ))
    }
}

fn spawn_detached_update() -> io::Result<()> {
    let bin = std::env::current_exe()?;
    let share = dirs::home_dir()
        .map(|h| h.join(".local/share/easycli"))
        .unwrap_or_else(|| paths::state_dir().join("share"));
    let _ = fs::create_dir_all(&share);
    let script_path = share.join("run-update.sh");
    let log_path = share.join("update.log");
    let lock_path = share.join("updating");
    let bin_parent = bin
        .parent()
        .map(|p| p.display().to_string())
        .unwrap_or_else(|| "/usr/local/bin".into());
    let script = format!(
        r#"#!/usr/bin/env bash
set -uo pipefail
LOCK="{lock}"
trap 'rm -f "$LOCK"' EXIT
printf '%s' "$$" >"$LOCK"
exec >>"{log}" 2>&1
echo "=== easycli update $(date) ==="
source "$HOME/.cargo/env" 2>/dev/null || true
export PATH="{bin_parent}:$HOME/.local/bin:$HOME/.cargo/bin:/usr/bin:/bin:/usr/sbin:/sbin"
"{bin}" update
"#,
        log = log_path.display(),
        lock = lock_path.display(),
        bin = bin.display(),
        bin_parent = bin_parent,
    );
    fs::write(&script_path, script)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&script_path, fs::Permissions::from_mode(0o755))?;
    }
    Command::new("nohup")
        .arg(&script_path)
        .spawn()?;
    Ok(())
}

fn augmented_path() -> String {
    let home = dirs::home_dir().map(|h| h.display().to_string()).unwrap_or_default();
    format!(
        "{home}/.local/bin:{home}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    )
}

pub fn record_install_meta(root: &Path, existing: &HashMap<String, String>) -> io::Result<()> {
    let mut meta = existing.clone();
    meta.insert(
        "EASYCLI_SOURCE_ROOT".into(),
        root.canonicalize()
            .unwrap_or_else(|_| root.to_path_buf())
            .display()
            .to_string(),
    );
    meta.entry("EASYCLI_REPO".into())
        .or_insert_with(|| DEFAULT_REPO.to_string());
    meta.entry("EASYCLI_BRANCH".into())
        .or_insert_with(|| DEFAULT_BRANCH.to_string());
    meta.insert(
        "EASYCLI_REMOTE_RAW".into(),
        format!(
            "https://raw.githubusercontent.com/azoulaynoam/EasyCLI/{}",
            meta.get("EASYCLI_BRANCH")
                .map(String::as_str)
                .unwrap_or(DEFAULT_BRANCH)
        ),
    );
    meta.insert(
        "EASYCLI_INSTALLED_VERSION".into(),
        local_version().to_string(),
    );
  meta.insert(
        "EASYCLI_INSTALLED_COMMIT".into(),
        git_head(root).unwrap_or_default(),
    );
    write_install_meta(&meta)
}

fn ensure_source_tree(meta: &HashMap<String, String>) -> io::Result<PathBuf> {
    if let Some(root) = meta.get("EASYCLI_SOURCE_ROOT") {
        let path = PathBuf::from(root);
        if path.join(".git").is_dir() {
            git_pull(&path)?;
            return Ok(path);
        }
        if path.join("install").join("install.sh").is_file() {
            return Ok(path);
        }
    }

    let cache = source_cache_dir();
    fs::create_dir_all(&cache)?;
    let repo = meta
        .get("EASYCLI_REPO")
        .map(String::as_str)
        .unwrap_or(DEFAULT_REPO);
    let branch = meta
        .get("EASYCLI_BRANCH")
        .map(String::as_str)
        .unwrap_or(DEFAULT_BRANCH);

    if cache.join(".git").is_dir() {
        git_pull(&cache)?;
    } else if cache.join("install").join("install.sh").is_file() {
        // Non-git checkout; cannot pull.
    } else {
        fs::create_dir_all(cache.parent().unwrap_or(Path::new(".")))?;
        if cache.exists() {
            fs::remove_dir_all(&cache)?;
        }
        let status = Command::new("git")
            .args([
                "clone",
                "--depth",
                "1",
                "--branch",
                branch,
                repo,
                &cache.to_string_lossy(),
            ])
            .status()?;
        if !status.success() {
            return Err(io::Error::new(
                io::ErrorKind::Other,
                "git clone failed",
            ));
        }
    }

    let mut updated = meta.clone();
    updated.insert("EASYCLI_SOURCE_ROOT".into(), cache.display().to_string());
    let _ = write_install_meta(&updated);

    Ok(cache)
}

fn source_cache_dir() -> PathBuf {
    config_dir().join("source")
}

fn git_pull(root: &Path) -> io::Result<()> {
    let fetch = Command::new("git")
        .args(["fetch", "--quiet", "origin"])
        .current_dir(root)
        .status()?;
    if !fetch.success() {
        return Err(io::Error::new(io::ErrorKind::Other, "git fetch failed"));
    }
    let branch = git_output(root, &["rev-parse", "--abbrev-ref", "HEAD"])
        .unwrap_or_else(|| DEFAULT_BRANCH.to_string());
    let merge = Command::new("git")
        .args(["merge", "--ff-only", &format!("origin/{branch}")])
        .current_dir(root)
        .status()?;
    if !merge.success() {
        let pull = Command::new("git")
            .args(["pull", "--ff-only", "origin", &branch])
            .current_dir(root)
            .status()?;
        if !pull.success() {
            return Err(io::Error::new(io::ErrorKind::Other, "git pull failed"));
        }
    }
    Ok(())
}

fn git_head(root: &Path) -> Option<String> {
    let out = git_output(root, &["rev-parse", "HEAD"]);
    out.filter(|s| !s.is_empty())
}

fn git_output(root: &Path, args: &[&str]) -> Option<String> {
    let out = Command::new("git").args(args).current_dir(root).output().ok()?;
    if !out.status.success() {
        return None;
    }
    let s = String::from_utf8_lossy(&out.stdout).trim().to_string();
    if s.is_empty() {
        None
    } else {
        Some(s)
    }
}

fn fetch_remote_info(
    remote_raw_base: &str,
    repo: &str,
    branch: &str,
) -> io::Result<(String, Option<String>)> {
    let cargo_url = format!("{remote_raw_base}/Cargo.toml");
    let cargo_text = curl_get(&cargo_url)?;
    let remote_version = parse_workspace_version(&cargo_text).unwrap_or_default();
    let remote_commit = fetch_remote_commit_sha(repo, branch);
    Ok((remote_version, remote_commit))
}

fn fetch_remote_commit_sha(repo: &str, branch: &str) -> Option<String> {
    let url = format!(
        "https://api.github.com/repos/{}/commits/{}",
        github_slug(repo)?,
        branch
    );
    let json = curl_get(&url).ok()?;
    parse_json_sha(&json)
}

fn github_slug(repo: &str) -> Option<&str> {
    repo.strip_prefix("https://github.com/")
        .or_else(|| repo.strip_prefix("http://github.com/"))
        .map(|s| s.trim_end_matches(".git"))
}

fn parse_json_sha(json: &str) -> Option<String> {
    let needle = "\"sha\":\"";
    let start = json.find(needle).map(|i| i + needle.len())?;
    let sha: String = json[start..].chars().take(40).collect();
    if sha.len() >= 7 {
        Some(sha)
    } else {
        None
    }
}

fn parse_workspace_version(cargo_toml: &str) -> Option<String> {
    let mut in_workspace_package = false;
    for line in cargo_toml.lines() {
        let line = line.trim();
        if line == "[workspace.package]" {
            in_workspace_package = true;
            continue;
        }
        if in_workspace_package && line.starts_with('[') {
            break;
        }
        if in_workspace_package && line.starts_with("version") {
            return parse_toml_string_value(line);
        }
    }
    None
}

fn parse_toml_string_value(line: &str) -> Option<String> {
    let (_, rhs) = line.split_once('=')?;
    let rhs = rhs.trim().trim_matches('"').trim();
    if rhs.is_empty() {
        None
    } else {
        Some(rhs.to_string())
    }
}

fn curl_get(url: &str) -> io::Result<String> {
    let out = Command::new("curl")
        .args([
            "-sfL",
            "--connect-timeout",
            "10",
            "--max-time",
            "30",
            "-H",
            "Accept: application/json",
            "-H",
            "User-Agent: easycli-updater",
            url,
        ])
        .output()?;
    if !out.status.success() {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            format!("curl failed for {url}"),
        ));
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

pub fn load_install_meta() -> HashMap<String, String> {
    let path = config_dir().join("install.env");
    let Ok(text) = fs::read_to_string(&path) else {
        return default_install_meta();
    };
    let mut map = HashMap::new();
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if let Some((k, v)) = line.split_once('=') {
            map.insert(k.trim().to_string(), v.trim().to_string());
        }
    }
    if !map.contains_key("EASYCLI_REPO") {
        map.insert("EASYCLI_REPO".into(), DEFAULT_REPO.to_string());
    }
    if !map.contains_key("EASYCLI_BRANCH") {
        map.insert("EASYCLI_BRANCH".into(), DEFAULT_BRANCH.to_string());
    }
    if !map.contains_key("EASYCLI_REMOTE_RAW") {
        map.insert(
            "EASYCLI_REMOTE_RAW".into(),
            DEFAULT_REMOTE_RAW_BASE.to_string(),
        );
    }
    map
}

fn default_install_meta() -> HashMap<String, String> {
    HashMap::from([
        ("EASYCLI_REPO".into(), DEFAULT_REPO.to_string()),
        ("EASYCLI_BRANCH".into(), DEFAULT_BRANCH.to_string()),
        (
            "EASYCLI_REMOTE_RAW".into(),
            DEFAULT_REMOTE_RAW_BASE.to_string(),
        ),
    ])
}

pub fn write_install_meta(map: &HashMap<String, String>) -> io::Result<()> {
    let dir = config_dir();
    fs::create_dir_all(&dir)?;
    let path = dir.join("install.env");
    let mut lines = Vec::new();
    for (k, v) in map {
        lines.push(format!("{k}={v}"));
    }
    lines.sort();
    fs::write(path, format!("{}\n", lines.join("\n")))
}