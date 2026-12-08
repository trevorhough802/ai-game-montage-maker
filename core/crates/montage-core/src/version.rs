//! Dotted numeric versions such as `2026.12.0` (calendar versions for presets)
//! or `1.4.2`. Missing parts compare as zero, so `1.2` == `1.2.0`.

use std::cmp::Ordering;

pub fn compare(a: &str, b: &str) -> Ordering {
    let pa = parts(a);
    let pb = parts(b);
    let n = pa.len().max(pb.len());
    for i in 0..n {
        let x = pa.get(i).copied().unwrap_or(0);
        let y = pb.get(i).copied().unwrap_or(0);
        match x.cmp(&y) {
            Ordering::Equal => continue,
            o => return o,
        }
    }
    Ordering::Equal
}

pub fn is_newer(candidate: &str, current: &str) -> bool {
    compare(candidate, current) == Ordering::Greater
}

fn parts(v: &str) -> Vec<u64> {
    v.trim()
        .trim_start_matches('v')
        .split(['.', '-', '+'])
        .map(|p| {
            p.chars()
                .take_while(|c| c.is_ascii_digit())
                .collect::<String>()
        })
        .map(|p| p.parse().unwrap_or(0))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn compares_calendar_versions() {
        assert!(is_newer("2026.12.1", "2026.12.0"));
        assert!(is_newer("2027.1.0", "2026.12.9"));
        assert!(!is_newer("2026.12", "2026.12.0"));
        assert_eq!(compare("v1.2.3", "1.2.3"), Ordering::Equal);
    }
}
