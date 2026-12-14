use std::path::PathBuf;

pub const APP_DIR_NAME: &str = "easycli";
const LEGACY_APP_DIR_NAME: &str = "cli-autocomplete";

/// Prefer `name`, then legacy `legacy_name` (pre–1.0.2 env vars).
pub fn env_with_legacy(name: &str, legacy_name: &str) -> Option<String> {
    std::env::var(name)
        .ok()
        .filter(|s| !s.is_empty())
        .or_else(|| std::env::var(legacy_name).ok().filter(|s| !s.is_empty()))
}

#[cfg(unix)]
pub const SOCKET_FILE: &str = "engine.sock";

#[cfg(windows)]
pub const PIPE_NAME: &str = r"\\.\pipe\easycli";

pub fn migrate_legacy_state() {
    let new = state_dir_inner();
    let enabled = new.join(crate::settings::ENABLED_FILE);
    if enabled.exists() {
        return;
    }
    let Some(home) = dirs::home_dir() else {
        return;
    };
    let old = home.join(".local/state").join(LEGACY_APP_DIR_NAME);
    let old_enabled = old.join(crate::settings::ENABLED_FILE);
    if !old_enabled.exists() {
        return;
    }
    if std::fs::create_dir_all(&new).is_err() {
        return;
    }
    let _ = std::fs::copy(&old_enabled, &enabled);
}

fn state_dir_inner() -> PathBuf {
    if let Ok(xdg) = std::env::var("XDG_STATE_HOME") {
        return PathBuf::from(xdg).join(APP_DIR_NAME);
    }
    #[cfg(windows)]
    {
        if let Ok(local) = std::env::var("LOCALAPPDATA") {
            return PathBuf::from(local).join(APP_DIR_NAME);
        }
    }
    dirs::home_dir()
        .map(|h| {
            #[cfg(windows)]
            {
                h.join("AppData").join("Local").join(APP_DIR_NAME)
            }
            #[cfg(not(windows))]
            {
                h.join(".local/state").join(APP_DIR_NAME)
            }
        })
        .unwrap_or_else(|| {
            #[cfg(windows)]
            {
                PathBuf::from(r"C:\Temp").join(APP_DIR_NAME)
            }
            #[cfg(not(windows))]
            {
                PathBuf::from("/tmp").join(APP_DIR_NAME)
            }
        })
}

#[cfg(unix)]
pub fn socket_path() -> PathBuf {
    state_dir().join(SOCKET_FILE)
}

pub fn config_dir() -> PathBuf {
    if let Ok(xdg) = std::env::var("XDG_CONFIG_HOME") {
        return PathBuf::from(xdg).join(APP_DIR_NAME);
    }
    #[cfg(windows)]
    {
        if let Ok(appdata) = std::env::var("APPDATA") {
            return PathBuf::from(appdata).join(APP_DIR_NAME);
        }
    }
    dirs::home_dir()
        .map(|h| {
            #[cfg(windows)]
            {
                h.join("AppData").join("Roaming").join(APP_DIR_NAME)
            }
            #[cfg(not(windows))]
            {
                h.join(".config").join(APP_DIR_NAME)
            }
        })
        .unwrap_or_else(|| state_dir_inner())
}

pub fn state_dir() -> PathBuf {
    migrate_legacy_state();
    state_dir_inner()
}

pub fn bundled_specs_dir() -> PathBuf {
    if let Ok(exe) = std::env::current_exe() {
        let parent = exe.parent().unwrap_or(&exe);
        let sibling = parent.join("specs").join("bundled");
        if sibling.is_dir() {
            return sibling;
        }
        // Unix layout: ~/.local/bin/easycli → ~/.local/share/...
        let share = parent
            .join("..")
            .join("share")
            .join("easycli")
            .join("specs")
            .join("bundled");
        if share.is_dir() {
            return share;
        }
        // Homebrew: …/opt/easycli/share/easycli/specs/*.json (no bundled/ subdir)
        let share_flat = parent
            .join("..")
            .join("share")
            .join("easycli")
            .join("specs");
        if share_flat.is_dir() {
            return share_flat;
        }
        // Windows layout next to the exe: share\easycli\specs\bundled
        let win_share = parent
            .join("share")
            .join("easycli")
            .join("specs")
            .join("bundled");
        if win_share.is_dir() {
            return win_share;
        }
        let win_flat = parent.join("share").join("easycli").join("specs");
        if win_flat.is_dir() {
            return win_flat;
        }
    }
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../specs/bundled")
}
