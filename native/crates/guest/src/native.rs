//! Private design types. No native resource or transfer profile is enabled.
#![allow(dead_code)]
use std::{marker::PhantomData, rc::Rc};

// Immutable export tables can be shared. Mutable thread-affine state must
// be created, used, explicitly closed and destroyed on its owning lane.
// A driver may send bounded commands to the lane, never this value.
struct AffineDomain<T> {
    epoch: u64,
    resources: T,
    _owner_thread: PhantomData<Rc<()>>,
}

// Shared or device memory needs a separately approved transfer contract.
// No conversion to copied Value, wire field or stable foreign layout.
enum LocalInput<'a> {
    Borrowed(&'a [u8]),
    Owned(Vec<u8>),
}

// Future domain drivers stop admission, drain dependent operations, close
// children first, then confirm release. Drop cannot certify fallible cleanup.
enum Release {
    Pending,
    Confirmed,
    Unresolved,
}
