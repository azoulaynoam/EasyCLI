use std::fs;
use std::io::Write;
use std::path::PathBuf;

use crate::paths::config_dir;

const MARKER: &str = "# cli-autocomplete";

pub fn install_zsh(plugin_path: &str) -> Result<(), Box<dyn std::error::Error>> {
    let home = dirs::home_dir().ok_or("no home dir")?;
    let zshrc = home.join(".zshrc");
    let line = format!("{MARKER}\nsource \"{plugin_path}\"\n");

    let existing = if zshrc.exists() {
        fs::read_to_string(&zshrc)?
    } else {
        String::new()
    };

    if existing.contains(MARKER) {
        println!("Already installed in {}", zshrc.display());
        return Ok(());
    }

    let mut file = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&zshrc)?;
    file.write_all(line.as_bytes())?;
    println!("Appended cli-autocomplete to {}", zshrc.display());

    let cfg = config_dir();
    fs::create_dir_all(&cfg)?;
    let install_meta = cfg.join("install.env");
    let mut meta = fs::File::create(install_meta)?;
    writeln!(meta, "CLI_AC_PLUGIN={plugin_path}")?;
    writeln!(
        meta,
        "CLI_AC_BIN={}",
        std::env::current_exe()?.display()
    )?;

    Ok(())
}

pub fn default_plugin_path() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../zsh/cli-autocomplete.zsh")
}
