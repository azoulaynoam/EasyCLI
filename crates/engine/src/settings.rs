use std::fs;
use std::io;

use crate::paths;

pub const ENABLED_FILE: &str = "enabled";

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