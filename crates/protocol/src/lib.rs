use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CompleteRequest {
    pub buffer: String,
    /// Cursor position in characters (not bytes), as a shell reports it.
    pub cursor: usize,
    pub cwd: String,
    #[serde(default)]
    pub path_env: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SuggestionKind {
    Command,
    Subcommand,
    Option,
    Arg,
    Path,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SuggestionItem {
    pub insert: String,
    pub label: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    pub kind: SuggestionKind,
}

/// Span of the buffer an accepted suggestion replaces, in characters.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReplaceRange {
    pub start: usize,
    pub end: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CompleteResponse {
    pub items: Vec<SuggestionItem>,
  #[serde(skip_serializing_if = "Option::is_none")]
    pub replace: Option<ReplaceRange>,
}

impl CompleteResponse {
    pub fn empty() -> Self {
        Self {
            items: Vec::new(),
            replace: None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn request_roundtrip() {
        let req = CompleteRequest {
            buffer: "git che".into(),
            cursor: 7,
            cwd: "/tmp".into(),
            path_env: "/usr/bin".into(),
        };
        let json = serde_json::to_string(&req).unwrap();
        let back: CompleteRequest = serde_json::from_str(&json).unwrap();
        assert_eq!(back.buffer, "git che");
    }
}
