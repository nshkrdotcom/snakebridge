//! Direct, independent upstream oracles for the exposed development corpus.
//! No compiler output, wrapper, scenario catalog, Bridge or Pit code is read.
use std::env;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::PathBuf;

fn quoted(value: &str) -> String {
    let mut out = String::from("\"");
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{0000}'..='\u{001f}' => out.push_str(&format!("\\u{:04x}", u32::from(ch))),
            _ => out.push(ch),
        }
    }
    out.push('"');
    out
}

fn bytes(value: &[u8]) -> String {
    let hex: String = value.iter().map(|byte| format!("{byte:02x}")).collect();
    format!("{{\"bytes_hex\":{}}}", quoted(&hex))
}

fn strings(value: &[String]) -> String {
    format!("[{}]", value.iter().map(|v| quoted(v)).collect::<Vec<_>>().join(","))
}

fn complete(identity: &str, value: String) -> String {
    format!("{{\"id\":{},\"status\":\"completed\",\"value\":{},\"error\":null}}", quoted(identity), value)
}

fn handle(kind: &str) -> String {
    format!("{{\"handle_kind\":{}}}", quoted(kind))
}

fn observe(family: &str, role: &str) -> Result<Vec<String>, String> {
    let declared = role == "declared";
    if !matches!(role, "selection_only" | "declared" | "negative") {
        return Err("unknown role".into());
    }
    if !matches!(family, "deunicode" | "shell-words" | "textwrap" | "escape8259"
        | "pluralizer" | "base91" | "unicode-normalization" | "enquote"
        | "stringcase" | "glob" | "voca_rs" | "unescaper" | "adler2") {
        return Err("unknown family".into());
    }
    if role == "negative" {
        // The native function types below are compiled independently. The
        // negative supplies an object for a string/byte-slice argument, or text
        // for adler2's byte slice. Such input is outside that native domain.
        // No foreign call/effect occurs here. The generated public wrapper must
        // independently refuse the same input before dispatch.
        return Ok(vec!["{\"id\":\"value\",\"status\":\"rejected\",\"value\":null,\"error\":{\"code\":\"invalid_arguments\",\"message\":\"outside declared native input domain\"}}".into()]);
    }
    let value = match family {
        "deunicode" => quoted(&if declared { deunicode::deunicode_with_tofu("météo", "?") } else { deunicode::deunicode("café") }),
        "shell-words" => strings(&shell_words::split(if declared { "a\\ b d" } else { "a 'b c'" }).map_err(|e| e.to_string())?),
        "textwrap" => quoted(&if declared { textwrap::dedent("  abc\n  ok") } else { textwrap::indent("a\nb", ".") }),
        "escape8259" => quoted(&if declared { escape8259::unescape_string("a\\nb".into()).map_err(|e| format!("{e:?}"))? } else { escape8259::escape_string("a\nb".into()) }),
        "pluralizer" if declared => {
            pluralizer::add_irregular_rule("r34x".into(), "r34xx".into());
            return Ok(vec![complete("configure", "null".into()), complete("value", quoted(&pluralizer::pluralize("r34x", 3, true)))]);
        }
        "pluralizer" => quoted(&pluralizer::pluralize("dog", 2, false)),
        "base91" => bytes(&if declared { base91::slice_decode(b"abc") } else { base91::slice_encode(b"abc") }),
        "unicode-normalization" => if declared { unicode_normalization::is_nfd("é") } else { unicode_normalization::is_nfc("é") }.to_string(),
        "enquote" => quoted(&enquote::unquote(if declared { "'world'" } else { "\"Hello\"" }).map_err(|e| format!("{e:?}"))?),
        "stringcase" => quoted(&if declared { stringcase::snake_case("SomeWord") } else { stringcase::kebab_case("NewName") }),
        "glob" if declared => {
            let pattern = glob::Pattern::new("a*").map_err(|e| e.to_string())?;
            let matched = pattern.matches("ab");
            drop(pattern);
            return Ok(vec![complete("create", handle("pattern")), complete("match", matched.to_string())]);
        }
        "glob" => quoted(&glob::Pattern::escape("a*")),
        "voca_rs" => if declared { voca_rs::count::count_substrings("banana", "na") } else { voca_rs::count::count("abc") }.to_string(),
        "unescaper" => quoted(&if declared { unescaper::unescape_lossy("z\\t") } else { unescaper::unescape("a\\nb").map_err(|e| e.to_string())? }),
        "adler2" if declared => {
            let mut state = adler2::Adler32::new();
            state.write_slice(b"hello world");
            let checksum = state.checksum();
            // Adler32 owns no external allocation. The scoped value is no
            // longer retained when the observation is returned.
            return Ok(vec![complete("create", handle("adler2_state")), complete("write", "null".into()), complete("checksum", checksum.to_string())]);
        }
        "adler2" => adler2::adler32_slice(b"hello world").to_string(),
        _ => return Err("unknown family".into()),
    };
    Ok(vec![complete("value", value)])
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.len() != 6 || args[2] != "--root" || args[4] != "--output" {
        return Err("family role --root ABS --output ABS/observation.json required".into());
    }
    let root = PathBuf::from(&args[3]);
    let output = PathBuf::from(&args[5]);
    let meta = fs::symlink_metadata(&root)?;
    if !root.is_absolute() || !meta.is_dir() || meta.file_type().is_symlink()
        || output != root.join("observation.json") || fs::read_dir(&root)?.next().is_some() {
        return Err("fresh empty native effect directory and owned output required".into());
    }
    let values = observe(&args[0], &args[1]).map_err(std::io::Error::other)?;
    if fs::read_dir(&root)?.next().is_some() {
        return Err("unexpected native file effect".into());
    }
    let observation = format!("{{\"schema\":\"snakebridge.ffi.observation/1\",\"status\":\"completed\",\"values\":[{}],\"effects\":{{}},\"cleanup\":\"complete\",\"live_objects\":0}}", values.join(","));
    let mut file = OpenOptions::new().create_new(true).write(true).open(output)?;
    file.write_all(observation.as_bytes())?;
    file.sync_all()?;
    Ok(())
}
