mod complete;
mod doctor;
mod install;
mod ipc;
mod parse;
mod paths;
mod settings;
mod update;

use clap::{Parser, Subcommand};
use easycli_protocol::CompleteRequest;

#[derive(Parser)]
#[command(name = "easycli", about = "EasyCLI — in-terminal autocomplete for zsh")]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Run the completion daemon (background IPC server)
    Daemon,
    /// One-shot completion (JSON request on stdin or --buffer)
    Complete {
        #[arg(long)]
        buffer: String,
        /// Cursor position in characters; defaults to the end of the buffer
        #[arg(long)]
        cursor: Option<usize>,
        #[arg(long)]
        cwd: Option<String>,
        #[arg(long)]
        path: Option<String>,
    },
    /// Query daemon or run embedded engine; prints JSON response
    Query {
        #[arg(long)]
        buffer: String,
        /// Cursor position in characters; defaults to the end of the buffer
        #[arg(long)]
        cursor: Option<usize>,
        #[arg(long)]
        cwd: Option<String>,
    },
    /// Install zsh integration
    Install {
        #[arg(long)]
        plugin: Option<String>,
    },
    /// Diagnostics
    Doctor,
    /// Print whether autocomplete is enabled (for shell integrations)
    Status,
    /// Turn in-terminal autocomplete on
    Enable,
    /// Turn in-terminal autocomplete off
    Disable,
    /// Flip the on/off state
    Toggle,
    /// Print whether suggestion matching is case-sensitive
    CaseStatus,
    /// Match suggestions with case sensitivity (default)
    CaseOn,
    /// Match suggestions without case sensitivity
    CaseOff,
    /// Flip case-sensitive matching
    CaseToggle,
    /// Check GitHub for a newer version (JSON)
    UpdateCheck {
        #[arg(long)]
        json: bool,
    },
    /// Pull the repo and re-run install/install.sh
    Update {
        /// Run in background (for the menu bar app)
        #[arg(long)]
        detach: bool,
    },
}

fn main() {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("warn")),
        )
        .init();

    let cli = Cli::parse();
    let code = match cli.command {
        Commands::Daemon => match ipc::run_daemon() {
            Ok(()) => 0,
            Err(e) => {
                eprintln!("daemon error: {e}");
                1
            }
        },
        Commands::Complete {
            buffer,
            cursor,
            cwd,
            path,
        } => run_complete(buffer, cursor, cwd, path),
        Commands::Query {
            buffer,
            cursor,
            cwd,
        } => run_query(buffer, cursor, cwd),
        Commands::Install { plugin } => {
            let plugin = plugin.unwrap_or_else(|| {
                install::default_plugin_path()
                    .canonicalize()
                    .map(|p| p.display().to_string())
                    .unwrap_or_else(|_| install::default_plugin_path().display().to_string())
            });
            match install::install_zsh(&plugin) {
                Ok(()) => 0,
                Err(e) => {
                    eprintln!("install error: {e}");
                    1
                }
            }
        }
        Commands::Doctor => doctor::run(),
        Commands::Status => {
            println!("{}", if settings::is_enabled() { "enabled" } else { "disabled" });
            0
        }
        Commands::Enable => match settings::set_enabled(true) {
            Ok(()) => {
                println!("enabled");
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        },
        Commands::Disable => match settings::set_enabled(false) {
            Ok(()) => {
                println!("disabled");
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        },
        Commands::Toggle => match settings::toggle_enabled() {
            Ok(on) => {
                println!("{}", if on { "enabled" } else { "disabled" });
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        },
        Commands::CaseStatus => {
            println!(
                "{}",
                if settings::is_case_sensitive() {
                    "case-sensitive"
                } else {
                    "case-insensitive"
                }
            );
            0
        }
        Commands::CaseOn => match settings::set_case_sensitive(true) {
            Ok(()) => {
                println!("case-sensitive");
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        },
        Commands::CaseOff => match settings::set_case_sensitive(false) {
            Ok(()) => {
                println!("case-insensitive");
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        },
        Commands::CaseToggle => match settings::toggle_case_sensitive() {
            Ok(on) => {
                println!(
                    "{}",
                    if on { "case-sensitive" } else { "case-insensitive" }
                );
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        },
        Commands::UpdateCheck { json } => {
            let status = update::check_update();
            if json {
                match serde_json::to_string(&status) {
                    Ok(s) => {
                        println!("{s}");
                        0
                    }
                    Err(e) => {
                        eprintln!("{e}");
                        1
                    }
                }
            } else if let Some(err) = &status.error {
                eprintln!("update check failed: {err}");
                1
            } else if status.update_available {
                println!(
                    "update available (local {} → remote {})",
                    status.local_version, status.remote_version
                );
                0
            } else {
                println!("up to date ({})", status.local_version);
                0
            }
        }
        Commands::Update { detach } => match update::run_update(detach) {
            Ok(()) => {
                if detach {
                    println!("update started in background");
                } else {
                    println!("update complete");
                }
                0
            }
            Err(e) => {
                eprintln!("{e}");
                1
            }
        },
    };
    std::process::exit(code);
}

fn run_complete(
    buffer: String,
    cursor: Option<usize>,
    cwd: Option<String>,
    path: Option<String>,
) -> i32 {
    let cursor = cursor.unwrap_or_else(|| buffer.chars().count());
    let req = CompleteRequest {
        buffer,
        cursor,
        cwd: cwd.unwrap_or_else(|| std::env::current_dir().map(|p| p.display().to_string()).unwrap_or_default()),
        path_env: path.unwrap_or_else(|| std::env::var("PATH").unwrap_or_default()),
    };
    let mut c = complete::Completer::new();
    let resp = c.complete(&req);
    match serde_json::to_string(&resp) {
        Ok(s) => {
            println!("{s}");
            0
        }
        Err(e) => {
            eprintln!("{e}");
            1
        }
    }
}

fn run_query(buffer: String, cursor: Option<usize>, cwd: Option<String>) -> i32 {
    let cursor = cursor.unwrap_or_else(|| buffer.chars().count());
    let req = CompleteRequest {
        buffer,
        cursor,
        cwd: cwd.unwrap_or_else(|| std::env::current_dir().map(|p| p.display().to_string()).unwrap_or_default()),
        path_env: std::env::var("PATH").unwrap_or_default(),
    };
    match ipc::query(&req) {
        Ok(resp) => {
            println!("{}", serde_json::to_string(&resp).unwrap());
            0
        }
        Err(e) => {
            eprintln!("{e}");
            1
        }
    }
}
