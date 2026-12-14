use std::fs;
use std::path::Path;

use easycli_protocol::{SuggestionItem, SuggestionKind};
use serde_json::Value;

use crate::parse::ParsedLine;
use crate::settings;

/// Scripts, Make targets, and similar project-local names (no JSON specs).
pub fn suggest(parsed: &ParsedLine, cwd: &Path) -> Vec<SuggestionItem> {
    let Some(root) = parsed.root_command.as_deref() else {
        return Vec::new();
    };
    let prefix = &parsed.prefix;

    match root {
        "npm" | "pnpm" | "yarn" | "bun" => npm_run_scripts(cwd, parsed, prefix),
        "make" | "gmake" => makefile_targets(cwd, prefix),
        _ => Vec::new(),
    }
}

fn npm_run_scripts(cwd: &Path, parsed: &ParsedLine, prefix: &str) -> Vec<SuggestionItem> {
    let chain: Vec<_> = parsed
        .words
        .iter()
        .skip(1)
        .map(|w| w.text.as_str())
        .collect();
    // Only `package.json` scripts after `npm run` / `npm run-script`.
    if !chain
        .first()
        .is_some_and(|w| *w == "run" || *w == "run-script")
    {
        return Vec::new();
    }
    let pkg = cwd.join("package.json");
    let Ok(data) = fs::read_to_string(&pkg) else {
        return Vec::new();
    };
    let Ok(v) = serde_json::from_str::<Value>(&data) else {
        return Vec::new();
    };
    let Some(scripts) = v.get("scripts").and_then(|s| s.as_object()) else {
        return Vec::new();
    };
    let mut items = Vec::new();
    for (name, cmd) in scripts {
        if !settings::prefix_matches(name, prefix) {
            continue;
        }
        let desc = cmd.as_str().map(String::from);
        items.push(SuggestionItem {
            insert: name.clone(),
            label: name.clone(),
            description: desc,
            kind: SuggestionKind::Subcommand,
        });
    }
    items.sort_by(|a, b| a.label.cmp(&b.label));
    items
}

fn makefile_targets(cwd: &Path, prefix: &str) -> Vec<SuggestionItem> {
    let mut items = Vec::new();
    for name in ["Makefile", "makefile", "GNUmakefile"] {
        let path = cwd.join(name);
        let Ok(text) = fs::read_to_string(&path) else {
            continue;
        };
        for line in text.lines() {
            let line = line.trim();
            if line.starts_with('#') || line.is_empty() {
                continue;
            }
            if let Some((target, rest)) = line.split_once(':') {
                if target.contains('=') || target.contains('$') {
                    continue;
                }
                for t in target.split_whitespace() {
                    if t.starts_with('.') {
                        continue;
                    }
                    if !settings::prefix_matches(t, prefix) {
                        continue;
                    }
                    items.push(SuggestionItem {
                        insert: t.to_string(),
                        label: t.to_string(),
                        description: if rest.trim().is_empty() {
                            None
                        } else {
                            Some(format!("make target"))
                        },
                        kind: SuggestionKind::Subcommand,
                    });
                }
            }
        }
    }
    items.sort_by(|a, b| a.label.cmp(&b.label));
    items.dedup_by(|a, b| a.label == b.label);
    items
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::parse::{parse_line, CompletionContext};

    #[test]
    fn npm_space_does_not_list_package_scripts_without_run() {
        let cwd = std::env::temp_dir().join("easycli-npm-no-scripts-here");
        let parsed = parse_line("npm ", 4);
        assert_eq!(parsed.context, CompletionContext::Subcommand);
        assert!(suggest(&parsed, &cwd).is_empty());
    }
}