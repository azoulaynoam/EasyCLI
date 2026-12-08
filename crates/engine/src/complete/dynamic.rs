use std::path::Path;

use cli_autocomplete_protocol::SuggestionItem;

use crate::parse::ParsedLine;

use super::help::HelpCache;
use super::project;

pub struct DynamicEngine {
    help: HelpCache,
}

impl DynamicEngine {
    pub fn new() -> Self {
        Self {
            help: HelpCache::new(),
        }
    }

    pub fn suggest(
        &mut self,
        parsed: &ParsedLine,
        cwd: &Path,
        path_env: &str,
    ) -> Vec<SuggestionItem> {
        let items = project::suggest(parsed, cwd);
        if !items.is_empty() {
            return items;
        }

        self.help.suggest(parsed, cwd, path_env)
    }
}

impl Default for DynamicEngine {
    fn default() -> Self {
        Self::new()
    }
}