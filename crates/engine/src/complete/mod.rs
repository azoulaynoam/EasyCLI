pub mod dynamic;
pub mod help;
pub mod path_env;
pub mod path_fs;
pub mod project;
pub mod spec;

use std::path::Path;

use easycli_protocol::{CompleteRequest, CompleteResponse, ReplaceRange};

use crate::parse::CompletionContext;
use path_env::{path_commands, PathCommandCache};
use path_fs::complete_paths;

pub struct Completer {
    dynamic: dynamic::DynamicEngine,
    /// Optional JSON overrides when `EASYCLI_SPECS_DIR` is set (not required).
    specs: Option<spec::SpecRegistry>,
    path_cache: PathCommandCache,
}

impl Completer {
    pub fn new() -> Self {
        let specs = crate::paths::env_with_legacy("EASYCLI_SPECS_DIR", "CLI_AC_SPECS_DIR")
            .map(|d| spec::SpecRegistry::load_from_dir(Path::new(&d)));
        Self {
            dynamic: dynamic::DynamicEngine::new(),
            specs,
            path_cache: PathCommandCache::new(),
        }
    }

    pub fn complete(&mut self, req: &CompleteRequest) -> CompleteResponse {
        let parsed = crate::parse::parse_line(&req.buffer, char_to_byte(&req.buffer, req.cursor));
        let cwd = Path::new(&req.cwd);
        let path_env = if req.path_env.is_empty() {
            std::env::var("PATH").unwrap_or_default()
        } else {
            req.path_env.clone()
        };

        let items = match parsed.context {
            CompletionContext::Command => path_commands(
                &parsed,
                &path_env,
                self.specs.as_ref(),
                &mut self.path_cache,
            ),
            CompletionContext::Path => {
                let mut items = complete_paths(&parsed, cwd);
                if items.is_empty() {
                    items = self.post_command_items(&parsed, cwd, &path_env);
                }
                items
            }
            CompletionContext::Subcommand
            | CompletionContext::Option
            | CompletionContext::OptionValue
            | CompletionContext::Unknown => {
                let mut items = self.post_command_items(&parsed, cwd, &path_env);
                if items.is_empty() {
                    items = complete_paths(&parsed, cwd);
                }
                items
            }
        };

        let replace = ReplaceRange {
            start: byte_to_char(&req.buffer, parsed.replace_start),
            end: byte_to_char(&req.buffer, parsed.replace_end),
        };

        CompleteResponse {
            items,
            replace: Some(replace),
        }
    }

    fn post_command_items(
        &mut self,
        parsed: &crate::parse::ParsedLine,
        cwd: &Path,
        path_env: &str,
    ) -> Vec<easycli_protocol::SuggestionItem> {
        let from_spec = self
            .specs
            .as_ref()
            .map(|registry| registry.suggest(parsed, cwd))
            .unwrap_or_default();
        if !from_spec.is_empty() {
            return from_spec;
        }
        self.dynamic.suggest(parsed, cwd, path_env)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use easycli_protocol::CompleteRequest;
    #[test]
    fn git_subcommands_from_help() {
        if std::process::Command::new("git")
            .arg("--version")
            .output()
            .map(|o| !o.status.success())
            .unwrap_or(true)
        {
            return;
        }
        let cwd = std::env::current_dir().unwrap();
        let path_env = std::env::var("PATH").unwrap_or_default();
        let mut c = Completer::new();
        let req = CompleteRequest {
            buffer: "git ".into(),
            cursor: 4,
            cwd: cwd.display().to_string(),
            path_env: path_env.clone(),
        };
        let resp = c.complete(&req);
        let labels: Vec<_> = resp.items.iter().map(|i| i.label.as_str()).collect();
        assert!(
            labels.iter().any(|l| *l == "status" || *l == "checkout"),
            "expected git subcommands from --help, got: {labels:?}"
        );
    }
}

fn char_to_byte(s: &str, char_index: usize) -> usize {
    if char_index == 0 {
        return 0;
    }
    s.char_indices()
        .nth(char_index)
        .map(|(i, _)| i)
        .unwrap_or(s.len())
}

fn byte_to_char(s: &str, byte_index: usize) -> usize {
    s.char_indices().take_while(|(i, _)| *i < byte_index).count()
}