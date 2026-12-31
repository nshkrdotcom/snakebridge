//! Independent native oracle with no dependency on either guest SDK.
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::io::{Read, Write};

fn run(actions: &[Value]) -> Value {
    assert!((1..=20).contains(&actions.len()) && actions[0]["kind"] == "retain");
    let mut objects: BTreeMap<usize, Vec<u8>> = BTreeMap::new();
    let mut aliases = Vec::new();
    let mut observations = Vec::new();
    let mut serial = 0_usize;
    for action in actions {
        let kind = action["kind"].as_str().expect("action");
        let mut value = Value::Null;
        let mut error = Value::Null;
        let mut status = "completed";
        match kind {
            "retain" => {
                let hex = action["bytes_hex"].as_str().expect("bytes");
                assert!(hex.len() <= 128 && hex.len() % 2 == 0 && hex.is_ascii());
                let bytes = (0..hex.len()).step_by(2)
                    .map(|at| u8::from_str_radix(&hex[at..at + 2], 16).expect("hex"))
                    .collect();
                objects.insert(serial, numbers::retain(bytes));
                aliases.push(serial);
                serial += 1;
                value = json!({"handle_kind": "buffer"});
            }
            "sort" => {
                let input = action["values"].as_array().expect("values");
                assert!(input.len() <= 32);
                let values: Vec<i64> = input.iter().map(|v| v.as_i64().expect("integer")).collect();
                assert!(values.iter().all(|v| (-100_000..=100_000).contains(v)));
                value = json!(numbers::order(values));
            }
            "error" => {
                let failure = numbers::square(1_099_511_627_776).expect_err("native overflow");
                error = json!({"code": "foreign_error", "message": failure});
            }
            "size" | "release" | "stale" | "alias" => {
                let index = usize::try_from(action["index"].as_u64().expect("index")).expect("index width");
                let identifier = aliases[index % aliases.len()];
                if kind == "alias" {
                    aliases.push(identifier);
                    value = json!({"alias": identifier});
                } else if kind == "stale" || !objects.contains_key(&identifier) {
                    status = "rejected";
                    error = json!({"code": "stale_handle"});
                } else if kind == "size" {
                    value = json!(numbers::size(objects.get(&identifier).expect("owned value")));
                } else {
                    drop(objects.remove(&identifier).expect("owned value"));
                }
            }
            _ => panic!("unknown action"),
        }
        observations.push(json!({"status": status, "value": value, "error": error}));
    }
    let live_before_close = objects.len();
    objects.clear();
    json!({"schema": "snakebridge.semantic.observation/1", "language": "rust",
        "observations": observations, "live_before_close": live_before_close,
        "live_after_close": objects.len(), "cleanup": "complete"})
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    assert!(args.len() == 4 && args[0] == "--input" && args[2] == "--output");
    let mut bytes = Vec::new();
    std::fs::File::open(&args[1]).expect("input").take(262_145).read_to_end(&mut bytes).expect("input read");
    assert!(bytes.len() <= 262_144);
    let document: Value = serde_json::from_slice(&bytes).expect("history json");
    assert!(document.as_object().expect("object").len() == 2 && document["schema"] == "snakebridge.semantic.history/1");
    let output = run(document["actions"].as_array().expect("actions"));
    let mut file = std::fs::OpenOptions::new().write(true).create_new(true).open(&args[3]).expect("fresh output");
    file.write_all(&serde_json::to_vec(&output).expect("observation encoding")).expect("observation write");
    file.sync_all().expect("observation sync");
}
