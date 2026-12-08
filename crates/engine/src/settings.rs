use std::fs;
use std::io;

use crate::paths;

pub const ENABLED_FILE: &str = "enabled";
pub const CASE_SENSITIVE_FILE: &str = "case_sensitive";

/// Default is on when the file is missing.
pub fn is_enabled() -> bool {
    let path = paths::state_dir().join(ENABLED_FILE);
    match fs::read_to_string(&path) {
        Ok(s) => s.trim() != "0" && !s.trim().eq_ignore_ascii_case("false"),
        Err(_) => true,
    }
}

pub fn set_enabled(on: bool) -> io::Result<()> {
    let dir = paths::state_dir();
    fs::create_dir_all(&dir)?;
    let path = dir.join(ENABLED_FILE);
    fs::write(path, if on { b"1\n" } else { b"0\n" })
}

pub fn toggle_enabled() -> io::Result<bool> {
    let next = !is_enabled();
    set_enabled(next)?;
    Ok(next)
}

/// Default is case-sensitive when the file is missing.
pub fn is_case_sensitive() -> bool {
    let path = paths::state_dir().join(CASE_SENSITIVE_FILE);
    match fs::read_to_string(&path) {
        Ok(s) => s.trim() != "0" && !s.trim().eq_ignore_ascii_case("false"),
        Err(_) => true,
    }
}

pub fn set_case_sensitive(on: bool) -> io::Result<()> {
    let dir = paths::state_dir();
    fs::create_dir_all(&dir)?;
    let path = dir.join(CASE_SENSITIVE_FILE);
    fs::write(path, if on { b"1\n" } else { b"0\n" })
}

pub fn toggle_case_sensitive() -> io::Result<bool> {
    let next = !is_case_sensitive();
    set_case_sensitive(next)?;
    Ok(next)
}

/// Whether `candidate` begins with `prefix`, honoring the case-sensitive setting.
pub fn prefix_matches(candidate: &str, prefix: &str) -> bool {
    if prefix.is_empty() {
        return true;
    }
    if is_case_sensitive() {
        candidate.starts_with(prefix)
    } else {
        candidate
            .get(..prefix.len())
            .is_some_and(|head| head.eq_ignore_ascii_case(prefix))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::PathBuf;

    fn with_case_sensitive_file(on: bool, f: impl FnOnce()) {
        let dir = paths::state_dir();
        let _ = fs::create_dir_all(&dir);
        let path: PathBuf = dir.join(CASE_SENSITIVE_FILE);
        if on {
            let _ = fs::remove_file(&path);
        } else {
            let _ = fs::write(&path, b"0\n");
        }
        f();
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn prefix_matches_respects_case_setting() {
        with_case_sensitive_file(true, || {
            assert!(prefix_matches("Documents", "Doc"));
            assert!(!prefix_matches("documents", "Doc"));
        });
        with_case_sensitive_file(false, || {
            assert!(prefix_matches("Documents", "doc"));
            assert!(prefix_matches("documents", "DOC"));
        });
    }
}