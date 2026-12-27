mod namespace;
use std::{
    env,
    io::{self, Read},
};

fn main() -> Result<(), String> {
    let mut args = env::args().skip(1).peekable();
    if args.peek().map(String::as_str) == Some("--namespace") {
        args.next();
        let root = args.next().ok_or("missing crate root")?;
        let features = serde_json::from_str(&args.next().ok_or("missing selected Cargo features")?)
            .map_err(|e| e.to_string())?;
        println!(
            "{}",
            namespace::discover(root.as_ref(), &args.collect::<Vec<_>>(), features)?
        );
        return Ok(());
    }
    let input: Box<dyn Read> = if args.peek().map(String::as_str) == Some("--source") {
        args.next();
        let file = args.next().ok_or("missing source path")?;
        Box::new(std::fs::File::open(file).map_err(|e| e.to_string())?)
    } else {
        Box::new(io::stdin())
    };
    let module = args.next();
    let selected: std::collections::BTreeSet<_> = args.collect();
    let mut source = String::new();
    input
        .take(4_194_305)
        .read_to_string(&mut source)
        .map_err(|e| e.to_string())?;
    println!(
        "{}",
        snakebridge_rust_observer::inventory(
            &module.ok_or("expected dependency module")?,
            &source,
            selected
        )?
    );
    Ok(())
}
