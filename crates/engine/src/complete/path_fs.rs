use std::path::{Path, PathBuf};

use easycli_protocol::{SuggestionItem, SuggestionKind};

use crate::parse::ParsedLine;
use crate::settings;

pub fn complete_paths(parsed: &ParsedLine, cwd: &Path) -> Vec<SuggestionItem> {
    let raw = if parsed.ends_with_space {
        String::new()
    } else {
        parsed.prefix.clone()
    };

    let (dir, prefix) = resolve_partial_path(cwd, &raw);
    let user_prefix = user_visible_dir_prefix(&raw);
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
        if !settings::prefix_matches(&name, &prefix) {
            continue;
        }
        let is_dir = entry.file_type().map(|t| t.is_dir()).unwrap_or(false);
        let mut insert = format!("{user_prefix}{name}");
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
            format!("{user_prefix}\"{name}\"")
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
    } else if raw == "~" || raw == "~/" {
        let home = dirs::home_dir().unwrap_or_else(|| cwd.to_path_buf());
        return (home, String::new());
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

/// Directory portion of the path as typed by the user (e.g. `~/` for `~/Doc`).
fn user_visible_dir_prefix(raw: &str) -> String {
    if raw.is_empty() {
        return String::new();
    }
    if raw.ends_with('/') {
        return raw.to_string();
    }
    if raw == "~" {
        return "~/".to_string();
    }
    raw.rfind('/')
        .map(|i| raw[..=i].to_string())
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::user_visible_dir_prefix;

    #[test]
    fn user_visible_dir_prefix_keeps_tilde_and_parent_segments() {
        assert_eq!(user_visible_dir_prefix("~/Doc"), "~/");
        assert_eq!(user_visible_dir_prefix("~/"), "~/");
        assert_eq!(user_visible_dir_prefix("~"), "~/");
        assert_eq!(user_visible_dir_prefix("/usr/loc"), "/usr/");
        assert_eq!(user_visible_dir_prefix("src/lib"), "src/");
        assert_eq!(user_visible_dir_prefix("file"), "");
    }

    #[test]
    fn tilde_alone_lists_home_not_parent_users_dir() {
        let Some(home) = dirs::home_dir() else {
            return;
        };
        let (dir, prefix) = super::resolve_partial_path(&home, "~");
        assert_eq!(dir, home);
        assert!(prefix.is_empty());
    }
}
