pub fn increment(n: i64) -> i64 {
    n.saturating_add(1)
}
pub fn echo(s: String) -> String {
    s
}
pub mod nested {
    pub fn invert(value: bool) -> bool {
        !value
    }
}

pub fn identity() -> i64 {
    std::process::id().into()
}

pub fn descendant() -> i64 {
    #[cfg(windows)]
    {
        // Inherit Job membership. A bounded wait also limits leaks on a failing candidate.
        let child = std::process::Command::new("ping.exe")
            .args(["-n", "61", "127.0.0.1"])
            .stdout(std::process::Stdio::null())
            .spawn()
            .unwrap();
        child.id().into()
    }
    #[cfg(not(windows))]
    panic!("tree custody is a Windows-only claim")
}

pub fn crash(marker: String) -> bool {
    use std::io::Write;
    let mut out = std::fs::OpenOptions::new()
        .append(true)
        .create(true)
        .open(marker)
        .unwrap();
    out.write_all(b"!").unwrap();
    out.sync_all().unwrap();
    std::process::exit(71)
}

pub fn record(path: String, token: String) -> String {
    use std::io::Write;
    let mut file = std::fs::OpenOptions::new()
        .append(true)
        .create(true)
        .open(path)
        .unwrap();
    file.write_all(token.as_bytes()).unwrap();
    token
}

// Set by the fixture's actual serving loop once connected. Never use requested options.
pub static READER: std::sync::OnceLock<&'static str> = std::sync::OnceLock::new();
pub fn channel() -> String {
    READER.get().expect("missing serving reader").to_string()
}
