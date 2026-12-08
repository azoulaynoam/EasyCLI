use std::path::{Path, PathBuf};

use cli_autocomplete_protocol::{SuggestionItem, SuggestionKind};

use crate::parse::ParsedLine;

pub fn complete_paths(parsed: &ParsedLine, cwd: &Path) -> Vec<SuggestionItem> {
    let raw = if parsed.ends_with_space {
        String::new()
    } else {
        parsed.prefix.clone()
    };

    let (dir, prefix) = resolve_partial_path(cwd, &raw);
    let show_dots = raw.contains('.');

    let Ok(read_dir) = std::fs::read_dir(&dir) else {
        return Vec::new();
    };

    let mut items = Vec::new();
    for entry in read_dir.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        if !show_dots && name.starts_with('.') {
            continue;
        }
        if !prefix.is_empty() && !name.starts_with(&prefix) {
            continue;
        }
        let is_dir = entry.file_type().map(|t| t.is_dir()).unwrap_or(false);
        let mut insert = name.clone();
        if is_dir {
            insert.push('/');
        }
        let label = if is_dir {
            format!("{name}/")
        } else {
            name.clone()
        };
        let needs_quote = name.contains(' ');
        let insert = if needs_quote {
            format!("\"{name}\"")
        } else {
            insert
        };
        items.push(SuggestionItem {
            insert,
            label,
            description: Some(if is_dir { "directory" } else { "file" }.into()),
            kind: SuggestionKind::Path,
        });
    }
    items.sort_by(|a, b| a.label.cmp(&b.label));
    items.truncate(80);
    items
}

fn resolve_partial_path(cwd: &Path, raw: &str) -> (PathBuf, String) {
    let expanded = if let Some(rest) = raw.strip_prefix("~/") {
        dirs::home_dir()
            .map(|h| h.join(rest))
            .unwrap_or_else(|| cwd.join(rest))
    } else if raw == "~" {
        dirs::home_dir().unwrap_or_else(|| cwd.to_path_buf())
    } else if raw.starts_with('/') {
        PathBuf::from(raw)
    } else {
        cwd.join(raw)
    };

    if raw.ends_with('/') {
        return (expanded, String::new());
    }

    if raw.is_empty() {
        return (cwd.to_path_buf(), String::new());
    }

    let parent = expanded.parent().unwrap_or(cwd);
    let file_prefix = expanded
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or(raw)
        .to_string();
    (parent.to_path_buf(), file_prefix)
}
