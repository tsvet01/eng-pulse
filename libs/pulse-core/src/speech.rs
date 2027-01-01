//! Text a brief is spoken from. The app's `SpeechTextBuilder` and `TextCleaner`
//! follow the same rules; `docs/contracts/speech_text.json` keeps them equal.

use crate::InsightBrief;
use regex::Regex;
use std::sync::LazyLock;

/// Order matters: code blocks before inline code, images before links.
static RULES: LazyLock<Vec<(Regex, &str)>> = LazyLock::new(|| {
    [
        (r"```[\s\S]*?```", ""),
        (r"(?m)^#{1,6}\s*", ""),
        (r"\*{1,2}([^*]+)\*{1,2}", "$1"),
        (r"_{1,2}([^_]+)_{1,2}", "$1"),
        (r"`([^`]+)`", "$1"),
        (r"!\[[^\]]*\]\([^)]+\)", ""),
        (r"\[([^\]]+)\]\([^)]+\)", "$1"),
        (r"<[^>]+>", ""),
        (r"(?m)^[-*_]{3,}\s*$", ""),
        (r"(?m)^\s*[-*+]\s+", ""),
        (r"(?m)^\s*\d+\.\s+", ""),
        (r"(?m)^\s*>\s*", ""),
        (r"\n{3,}", "\n\n"),
        (r" {2,}", " "),
    ]
    .into_iter()
    .map(|(pattern, with)| (Regex::new(pattern).expect("valid rule"), with))
    .collect()
});

pub fn speech_text(brief: &InsightBrief) -> String {
    let mut parts = vec![brief.key_idea.as_str(), brief.why_it_matters.as_str()];
    parts.extend(brief.what_to_change.as_deref().filter(|c| !c.is_empty()));
    parts.push(&brief.deep_dive);
    let text = RULES.iter().fold(parts.join("\n\n"), |text, (rule, with)| {
        rule.replace_all(&text, *with).into_owned()
    });
    text.trim().to_string()
}

/// Split text into parts of at most `max_bytes`, at the last paragraph end, else
/// sentence end, else space that fits. Parts are slices, so no word changes.
pub fn split_speech(text: &str, max_bytes: usize) -> Vec<&str> {
    let mut parts = Vec::new();
    let mut rest = text.trim();
    while !rest.is_empty() {
        let (part, next) = rest.split_at(cut(rest, max_bytes));
        parts.push(part.trim_end());
        rest = next.trim_start();
    }
    parts
}

fn cut(text: &str, max_bytes: usize) -> usize {
    if text.len() <= max_bytes {
        return text.len();
    }
    let (mut paragraph, mut sentence, mut space) = (None, None, None);
    for (at, _) in text
        .char_indices()
        .take_while(|(at, _)| *at <= max_bytes)
        .filter(|(_, c)| c.is_whitespace())
    {
        space = Some(at);
        if text[at..].starts_with("\n\n") {
            paragraph = space;
        }
        let before = text[..at].trim_end_matches(['"', '\'', ')', '”', '’']);
        if text[at..].starts_with('\n') || before.ends_with(['.', '!', '?']) {
            sentence = space;
        }
    }
    let first = text.chars().next().map_or(0, char::len_utf8);
    paragraph
        .or(sentence)
        .or(space)
        .unwrap_or_else(|| text.floor_char_boundary(max_bytes).max(first))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn brief(deep_dive: &str) -> InsightBrief {
        InsightBrief {
            key_idea: "Idea.".into(),
            why_it_matters: "It matters.".into(),
            what_to_change: None,
            deep_dive: deep_dive.into(),
            meta: None,
        }
    }

    fn words(parts: &[&str]) -> Vec<String> {
        parts
            .iter()
            .flat_map(|part| part.split_whitespace())
            .map(String::from)
            .collect()
    }

    #[test]
    fn speech_text_matches_the_app_rules() {
        let spoken = |markdown: &str| {
            let text = speech_text(&brief(markdown));
            text.strip_prefix("Idea.\n\nIt matters.")
                .unwrap()
                .trim_start()
                .to_string()
        };
        assert_eq!(spoken("## Title\n\nBody"), "Title\n\nBody");
        assert_eq!(
            spoken("a **bold** and _soft_ `code`"),
            "a bold and soft code"
        );
        assert_eq!(
            spoken("See [the docs](https://e.org/a) ![x](https://e.org/i.png) now"),
            "See the docs now"
        );
        assert_eq!(
            spoken("Before\n\n```rust\nlet x = 1;\n```\n\nAfter"),
            "Before\n\nAfter"
        );
        assert_eq!(
            spoken("- one\n* two\n3. three\n> four"),
            "one\ntwo\nthree\nfour"
        );
        assert_eq!(spoken("x <b>y</b>\n\n---\n\nz"), "x y\n\nz");
        assert_eq!(spoken("Use 192.0.2.10 today."), "Use 192.0.2.10 today.");
    }

    #[test]
    fn speech_text_speaks_the_change_only_when_present() {
        let mut item = brief("Deep.");
        assert_eq!(speech_text(&item), "Idea.\n\nIt matters.\n\nDeep.");
        item.what_to_change = Some(String::new());
        assert_eq!(speech_text(&item), "Idea.\n\nIt matters.\n\nDeep.");
        item.what_to_change = Some("Change it.".into());
        assert_eq!(
            speech_text(&item),
            "Idea.\n\nIt matters.\n\nChange it.\n\nDeep."
        );
    }

    #[test]
    fn split_keeps_every_word_and_ip_address() {
        let text = "Block 192.0.2.10 now. Version 1.2.3 is next! Is it? Yes.\n\n".repeat(40);
        let parts = split_speech(&text, 300);
        assert!(parts.len() > 5);
        assert!(parts
            .iter()
            .all(|part| part.len() <= 300 && !part.is_empty()));
        assert_eq!(words(&parts), words(&[text.as_str()]));
    }

    #[test]
    fn split_prefers_paragraph_then_sentence_then_space() {
        assert_eq!(split_speech("short", 100), ["short"]);
        assert_eq!(
            split_speech("One. Two.\n\nThree. Four.", 18),
            ["One. Two.", "Three. Four."]
        );
        assert_eq!(
            split_speech("One. Two three four.", 12),
            ["One.", "Two three", "four."]
        );
        assert!(split_speech("  \n ", 10).is_empty());
    }

    #[test]
    fn split_handles_long_words_and_multibyte_text() {
        let text = "é".repeat(50);
        let parts = split_speech(&text, 15);
        assert!(parts.iter().all(|part| part.len() <= 15));
        assert_eq!(parts.concat(), text);
        // A limit below one character still moves forward.
        assert_eq!(split_speech("日本", 1), ["日", "本"]);
    }
}
