//! Private model for future framed hosts. The driver supplies monotonic
//! elapsed time, reads and write receipts. No runtime or socket dependencies.
#![allow(dead_code)]

enum Event<'a> {
    Input(&'a [u8]),
    Written(usize),
    ElapsedMs(u64),
    Reply(&'a [u8]),
    Revoke,
    Gap,
    Eof,
}

enum Action {
    ReadAtMost(usize),
    Write(Vec<u8>),
    // Driver authenticates the session and checks bounded decoding before
    // presenting a Call. The protocol cannot execute native user code.
    OfferFrame(Vec<u8>),
    Close,
}

// Internal shape only. Each driver owns one engine per session and rejects
// stale completions. A closed session cannot be reused under a new epoch.
trait Engine {
    fn step(&mut self, event: Event<'_>) -> Vec<Action>;
}
