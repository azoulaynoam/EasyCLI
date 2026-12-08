use std::path::PathBuf;

pub const APP_DIR_NAME: &str = "cli-autocomplete";

#[cfg(unix)]
pub const SOCKET_FILE: &str = "engine.sock";

#[cfg(windows)]
pub const PIPE_NAME: &str = r"\\.\pipe\cli-autocomplete";

pub fn state_dir() -> PathBuf {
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
        .unwrap_or_else(|| state_dir())
}

pub fn bundled_specs_dir() -> PathBuf {
    if let Ok(exe) = std::env::current_exe() {
        let parent = exe.parent().unwrap_or(&exe);
        let sibling = parent.join("specs").join("bundled");
        if sibling.is_dir() {
            return sibling;
        }
        // Unix layout: ~/.local/bin/cli-autocomplete → ~/.local/share/...
        let share = parent
            .join("..")
            .join("share")
            .join("cli-autocomplete")
            .join("specs")
            .join("bundled");
        if share.is_dir() {
            return share;
        }
        // Windows layout next to the exe: share\cli-autocomplete\specs\bundled
        let win_share = parent
            .join("share")
            .join("cli-autocomplete")
            .join("specs")
            .join("bundled");
        if win_share.is_dir() {
            return win_share;
        }
    }
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../specs/bundled")
}
