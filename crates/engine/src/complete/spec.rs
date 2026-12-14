use std::collections::HashMap;
use std::fs;
use std::path::Path;

use easycli_protocol::{SuggestionItem, SuggestionKind};
use serde::Deserialize;

use crate::parse::{CompletionContext, ParsedLine};
use crate::settings;

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommandSpec {
    pub name: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub subcommands: Vec<SubcommandSpec>,
    #[serde(default)]
    pub options: Vec<OptionSpec>,
    #[serde(default)]
    pub args: Vec<ArgSpec>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SubcommandSpec {
    pub name: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub subcommands: Vec<SubcommandSpec>,
    #[serde(default)]
    pub options: Vec<OptionSpec>,
    #[serde(default)]
    pub args: Vec<ArgSpec>,
    #[serde(default)]
    pub git_branches: bool,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OptionSpec {
    pub name: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub is_repeatable: bool,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ArgSpec {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub template: Option<String>,
}

pub struct SpecRegistry {
    by_name: HashMap<String, CommandSpec>,
}

impl SpecRegistry {
    pub fn load_from_dir(dir: &Path) -> Self {
        let mut by_name = HashMap::new();
        Self::merge_dir(&mut by_name, dir);
        Self { by_name }
    }

    /// Bundled specs next to the binary, with optional `EASYCLI_SPECS_DIR` overrides.
    pub fn load_default() -> Self {
        let mut by_name = HashMap::new();
        Self::merge_dir(&mut by_name, &crate::paths::bundled_specs_dir());
        if let Some(dir) =
            crate::paths::env_with_legacy("EASYCLI_SPECS_DIR", "CLI_AC_SPECS_DIR")
        {
            Self::merge_dir(&mut by_name, Path::new(&dir));
        }
        Self { by_name }
    }

    pub fn is_empty(&self) -> bool {
        self.by_name.is_empty()
    }

    fn merge_dir(by_name: &mut HashMap<String, CommandSpec>, dir: &Path) {
        if let Ok(entries) = fs::read_dir(dir) {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.extension().is_some_and(|e| e == "json") {
                    if let Ok(data) = fs::read_to_string(&path) {
                        if let Ok(spec) = serde_json::from_str::<CommandSpec>(&data) {
                            by_name.insert(spec.name.clone(), spec);
                        }
                    }
                }
            }
        }
    }

    pub fn get(&self, name: &str) -> Option<&CommandSpec> {
        self.by_name.get(name)
    }

    pub fn suggest(
        &self,
        parsed: &ParsedLine,
        cwd: &Path,
    ) -> Vec<SuggestionItem> {
        let Some(root) = parsed.root_command.as_deref() else {
            return Vec::new();
        };
        let Some(spec) = self.get(root) else {
            return Vec::new();
        };

        match parsed.context {
            CompletionContext::Subcommand => {
                // No subcommand fits here (e.g. `git checkout `): the word is
                // an argument, so offer argument values instead.
                let subs = self.subcommand_suggestions(spec, parsed);
                if subs.is_empty() {
                    self.path_or_git_branches(spec, parsed, cwd)
                } else {
                    subs
                }
            }
            CompletionContext::Option => self.option_suggestions_at_cursor(spec, parsed),
            CompletionContext::OptionValue | CompletionContext::Path => {
                self.path_or_git_branches(spec, parsed, cwd)
            }
            _ => Vec::new(),
        }
    }

    /// Subcommands valid for the word being completed. Walks the spec along
    /// the words already typed between the command and that word; if one of
    /// them is not a known subcommand it is a positional argument, and there
    /// is nothing to suggest.
    fn subcommand_suggestions(&self, spec: &CommandSpec, parsed: &ParsedLine) -> Vec<SuggestionItem> {
        let completed = parsed.word_index.min(parsed.words.len());
        let mut subs = &spec.subcommands;
        for word in parsed.words.iter().take(completed).skip(1) {
            match subs.iter().find(|s| s.name == word.text) {
                Some(sub) => subs = &sub.subcommands,
                None => return Vec::new(),
            }
        }
        self.list_subs(subs, &parsed.prefix)
    }

    fn list_subs(&self, subs: &[SubcommandSpec], prefix: &str) -> Vec<SuggestionItem> {
        subs.iter()
            .filter(|s| settings::prefix_matches(&s.name, prefix))
            .map(|s| SuggestionItem {
                insert: s.name.clone(),
                label: s.name.clone(),
                description: s.description.clone(),
                kind: SuggestionKind::Subcommand,
            })
            .collect()
    }

    fn option_suggestions_at_cursor(
        &self,
        spec: &CommandSpec,
        parsed: &ParsedLine,
    ) -> Vec<SuggestionItem> {
        let chain = command_chain(parsed);
        let mut subs = &spec.subcommands;
        let mut options = spec.options.clone();
        for name in &chain {
            if let Some(sub) = subs.iter().find(|s| s.name == *name) {
                subs = &sub.subcommands;
                options.extend(sub.options.clone());
            }
        }
        let used = used_options(parsed);
        options
            .into_iter()
            .filter(|o| !used.contains(&o.name))
            .filter(|o| settings::prefix_matches(&o.name, &parsed.prefix))
            .map(|o| SuggestionItem {
                insert: o.name.clone(),
                label: o.name.clone(),
                description: o.description,
                kind: SuggestionKind::Option,
            })
            .collect()
    }

    fn path_or_git_branches(
        &self,
        spec: &CommandSpec,
        parsed: &ParsedLine,
        cwd: &Path,
    ) -> Vec<SuggestionItem> {
        let chain = command_chain(parsed);
        if spec.name == "git" {
            if chain.first().is_some_and(|c| *c == "checkout" || *c == "switch") {
                return git_branches(cwd, &parsed.prefix);
            }
        }
        Vec::new()
    }
}

fn command_chain(parsed: &ParsedLine) -> Vec<String> {
    parsed
        .words
        .iter()
        .skip(1)
        .take_while(|w| !w.text.starts_with('-'))
        .map(|w| w.text.clone())
        .collect()
}

fn used_options(parsed: &ParsedLine) -> Vec<String> {
    parsed
        .words
        .iter()
        .filter(|w| w.text.starts_with('-'))
        .map(|w| w.text.clone())
        .collect()
}

fn git_branches(cwd: &Path, prefix: &str) -> Vec<SuggestionItem> {
    let output = std::process::Command::new("git")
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
        .filter(|l| settings::prefix_matches(l, prefix))
        .map(|branch| SuggestionItem {
            insert: branch.to_string(),
            label: branch.to_string(),
            description: Some("Git branch".into()),
            kind: SuggestionKind::Arg,
        })
        .collect()
}

pub fn command_description(registry: &SpecRegistry, name: &str) -> Option<String> {
    registry.get(name).and_then(|s| s.description.clone())
}
