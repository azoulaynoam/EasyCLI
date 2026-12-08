use std::collections::HashMap;
use std::path::Path;

use easycli_protocol::{SuggestionItem, SuggestionKind};

use crate::complete::spec::{command_description, SpecRegistry};
use crate::parse::ParsedLine;
use crate::settings;

pub fn path_commands(
    parsed: &ParsedLine,
    path_env: &str,
    registry: Option<&SpecRegistry>,
    cache: &mut PathCommandCache,
) -> Vec<SuggestionItem> {
    let paths = cache.paths(path_env);
    let prefix = &parsed.prefix;
    let mut items: Vec<SuggestionItem> = paths
        .iter()
        .filter(|name| settings::prefix_matches(name, prefix))
        .map(|name| SuggestionItem {
            insert: name.clone(),
            label: name.clone(),
            description: registry.and_then(|r| command_description(r, name)),
            kind: SuggestionKind::Command,
        })
        .collect();
    items.sort_by(|a, b| {
        let a_spec = registry
            .and_then(|r| command_description(r, &a.label))
            .is_some();
        let b_spec = registry
            .and_then(|r| command_description(r, &b.label))
            .is_some();
        match (a_spec, b_spec) {
            (true, false) => std::cmp::Ordering::Less,
            (false, true) => std::cmp::Ordering::Greater,
            _ => a.label.len().cmp(&b.label.len()).then(a.label.cmp(&b.label)),
        }
    });
    items.truncate(50);
    items
}

pub struct PathCommandCache {
    last_path_env: String,
    commands: Vec<String>,
}

impl PathCommandCache {
    pub fn new() -> Self {
        Self {
            last_path_env: String::new(),
            commands: Vec::new(),
        }
    }

    pub fn paths(&mut self, path_env: &str) -> &[String] {
        if path_env != self.last_path_env {
            self.commands = scan_path(path_env);
            self.last_path_env = path_env.to_string();
        }
        &self.commands
    }
}

fn scan_path(path_env: &str) -> Vec<String> {
    let mut seen = HashMap::new();
    for dir in std::env::split_paths(&path_env) {
        if !dir.is_dir() {
            continue;
        }
        let Ok(rd) = std::fs::read_dir(&dir) else { continue };
        for entry in rd.flatten() {
            let path = entry.path();
            if !is_executable(&path) {
                continue;
            }
            if let Some(name) = path.file_name().and_then(|s| s.to_str()) {
                if !name.starts_with('.') {
                    seen.entry(name.to_string()).or_insert(());
                }
            }
        }
    }
    let mut names: Vec<_> = seen.keys().cloned().collect();
    names.sort();
    names
}

fn is_executable(path: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::metadata(path)
            .map(|m| m.permissions().mode() & 0o111 != 0)
            .unwrap_or(false)
    }
    #[cfg(windows)]
    {
        path.is_file()
    }
}
