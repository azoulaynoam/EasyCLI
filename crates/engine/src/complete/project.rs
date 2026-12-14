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
        "npm" | "pnpm" | "bun" => npm_run_scripts(cwd, parsed, prefix),
        "composer" => composer_scripts(cwd, parsed, prefix),
        "make" | "gmake" => makefile_targets(cwd, prefix),
        _ => Vec::new(),
    }
}

fn command_chain<'a>(parsed: &'a ParsedLine) -> Vec<&'a str> {
    parsed
        .words
        .iter()
        .skip(1)
        .map(|w| w.text.as_str())
        .collect()
}

fn npm_run_scripts(cwd: &Path, parsed: &ParsedLine, prefix: &str) -> Vec<SuggestionItem> {
    let chain = command_chain(parsed);
    if !chain
        .first()
        .is_some_and(|w| *w == "run" || *w == "run-script")
    {
        return Vec::new();
    }
    scripts_from_json_file(cwd, "package.json", prefix)
}

fn composer_scripts(cwd: &Path, parsed: &ParsedLine, prefix: &str) -> Vec<SuggestionItem> {
    let chain = command_chain(parsed);
    if !chain
        .first()
        .is_some_and(|w| *w == "run-script" || *w == "run")
    {
        return Vec::new();
    }
    scripts_from_json_file(cwd, "composer.json", prefix)
}

fn scripts_from_json_file(cwd: &Path, filename: &str, prefix: &str) -> Vec<SuggestionItem> {
    let path = cwd.join(filename);
    let Ok(data) = fs::read_to_string(&path) else {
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
        items.push(SuggestionItem {
            insert: name.clone(),
            label: name.clone(),
            description: script_description(cmd),
            kind: SuggestionKind::Subcommand,
        });
    }
    items.sort_by(|a, b| a.label.cmp(&b.label));
    items
}

fn script_description(cmd: &Value) -> Option<String> {
    match cmd {
        Value::String(s) => Some(s.clone()),
        Value::Array(parts) => parts
            .first()
            .and_then(|v| v.as_str())
            .map(String::from),
        _ => None,
    }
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

    #[test]
    fn composer_space_does_not_list_scripts_without_run_script() {
        let cwd = std::env::temp_dir().join("easycli-composer-no-scripts");
        let parsed = parse_line("composer ", 9);
        assert_eq!(parsed.context, CompletionContext::Subcommand);
        assert!(suggest(&parsed, &cwd).is_empty());
    }

    #[test]
    fn composer_run_script_reads_composer_json() {
        let cwd = std::env::temp_dir().join(format!(
            "easycli-composer-scripts-{}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&cwd);
        fs::create_dir_all(&cwd).unwrap();
        fs::write(
            cwd.join("composer.json"),
            r#"{"scripts":{"test":"phpunit","lint":["phpcs"]}}"#,
        )
        .unwrap();
        let parsed = parse_line("composer run-script ", 20);
        let items = suggest(&parsed, &cwd);
        let labels: Vec<_> = items.iter().map(|i| i.label.as_str()).collect();
        assert!(labels.contains(&"test"));
        assert!(labels.contains(&"lint"));
        let _ = fs::remove_dir_all(&cwd);
    }
}