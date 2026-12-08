use std::process::Command;

use crate::paths::{socket_path, state_dir};
use crate::settings;

pub fn run() -> i32 {
    println!("cli-autocomplete doctor");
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
    match std::env::var("CLI_AC_SPECS_DIR") {
        Ok(d) if !d.is_empty() => println!("  JSON overrides (CLI_AC_SPECS_DIR): {d}"),
        _ => println!("  JSON overrides: none (set CLI_AC_SPECS_DIR for custom specs)"),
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
