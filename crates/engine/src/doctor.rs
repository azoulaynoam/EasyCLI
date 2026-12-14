use std::process::Command;

use crate::paths::{socket_path, state_dir};
use crate::settings;

pub fn run() -> i32 {
    println!("easycli doctor");
    println!("  version: {}", env!("CARGO_PKG_VERSION"));
    println!("  state dir: {}", state_dir().display());
    #[cfg(unix)]
    {
        let sock = socket_path();
        println!("  socket: {}", sock.display());
        println!(
            "  socket exists: {}",
            if sock.exists() { "yes" } else { "no" }
        );
    }
    println!(
        "  autocomplete: {}",
        if settings::is_enabled() {
            "enabled"
        } else {
            "disabled"
        }
    );
    println!(
        "  enabled file: {}",
        state_dir().join(settings::ENABLED_FILE).display()
    );
    println!("  completion: dynamic (--help parsing + project files)");
    println!(
        "  bundled specs: {}",
        crate::paths::bundled_specs_dir().display()
    );
    match crate::paths::env_with_legacy("EASYCLI_SPECS_DIR", "CLI_AC_SPECS_DIR") {
        Some(d) => println!("  JSON overrides (EASYCLI_SPECS_DIR): {d}"),
        None => println!("  JSON overrides: none"),
    }

    if let Ok(path) = std::env::var("PATH") {
        let legacy = which_in_path(&path, "cli-autocomplete");
        let current = which_in_path(&path, "easycli");
        if legacy.is_some() && current.is_some() && legacy != current {
            println!("  note: both `easycli` and `cli-autocomplete` are on PATH;");
            println!("        the first match wins. Remove the old install if needed.");
        }
    }

    let shell = std::env::var("SHELL").unwrap_or_else(|_| "(unknown)".into());
    println!("  $SHELL: {shell}");

    let zsh = Command::new("zsh").arg("--version").output();
    match zsh {
        Ok(o) if o.status.success() => {
            println!("  zsh: {}", String::from_utf8_lossy(&o.stdout).trim());
        }
        _ => println!("  zsh: not found"),
    }

    #[cfg(unix)]
    {
        use std::os::unix::net::UnixStream;
        let sock = socket_path();
        if sock.exists() {
            match UnixStream::connect(&sock) {
                Ok(_) => println!("  daemon: reachable"),
                Err(e) => println!("  daemon: socket present but connect failed: {e}"),
            }
        } else {
            println!("  daemon: not running (socket absent); inline complete still works");
        }
    }

    0
}

fn which_in_path(path_var: &str, name: &str) -> Option<String> {
    for dir in std::env::split_paths(path_var) {
        #[cfg(windows)]
        let candidate = dir.join(format!("{name}.exe"));
        #[cfg(not(windows))]
        let candidate = dir.join(name);
        if candidate.is_file() {
            return Some(candidate.display().to_string());
        }
    }
    None
}
