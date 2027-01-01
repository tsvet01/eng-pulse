//! Candidate pool curation and source-diversity guardrails for daily selection.

use std::collections::{BTreeMap, HashMap, HashSet};

use chrono::{Duration, NaiveDate};
use llm_client::extract_domain;
use tracing::{info, warn};

use crate::fetcher::Article;
use crate::manifest::ManifestEntry;

/// Do not pick the same domain again within this many days.
pub(crate) const DOMAIN_COOLDOWN_DAYS: i64 = 3;

/// Rolling window (days) for the per-domain pick quota.
pub(crate) const DOMAIN_QUOTA_WINDOW_DAYS: i64 = 7;

/// Maximum picks allowed from any single domain within `DOMAIN_QUOTA_WINDOW_DAYS`.
pub(crate) const DOMAIN_QUOTA_MAX_PICKS: usize = 2;

/// Maximum candidates from any single domain entering Phase 1 selection.
pub(crate) const MAX_CANDIDATES_PER_DOMAIN: usize = 3;

/// Lowercased host with any leading `www.` removed.
pub(crate) fn normalize_domain(url: &str) -> String {
    let host = extract_domain(url).to_ascii_lowercase();
    host.strip_prefix("www.").unwrap_or(&host).to_string()
}

/// Strip URL fragments and `utm_*` tracking parameters so cross-feed duplicates
/// and manifest URLs match reliably.
pub(crate) fn canonical_url(raw: &str) -> String {
    let Ok(mut parsed) = url::Url::parse(raw) else {
        return raw.to_string();
    };
    parsed.set_fragment(None);
    let kept: Vec<(String, String)> = parsed
        .query_pairs()
        .filter(|(k, _)| !k.to_ascii_lowercase().starts_with("utm_"))
        .map(|(k, v)| (k.into_owned(), v.into_owned()))
        .collect();
    if kept.is_empty() {
        parsed.set_query(None);
    } else {
        let mut pairs = parsed.query_pairs_mut();
        pairs.clear();
        for (k, v) in kept {
            pairs.append_pair(&k, &v);
        }
    }
    parsed.to_string()
}

/// True for translated reposts (e.g. Habr `[Перевод]` / `[Translation]` entries).
pub(crate) fn is_translated_repost(title: &str) -> bool {
    let lower = title.trim().to_lowercase();
    lower.starts_with("[перевод]") || lower.starts_with("[translation]")
}

/// Remove articles already selected recently (by canonical URL) and intra-day
/// duplicates across feeds (e.g. cross-posted Habr hubs).
pub(crate) fn dedup_articles(
    articles: Vec<Article>,
    recent_canonical_urls: &HashSet<String>,
) -> Vec<Article> {
    let mut seen = HashSet::new();
    let mut kept = Vec::with_capacity(articles.len());
    for article in articles {
        let canon = canonical_url(&article.url);
        if recent_canonical_urls.contains(&canon) {
            continue;
        }
        if seen.insert(canon) {
            kept.push(article);
        }
    }
    kept
}

/// Drop translated reposts unless doing so would empty the candidate pool.
pub(crate) fn filter_translated_reposts(articles: Vec<Article>) -> Vec<Article> {
    let original_len = articles.len();
    let kept: Vec<Article> = articles
        .iter()
        .filter(|a| !is_translated_repost(&a.title))
        .cloned()
        .collect();
    if kept.is_empty() && original_len > 0 {
        warn!(
            count = original_len,
            "All candidates are translated reposts; keeping pool intact"
        );
        return articles;
    }
    if kept.len() < original_len {
        info!(
            removed = original_len - kept.len(),
            remaining = kept.len(),
            "Filtered translated reposts"
        );
    }
    kept
}

/// Domains blocked for `run_date` based on recent daily picks in `manifest`:
/// - picked within the last `DOMAIN_COOLDOWN_DAYS` days, or
/// - picked at least `DOMAIN_QUOTA_MAX_PICKS` times in the last `DOMAIN_QUOTA_WINDOW_DAYS` days.
pub(crate) fn blocked_domains(
    manifest: &[ManifestEntry],
    run_date: NaiveDate,
    is_daily_pick: fn(&ManifestEntry) -> bool,
) -> HashSet<String> {
    let today_str = run_date.format("%Y-%m-%d").to_string();
    let cooldown_start = (run_date - Duration::days(DOMAIN_COOLDOWN_DAYS))
        .format("%Y-%m-%d")
        .to_string();
    let quota_start = (run_date - Duration::days(DOMAIN_QUOTA_WINDOW_DAYS))
        .format("%Y-%m-%d")
        .to_string();

    let mut seen_dates: HashSet<&str> = HashSet::new();
    let mut blocked: HashSet<String> = HashSet::new();
    let mut window_counts: HashMap<String, usize> = HashMap::new();

    for entry in manifest.iter().filter(|e| is_daily_pick(e)) {
        if entry.date >= today_str || entry.date < quota_start {
            continue;
        }
        if !seen_dates.insert(entry.date.as_str()) {
            continue;
        }
        let Some(url) = entry.original_url.as_deref() else {
            continue;
        };
        let domain = normalize_domain(url);
        if domain == "unknown" {
            continue;
        }
        if entry.date >= cooldown_start {
            blocked.insert(domain.clone());
        }
        let count = window_counts.entry(domain.clone()).or_insert(0);
        *count += 1;
        if *count >= DOMAIN_QUOTA_MAX_PICKS {
            blocked.insert(domain);
        }
    }

    blocked
}

/// Filter out candidates from blocked domains unless that would empty the pool.
pub(crate) fn apply_domain_cooldown(
    articles: Vec<Article>,
    blocked: &HashSet<String>,
) -> Vec<Article> {
    if blocked.is_empty() {
        return articles;
    }
    let original_len = articles.len();
    let kept: Vec<Article> = articles
        .iter()
        .filter(|a| !blocked.contains(&normalize_domain(&a.url)))
        .cloned()
        .collect();
    if kept.is_empty() && original_len > 0 {
        warn!(
            blocked = ?blocked,
            "All candidates are from cooled-down domains; keeping pool intact"
        );
        return articles;
    }
    if kept.len() < original_len {
        info!(
            removed = original_len - kept.len(),
            remaining = kept.len(),
            blocked = ?blocked,
            "Filtered candidates from cooled-down or over-quota domains"
        );
    }
    kept
}

/// Cap candidates per domain so high-volume hubs cannot crowd out single blogs.
/// When a domain exceeds `max_per_domain`, articles are interleaved round-robin
/// across its sources (newest first within each source).
pub(crate) fn cap_candidates_per_domain(
    articles: Vec<Article>,
    max_per_domain: usize,
) -> Vec<Article> {
    if max_per_domain == 0 {
        return Vec::new();
    }

    let mut by_domain: BTreeMap<String, Vec<Article>> = BTreeMap::new();
    for article in articles {
        by_domain
            .entry(normalize_domain(&article.url))
            .or_default()
            .push(article);
    }

    let mut kept = Vec::new();
    for (_domain, domain_articles) in by_domain {
        if domain_articles.len() <= max_per_domain {
            kept.extend(domain_articles);
            continue;
        }

        let mut by_source: BTreeMap<String, Vec<Article>> = BTreeMap::new();
        for article in domain_articles {
            by_source
                .entry(article.source.clone())
                .or_default()
                .push(article);
        }
        for list in by_source.values_mut() {
            list.sort_by(|a, b| {
                b.published_at
                    .cmp(&a.published_at)
                    .then_with(|| a.title.cmp(&b.title))
            });
        }

        let mut queues: Vec<std::collections::VecDeque<Article>> = by_source
            .into_values()
            .map(std::collections::VecDeque::from)
            .collect();

        let mut taken = 0;
        while taken < max_per_domain {
            let mut progressed = false;
            for queue in &mut queues {
                if taken >= max_per_domain {
                    break;
                }
                if let Some(article) = queue.pop_front() {
                    kept.push(article);
                    taken += 1;
                    progressed = true;
                }
            }
            if !progressed {
                break;
            }
        }
    }

    kept
}

/// Deterministic order keyed by `(seed, canonical_url)` so candidate index
/// order never depends on `sources.json` layout.
pub(crate) fn shuffle_deterministic(articles: &mut [Article], seed: &str) {
    articles.sort_by_cached_key(|a| {
        let canon = canonical_url(&a.url);
        (order_hash(seed, &canon), canon)
    });
}

fn order_hash(seed: &str, key: &str) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for byte in seed.bytes().chain([0xff]).chain(key.bytes()) {
        h ^= u64::from(byte);
        h = h.wrapping_mul(0x100000001b3);
    }
    // SplitMix64 finalizer for uniform bit distribution across similar URLs.
    h ^= h >> 30;
    h = h.wrapping_mul(0xbf58476d1ce4e5b9);
    h ^= h >> 27;
    h = h.wrapping_mul(0x94d049bb133111eb);
    h ^ (h >> 31)
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::Utc;

    fn article(source: &str, title: &str, url: &str, hours_ago: i64) -> Article {
        Article {
            title: title.to_string(),
            url: url.to_string(),
            source: source.to_string(),
            published_at: Utc::now() - Duration::hours(hours_ago),
        }
    }

    fn manifest_entry(
        date: &str,
        url: Option<&str>,
        prompt_version: Option<&str>,
    ) -> ManifestEntry {
        ManifestEntry {
            date: date.to_string(),
            url: format!("https://storage.googleapis.com/bucket/{date}.json"),
            title: format!("Title {date}"),
            summary_snippet: String::new(),
            original_url: url.map(String::from),
            model: None,
            selected_by: None,
            prompt_version: prompt_version.map(String::from),
            eval_score: None,
            format: None,
            audio: None,
        }
    }

    fn is_daily(e: &ManifestEntry) -> bool {
        matches!(e.prompt_version.as_deref(), None | Some("v3"))
    }

    #[test]
    fn test_normalize_domain_strips_www_and_lowercases() {
        assert_eq!(
            normalize_domain("https://www.Databricks.com/blog/post"),
            "databricks.com"
        );
        assert_eq!(
            normalize_domain("https://habr.com/ru/articles/1125234/?utm_source=habrahabr"),
            "habr.com"
        );
        assert_eq!(normalize_domain("not-a-url"), "unknown");
    }

    #[test]
    fn test_canonical_url_strips_utm_and_fragment_preserving_real_params() {
        assert_eq!(
            canonical_url(
                "https://habr.com/ru/articles/1125234/?utm_campaign=1125234&utm_source=habrahabr&utm_medium=rss#comments"
            ),
            "https://habr.com/ru/articles/1125234/"
        );
        assert_eq!(
            canonical_url("https://news.ycombinator.com/item?id=42&utm_source=rss#top"),
            "https://news.ycombinator.com/item?id=42"
        );
    }

    #[test]
    fn test_is_translated_repost_matches_prefixes_only() {
        assert!(is_translated_repost(
            "[Перевод] Что на самом деле делает malloc"
        ));
        assert!(is_translated_repost("  [Translation] What malloc does"));
        assert!(!is_translated_repost(
            "Building a Translation Engine in Rust"
        ));
        assert!(!is_translated_repost("Fast Decision Tree Inference on CPU"));
    }

    #[test]
    fn test_dedup_articles_removes_recent_and_intraday_utm_duplicates() {
        let recent: HashSet<String> = [canonical_url(
            "https://habr.com/ru/articles/100/?utm_source=old",
        )]
        .into_iter()
        .collect();

        let articles = vec![
            article(
                "Habr: C++",
                "Already picked",
                "https://habr.com/ru/articles/100/?utm_source=new",
                2,
            ),
            article(
                "Habr: C++",
                "Cross-posted",
                "https://habr.com/ru/articles/200/?utm_campaign=cpp",
                2,
            ),
            article(
                "Habr: HI",
                "Cross-posted",
                "https://habr.com/ru/articles/200/?utm_campaign=hi",
                2,
            ),
            article("ClickHouse", "Fresh", "https://clickhouse.com/blog/x", 1),
        ];

        let kept = dedup_articles(articles, &recent);
        assert_eq!(kept.len(), 2);
        assert_eq!(kept[0].title, "Cross-posted");
        assert_eq!(kept[0].source, "Habr: C++");
        assert_eq!(kept[1].title, "Fresh");
    }

    #[test]
    fn test_filter_translated_reposts_drops_translations_with_safe_fallback() {
        let mixed = vec![
            article("Habr: C++", "[Перевод] Copy", "https://habr.com/1", 1),
            article("ClickHouse", "Original", "https://clickhouse.com/1", 1),
        ];
        let kept = filter_translated_reposts(mixed);
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0].title, "Original");

        let only_translations = vec![article(
            "Habr: C++",
            "[Перевод] Only option",
            "https://habr.com/2",
            1,
        )];
        let fallback = filter_translated_reposts(only_translations);
        assert_eq!(fallback.len(), 1);
    }

    #[test]
    fn test_blocked_domains_enforces_cooldown_and_weekly_quota() {
        let run_date = NaiveDate::from_ymd_opt(2026, 12, 27).unwrap();
        let manifest = vec![
            // Same day (ignored)
            manifest_entry("2026-12-27", Some("https://today.dev/a"), Some("v3")),
            // Within 3-day cooldown -> blocked
            manifest_entry("2026-12-24", Some("https://habr.com/ru/1"), Some("v3")),
            // Outside 3-day cooldown, only 1 pick in 7d -> allowed
            manifest_entry("2026-12-23", Some("https://calif.io/1"), Some("v3")),
            // Legacy duplicate on same date -> still only 1 pick -> allowed
            manifest_entry("2026-12-23", Some("https://calif.io/1"), None),
            // Beta entry -> ignored
            manifest_entry("2026-12-26", Some("https://beta.dev/1"), Some("v2")),
            // Outside 3-day cooldown, but 2 picks in 7d (Dec 22 & Dec 20) -> blocked
            manifest_entry(
                "2026-12-22",
                Some("https://www.databricks.com/blog/1"),
                Some("v3"),
            ),
            manifest_entry(
                "2026-12-20",
                Some("https://databricks.com/blog/2"),
                Some("v3"),
            ),
            // Older than 7 days -> ignored
            manifest_entry("2026-12-18", Some("https://old.dev/1"), Some("v3")),
            manifest_entry("2026-12-19", Some("https://old.dev/2"), Some("v3")),
        ];

        let blocked = blocked_domains(&manifest, run_date, is_daily);
        assert!(blocked.contains("habr.com"));
        assert!(blocked.contains("databricks.com"));
        assert!(!blocked.contains("calif.io"));
        assert!(!blocked.contains("today.dev"));
        assert!(!blocked.contains("beta.dev"));
        assert!(!blocked.contains("old.dev"));
    }

    #[test]
    fn test_apply_domain_cooldown_filters_or_falls_back_if_empty() {
        let blocked: HashSet<String> = ["habr.com".to_string()].into_iter().collect();

        let mixed = vec![
            article("Habr", "H1", "https://habr.com/1", 1),
            article("ClickHouse", "C1", "https://clickhouse.com/1", 1),
        ];
        let filtered = apply_domain_cooldown(mixed, &blocked);
        assert_eq!(filtered.len(), 1);
        assert_eq!(filtered[0].title, "C1");

        let only_blocked = vec![article("Habr", "H1", "https://habr.com/1", 1)];
        let fallback = apply_domain_cooldown(only_blocked, &blocked);
        assert_eq!(fallback.len(), 1);
    }

    #[test]
    fn test_cap_candidates_per_domain_round_robins_sources_and_keeps_distinct_hn_hosts() {
        let articles = vec![
            article("Habr: C++", "cpp-old", "https://habr.com/1", 10),
            article("Habr: C++", "cpp-new", "https://habr.com/2", 1),
            article("Habr: C++", "cpp-mid", "https://habr.com/3", 5),
            article("Habr: HI", "hi-old", "https://habr.com/4", 9),
            article("Habr: HI", "hi-new", "https://habr.com/5", 2),
            article("Hacker News", "hn-1", "https://a.example.com/1", 1),
            article("Hacker News", "hn-2", "https://b.example.com/1", 1),
            article("Hacker News", "hn-3", "https://c.example.com/1", 1),
            article("Hacker News", "hn-4", "https://d.example.com/1", 1),
        ];

        let capped = cap_candidates_per_domain(articles, 3);
        let habr: Vec<&str> = capped
            .iter()
            .filter(|a| normalize_domain(&a.url) == "habr.com")
            .map(|a| a.title.as_str())
            .collect();
        // 3 total Habr articles, interleaved newest-first across both hubs
        assert_eq!(habr, vec!["cpp-new", "hi-new", "cpp-mid"]);

        let hn_count = capped.iter().filter(|a| a.source == "Hacker News").count();
        assert_eq!(
            hn_count, 4,
            "distinct HN external domains are not collapsed"
        );
    }

    #[test]
    fn test_shuffle_deterministic_is_invariant_to_input_order() {
        let mut a = vec![
            article("S1", "A", "https://habr.com/1", 1),
            article("S2", "B", "https://clickhouse.com/1", 1),
            article("S3", "C", "https://databricks.com/1", 1),
            article("S4", "D", "https://calif.io/1", 1),
            article("S5", "E", "https://antithesis.com/1", 1),
        ];
        let mut b = a.clone();
        b.reverse();

        shuffle_deterministic(&mut a, "2026-12-27");
        shuffle_deterministic(&mut b, "2026-12-27");

        let titles_a: Vec<&str> = a.iter().map(|x| x.title.as_str()).collect();
        let titles_b: Vec<&str> = b.iter().map(|x| x.title.as_str()).collect();
        assert_eq!(titles_a, titles_b);

        let mut c = a.clone();
        shuffle_deterministic(&mut c, "2026-12-28");
        let titles_c: Vec<&str> = c.iter().map(|x| x.title.as_str()).collect();
        assert_ne!(titles_a, titles_c);
    }
}
