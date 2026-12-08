#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CompletionContext {
    Command,
    Subcommand,
    Option,
    OptionValue,
    Path,
    Unknown,
}

#[derive(Debug, Clone)]
pub struct ParsedLine {
    pub words: Vec<WordSpan>,
    pub word_index: usize,
    pub prefix: String,
    pub replace_start: usize,
    pub replace_end: usize,
    pub context: CompletionContext,
    pub root_command: Option<String>,
    pub active_option: Option<String>,
    pub ends_with_space: bool,
}

#[derive(Debug, Clone)]
pub struct WordSpan {
    pub text: String,
    pub start: usize,
    pub end: usize,
}

/// `cursor` is a byte offset into `buffer`.
pub fn parse_line(buffer: &str, cursor: usize) -> ParsedLine {
    let mut cursor = cursor.min(buffer.len());
    while !buffer.is_char_boundary(cursor) {
        cursor -= 1;
    }
    let words = tokenize(buffer);
    let ends_with_space = buffer[..cursor].chars().last().is_some_and(|c| c.is_whitespace());

    let mut word_index = 0usize;
    for (i, w) in words.iter().enumerate() {
        if cursor <= w.end {
            if cursor > w.start || (cursor == w.end && !ends_with_space) {
                word_index = i;
            } else if ends_with_space {
                word_index = i + 1;
            }
            break;
        }
        word_index = i;
        if cursor > w.end {
            word_index = i + 1;
        }
    }
    if words.is_empty() {
        word_index = 0;
    }

    let (replace_start, replace_end, prefix) = if ends_with_space {
        (cursor, cursor, String::new())
    } else if let Some(w) = words.get(word_index) {
        (
            w.start,
            cursor.min(w.end),
            buffer[w.start..cursor.min(w.end)].to_string(),
        )
    } else {
        (cursor, cursor, String::new())
    };

    let root_command = words.first().map(|w| w.text.clone());

    let active_option = find_active_option(buffer, &words, word_index, ends_with_space);

    let context = classify(&words, word_index, ends_with_space, active_option.as_deref());

    ParsedLine {
        words,
        word_index,
        prefix,
        replace_start,
        replace_end,
        context,
        root_command,
        active_option,
        ends_with_space,
    }
}

fn looks_like_path_word(text: &str) -> bool {
    text.starts_with('/')
        || text.starts_with("~/")
        || text.starts_with("./")
        || text.starts_with("../")
        || text == "~"
        || text.contains('/')
}

fn classify(
    words: &[WordSpan],
    word_index: usize,
    ends_with_space: bool,
    active_option: Option<&str>,
) -> CompletionContext {
    if words.is_empty() {
        return CompletionContext::Command;
    }

    if word_index == 0 {
        if words
            .first()
            .is_some_and(|w| looks_like_path_word(&w.text))
        {
            return CompletionContext::Path;
        }
        if ends_with_space && words.len() == 1 {
            return CompletionContext::Subcommand;
        }
        return CompletionContext::Command;
    }

    let current = words.get(word_index);
    if let Some(w) = current {
        if w.text.starts_with('-') {
            return CompletionContext::Option;
        }
    }

    if active_option.is_some() {
        return CompletionContext::OptionValue;
    }

    if let Some(p) = words.get(word_index.saturating_sub(1)) {
        if p.text.starts_with('-') && (ends_with_space || current.is_none()) {
            return CompletionContext::OptionValue;
        }
    }

    if is_path_argument_slot(words, word_index, ends_with_space, current) {
        return CompletionContext::Path;
    }

    if let Some(w) = current {
        if looks_like_path_word(&w.text) {
            return CompletionContext::Path;
        }
    }

    if subcommand_position(words, word_index, ends_with_space, current) {
        return CompletionContext::Subcommand;
    }

    CompletionContext::Path
}

/// True when completing a filesystem path for commands like `cd` / `ls`.
fn is_path_argument_slot(
    words: &[WordSpan],
    word_index: usize,
    ends_with_space: bool,
    current: Option<&WordSpan>,
) -> bool {
    let Some(root) = words.first() else {
        return false;
    };
    if word_index == 0 || !path_style_command(&root.text) {
        return false;
    }
    if words.iter().skip(1).take(word_index.saturating_sub(1)).any(|w| w.text.starts_with('-')) {
        return false;
    }
    if let Some(w) = current {
        return !w.text.starts_with('-');
    }
    ends_with_space && word_index >= 1
}

fn path_style_command(name: &str) -> bool {
    matches!(
        name,
        "cd"
            | "ls"
            | "ll"
            | "la"
            | "cp"
            | "mv"
            | "rm"
            | "rmdir"
            | "mkdir"
            | "open"
            | "cat"
            | "head"
            | "tail"
            | "less"
            | "more"
            | "stat"
            | "file"
            | "chmod"
            | "chown"
            | "touch"
            | "ln"
            | "du"
            | "find"
            | "tar"
            | "zip"
            | "unzip"
            | "source"
            | "."
    )
}

/// True when the word being completed could still be a subcommand: it comes
/// after the command and no flag has been typed yet. This covers both a
/// partial word (`git che`) and an empty slot after a space (`git `,
/// `git remote `). Whether a subcommand actually exists there is decided by
/// the spec; callers fall back to arguments and paths when it does not.
fn subcommand_position(
    words: &[WordSpan],
    word_index: usize,
    ends_with_space: bool,
    current: Option<&WordSpan>,
) -> bool {
    if word_index == 0 {
        return false;
    }
    if words.iter().any(|w| w.text.starts_with('-')) {
        return false;
    }
    let partial = current.is_some();
    let next_slot = ends_with_space && word_index >= words.len();
    partial || next_slot
}

fn find_active_option(
    buffer: &str,
    words: &[WordSpan],
    word_index: usize,
    ends_with_space: bool,
) -> Option<String> {
    if ends_with_space {
        if let Some(w) = words.get(word_index.saturating_sub(1)) {
            if w.text.starts_with('-') {
                return Some(w.text.clone());
            }
        }
    }
    let _ = buffer;
    None
}

pub fn tokenize(buffer: &str) -> Vec<WordSpan> {
    let mut words = Vec::new();
    let mut i = 0usize;
    let chars: Vec<char> = buffer.chars().collect();
    let len = chars.len();

    while i < len {
        while i < len && chars[i].is_whitespace() {
            i += 1;
        }
        if i >= len {
            break;
        }
        let start = byte_index(buffer, i);
        let quote = if chars[i] == '"' || chars[i] == '\'' {
            Some(chars[i])
        } else {
            None
        };
        if quote.is_some() {
            let q = quote.unwrap();
            i += 1;
            let mut text = String::new();
            while i < len {
                if chars[i] == '\\' && i + 1 < len {
                    text.push(chars[i + 1]);
                    i += 2;
                    continue;
                }
                if chars[i] == q {
                    i += 1;
                    break;
                }
                text.push(chars[i]);
                i += 1;
            }
            let end = byte_index_from_char(buffer, i);
            words.push(WordSpan { text, start, end });
            continue;
        }

        let mut j = i;
        let mut text = String::new();
        while j < len && !chars[j].is_whitespace() {
            text.push(chars[j]);
            j += 1;
        }
        let end = byte_index_from_char(buffer, j);
        words.push(WordSpan { text, start, end });
        i = j;
    }
    words
}

fn byte_index(s: &str, char_idx: usize) -> usize {
    s.char_indices()
        .nth(char_idx)
        .map(|(i, _)| i)
        .unwrap_or(s.len())
}

fn byte_index_from_char(s: &str, char_idx: usize) -> usize {
    byte_index(s, char_idx)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn git_prefix() {
        let p = parse_line("git che", 7);
        assert_eq!(p.root_command.as_deref(), Some("git"));
        assert_eq!(p.prefix, "che");
        assert_eq!(p.context, CompletionContext::Subcommand);
    }

    #[test]
    fn empty_is_command() {
        let p = parse_line("", 0);
        assert_eq!(p.context, CompletionContext::Command);
    }

    #[test]
    fn first_word_is_command() {
        let p = parse_line("gi", 2);
        assert_eq!(p.context, CompletionContext::Command);
        assert_eq!(p.prefix, "gi");
    }

    #[test]
    fn space_after_command_is_subcommand_slot() {
        let p = parse_line("git ", 4);
        assert_eq!(p.context, CompletionContext::Subcommand);
        assert_eq!(p.prefix, "");
        assert_eq!((p.replace_start, p.replace_end), (4, 4));
    }

    #[test]
    fn space_after_subcommand_is_subcommand_slot() {
        let p = parse_line("git remote ", 11);
        assert_eq!(p.context, CompletionContext::Subcommand);
        assert_eq!(p.word_index, 2);
    }

    #[test]
    fn tilde_path_at_line_start_is_path() {
        let p = parse_line("~/Doc", 4);
        assert_eq!(p.context, CompletionContext::Path);
        assert_eq!(p.prefix, "~/Do");
    }

    #[test]
    fn tilde_slash_at_line_start_is_path() {
        let p = parse_line("~/", 2);
        assert_eq!(p.context, CompletionContext::Path);
    }

    #[test]
    fn cd_relative_path_is_path_not_subcommand() {
        let buf = "cd Applications/";
        let p = parse_line(buf, buf.len());
        assert_eq!(p.context, CompletionContext::Path);
    }

    #[test]
    fn cd_space_after_command_is_path_slot() {
        let p = parse_line("cd ", 3);
        assert_eq!(p.context, CompletionContext::Path);
    }

    #[test]
    fn dash_is_option() {
        let p = parse_line("git commit --a", 14);
        assert_eq!(p.context, CompletionContext::Option);
        assert_eq!(p.prefix, "--a");
    }

    #[test]
    fn cursor_inside_multibyte_char_does_not_panic() {
        // "é" is two bytes; offset 6 lands in the middle of it.
        let p = parse_line("echo é", 6);
        assert_eq!(p.prefix, "");
    }
}
