use std::collections::HashMap;
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

use cli_autocomplete_protocol::{SuggestionItem, SuggestionKind};

use crate::parse::{CompletionContext, ParsedLine};

#[derive(Clone)]
struct HelpEntry {
    fetched: Instant,
    subcommands: Vec<(String, Option<String>)>,
    options: Vec<(String, Option<String>)>,
}

pub struct HelpCache {
    entries: HashMap<String, HelpEntry>,
    ttl: Duration,
}

impl HelpCache {
    pub fn new() -> Self {
        Self {
            entries: HashMap::new(),
            ttl: Duration::from_secs(600),
        }
    }

    fn cache_key(root: &str, chain: &[String]) -> String {
        if chain.is_empty() {
            root.to_string()
        } else {
            format!("{root} {}", chain.join(" "))
        }
    }

    pub fn suggest(
        &mut self,
        parsed: &ParsedLine,
        cwd: &Path,
        path_env: &str,
    ) -> Vec<SuggestionItem> {
        let Some(root) = parsed.root_command.as_deref() else {
            return Vec::new();
        };

        match parsed.context {
            CompletionContext::Subcommand => {
                let chain = subcommand_chain(parsed);
                let entry = self.get_or_fetch(root, &chain, cwd, path_env);
                let items = list_subcommands(entry, &parsed.prefix);
                if items.is_empty() {
                    return git_branches_if_applicable(root, &chain, cwd, &parsed.prefix);
                }
                items
            }
            CompletionContext::Option => {
                let chain = subcommand_chain(parsed);
                let entry = self.get_or_fetch(root, &chain, cwd, path_env);
                list_options(entry, parsed)
            }
            CompletionContext::OptionValue | CompletionContext::Path => {
                let chain = subcommand_chain(parsed);
                git_branches_if_applicable(root, &chain, cwd, &parsed.prefix)
            }
            _ => Vec::new(),
        }
    }

    fn get_or_fetch(
        &mut self,
        root: &str,
        chain: &[String],
        cwd: &Path,
        path_env: &str,
    ) -> &HelpEntry {
        let key = Self::cache_key(root, chain);
        let stale = self
            .entries
            .get(&key)
            .is_none_or(|e| e.fetched.elapsed() > self.ttl);
        if stale {
            let text = fetch_help_text(root, chain, cwd, path_env);
            let (subcommands, options) = parse_help_text(&text, root);
            self.entries.insert(
                key.clone(),
                HelpEntry {
                    fetched: Instant::now(),
                    subcommands,
                    options,
                },
            );
        }
        self.entries.get(&key).unwrap()
    }
}

fn subcommand_chain(parsed: &ParsedLine) -> Vec<String> {
    let completed = parsed.word_index.min(parsed.words.len());
    parsed
        .words
        .iter()
        .skip(1)
        .take(completed.saturating_sub(1))
        .take_while(|w| !w.text.starts_with('-'))
        .map(|w| w.text.clone())
        .collect()
}

fn resolve_binary(name: &str, path_env: &str) -> Option<String> {
    for dir in std::env::split_paths(path_env) {
        let candidate = dir.join(name);
        if candidate.is_file() {
            return candidate.to_str().map(String::from);
        }
        #[cfg(windows)]
        {
            let exe = dir.join(format!("{name}.exe"));
            if exe.is_file() {
                return exe.to_str().map(String::from);
            }
        }
    }
    None
}

/// Try common help invocations until one returns parseable output.
fn fetch_help_text(root: &str, chain: &[String], cwd: &Path, path_env: &str) -> String {
    let bin = resolve_binary(root, path_env).unwrap_or_else(|| root.to_string());

    for args in help_probe_arg_lists(chain) {
        if let Some(text) = run_for_help(&bin, &args, cwd) {
            let (subs, opts) = parse_help_text(&text, root);
            if !subs.is_empty() || !opts.is_empty() {
                return text;
            }
            if looks_like_help(&text) {
                return text;
            }
        }
    }

    String::new()
}

/// Order: `cmd … --help`, `-h`, `-help`, then `cmd help …` (git-style).
fn help_probe_arg_lists(chain: &[String]) -> Vec<Vec<String>> {
    const FLAGS: &[&str] = &["--help", "-h", "-help", "help"];
    let mut probes = Vec::new();
    for flag in FLAGS {
        let mut a = chain.to_vec();
        a.push(flag.to_string());
        probes.push(a);
    }
    if chain.is_empty() {
        return probes;
    }
    let mut git_style = vec!["help".to_string()];
    git_style.extend(chain.iter().cloned());
    probes.push(git_style);
    probes
}

fn run_for_help(bin: &str, args: &[String], cwd: &Path) -> Option<String> {
    let out = Command::new(bin).args(args).current_dir(cwd).output().ok()?;
  if !out.status.success() && out.stdout.is_empty() && out.stderr.is_empty() {
        return None;
    }
    let mut text = String::from_utf8_lossy(&out.stdout).into_owned();
    if text.trim().is_empty() {
        text = String::from_utf8_lossy(&out.stderr).into_owned();
    }
    if text.trim().is_empty() {
        None
    } else {
        Some(text)
    }
}

fn looks_like_help(text: &str) -> bool {
    let t = strip_ansi(text).to_lowercase();
    t.contains("usage")
        || t.contains("commands:")
        || t.contains("subcommands:")
        || t.contains("options:")
        || t.contains("--help")
}

fn strip_ansi(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let bytes = s.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == 0x1b && i + 1 < bytes.len() && bytes[i + 1] == b'[' {
            i += 2;
            while i < bytes.len() && bytes[i] != b'm' {
                i += 1;
            }
            if i < bytes.len() {
                i += 1;
            }
            continue;
        }
        out.push(bytes[i] as char);
        i += 1;
    }
    out
}

/// Parse common `--help` layouts (git, GNU, clap/yargs, lando, etc.).
pub fn parse_help_text(
    text: &str,
    root: &str,
) -> (Vec<(String, Option<String>)>, Vec<(String, Option<String>)>) {
    let mut subcommands = Vec::new();
    let mut options = Vec::new();
    let mut section: Option<&str> = None;

    for line in text.lines() {
        let cleaned = strip_ansi(line).trim_end().to_string();
        let lower = cleaned.to_lowercase();
        if lower.starts_with("commands:") || lower.starts_with("subcommands:") {
            section = Some("sub");
            continue;
        }
        if lower.starts_with("options:")
            || lower.starts_with("global options:")
            || lower.starts_with("flags:")
        {
            section = Some("opt");
            continue;
        }
        if lower.starts_with("arguments:")
            || lower.starts_with("usage:")
            || lower.starts_with("examples:")
        {
            section = None;
            continue;
        }

        if let Some("sub") = section {
            if let Some((name, desc)) = parse_command_line(&cleaned, root) {
                subcommands.push((name, desc));
            }
        } else if let Some("opt") = section {
            if let Some((name, desc)) = parse_option_line(&cleaned) {
                options.push((name, desc));
            }
        } else if cleaned.starts_with("  ") && !cleaned.starts_with("   -") {
            if let Some((name, desc)) = parse_command_line(cleaned.trim(), root) {
                if !name.starts_with('-') && name.len() > 1 {
                    subcommands.push((name, desc));
                }
            }
        }
    }

    dedupe_keep_first(&mut subcommands);
    dedupe_keep_first(&mut options);
    (subcommands, options)
}

fn parse_command_line(line: &str, root: &str) -> Option<(String, Option<String>)> {
    let line = line.trim();
    if line.is_empty() || line.starts_with('-') {
        return None;
    }
    let tokens: Vec<&str> = line.split_whitespace().collect();
    if tokens.is_empty() {
        return None;
    }

    // yargs / lando: `lando start    Starts your app`
    let (name, desc_start) = if tokens.len() >= 2 && tokens[0].eq_ignore_ascii_case(root) {
        (tokens[1], 2)
    } else {
        (tokens[0], 1)
    };

    if !is_identifier(name) || name.eq_ignore_ascii_case(root) {
        return None;
    }

    let desc = if desc_start < tokens.len() {
        Some(tokens[desc_start..].join(" "))
    } else {
        None
    };
    let desc = desc.filter(|s| !s.is_empty());
    Some((name.to_string(), desc))
}

fn parse_option_line(line: &str) -> Option<(String, Option<String>)> {
    let line = strip_ansi(line).trim().to_string();
    if !line.starts_with('-') {
        return None;
    }
    let mut tokens: Vec<&str> = line.split_whitespace().collect();
    if tokens.is_empty() {
        return None;
    }
    let mut insert = tokens.remove(0).to_string();
    if tokens.first().is_some_and(|t| t.starts_with('-')) {
        insert = tokens.remove(0).to_string();
    } else if insert.contains(',') {
        if let Some(long) = insert.split(',').map(str::trim).find(|s| s.starts_with("--")) {
            insert = long.to_string();
        }
    }
    let desc = if tokens.is_empty() {
        None
    } else {
        Some(tokens.join(" "))
    };
    Some((insert, desc))
}

fn is_identifier(s: &str) -> bool {
    !s.is_empty()
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == ':')
}

fn dedupe_keep_first(list: &mut Vec<(String, Option<String>)>) {
    let mut seen = HashMap::new();
    list.retain(|(name, _)| seen.insert(name.clone(), ()).is_none());
}

fn list_subcommands(entry: &HelpEntry, prefix: &str) -> Vec<SuggestionItem> {
    entry
        .subcommands
        .iter()
        .filter(|(name, _)| prefix.is_empty() || name.starts_with(prefix))
        .map(|(name, desc)| SuggestionItem {
            insert: name.clone(),
            label: name.clone(),
            description: desc.clone(),
            kind: SuggestionKind::Subcommand,
        })
        .collect()
}

fn list_options(entry: &HelpEntry, parsed: &ParsedLine) -> Vec<SuggestionItem> {
    let used: Vec<String> = parsed
        .words
        .iter()
        .filter(|w| w.text.starts_with('-'))
        .map(|w| w.text.clone())
        .collect();
    entry
        .options
        .iter()
        .filter(|(name, _)| !used.contains(name))
        .filter(|(name, _)| parsed.prefix.is_empty() || name.starts_with(&parsed.prefix))
        .map(|(name, desc)| SuggestionItem {
            insert: name.clone(),
            label: name.clone(),
            description: desc.clone(),
            kind: SuggestionKind::Option,
        })
        .collect()
}

fn git_branches_if_applicable(
    root: &str,
    chain: &[String],
    cwd: &Path,
    prefix: &str,
) -> Vec<SuggestionItem> {
    if root == "git"
        && chain
            .first()
            .is_some_and(|c| c == "checkout" || c == "switch")
    {
        return git_branches(cwd, prefix);
    }
    Vec::new()
}

pub fn git_branches(cwd: &Path, prefix: &str) -> Vec<SuggestionItem> {
    let output = Command::new("git")
        .args(["branch", "--format=%(refname:short)"])
        .current_dir(cwd)
        .output();
    let Ok(out) = output else {
        return Vec::new();
    };
    if !out.status.success() {
        return Vec::new();
    }
    let text = String::from_utf8_lossy(&out.stdout);
    text.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .filter(|l| prefix.is_empty() || l.starts_with(prefix))
        .map(|branch| SuggestionItem {
            insert: branch.to_string(),
            label: branch.to_string(),
            description: Some("Git branch".into()),
            kind: SuggestionKind::Arg,
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_git_style_subcommands() {
        let sample = r#"
usage: git [--version] ...

These are common Git commands:

   checkout       Switch branches
   status         Show working tree status
   commit         Record changes

Options:
   -v, --verbose         Be verbose
   --amend               Amend previous commit
"#;
        let (subs, opts) = parse_help_text(sample, "git");
        assert!(subs.iter().any(|(n, _)| n == "checkout"));
        assert!(subs.iter().any(|(n, _)| n == "status"));
        assert!(opts.iter().any(|(n, _)| n == "--amend" || n.contains("amend")));
    }

    #[test]
    fn parses_lando_style_commands_with_ansi() {
        let sample = "\x1b[32mCommands:\x1b[39m\n  lando start     Starts your app\n  lando rebuild   Rebuilds\n\x1b[32mOptions:\x1b[39m\n  --debug         Debug\n";
        let (subs, opts) = parse_help_text(sample, "lando");
        assert!(subs.iter().any(|(n, _)| n == "start"));
        assert!(subs.iter().any(|(n, _)| n == "rebuild"));
        assert!(opts.iter().any(|(n, _)| n == "--debug"));
    }
}