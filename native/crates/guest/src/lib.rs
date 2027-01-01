#![forbid(unsafe_code)]
//! Library surface for the paired generated adapter. No transport or async runtime.
//! The linked handler uses OS randomness for scoped resource identities.
//! Only a trusted host can accept a deployment and grant an operation. Matching
//! an export below checks the local table and never issues such a grant.

/// Copied arguments only. Buffers with a native lifetime stay in their domain.
#[non_exhaustive]
pub enum Value {
    Text(String),
    Bool(bool),
    Int(i64),
}

#[non_exhaustive]
pub enum DispatchOutcome {
    Rejected(&'static str),
    Completed(Result<Value, &'static str>),
    Unknown(&'static str),
}

pub struct Correlation<'a> {
    trace_id: &'a str,
    span_id: &'a str,
    parent_span_id: Option<&'a str>,
    request_id: &'a str,
    attempt_id: &'a str,
}

impl<'a> Correlation<'a> {
    pub fn new(
        trace_id: &'a str,
        span_id: &'a str,
        parent_span_id: Option<&'a str>,
        request_id: &'a str,
        attempt_id: &'a str,
    ) -> Self {
        Self {
            trace_id,
            span_id,
            parent_span_id,
            request_id,
            attempt_id,
        }
    }
    pub fn trace_id(&self) -> &'a str {
        self.trace_id
    }
    pub fn span_id(&self) -> &'a str {
        self.span_id
    }
    pub fn parent_span_id(&self) -> Option<&'a str> {
        self.parent_span_id
    }
    pub fn request_id(&self) -> &'a str {
        self.request_id
    }
    pub fn attempt_id(&self) -> &'a str {
        self.attempt_id
    }
}

/// Untrusted input. Transport enforces bounded decoding and peer authentication.
pub struct Call<'a> {
    correlation: Correlation<'a>,
    abi: &'a str,
    interface: &'a str,
    operation: &'a str,
    budget_ms: u64,
    args: Vec<Value>,
}

impl<'a> Call<'a> {
    pub fn new(
        correlation: Correlation<'a>,
        abi: &'a str,
        operation: &'a str,
        interface: &'a str,
        budget_ms: u64,
        args: Vec<Value>,
    ) -> Self {
        Self {
            correlation,
            abi,
            operation,
            interface,
            budget_ms,
            args,
        }
    }
}

/// Only invoke constructs this move-only projection. Generated code must
/// finish typed argument and arity checks before calling the domain function.
pub struct Matched {
    operation: &'static str,
    interface: &'static str,
    args: Vec<Value>,
}
impl Matched {
    pub fn into_parts(self) -> (&'static str, &'static str, Vec<Value>) {
        (self.operation, self.interface, self.args)
    }
}

pub struct Export {
    route: &'static str,
    binding_id: &'static str,
    abi: &'static str,
    operation: &'static str,
    interface: &'static str,
    dispatch: fn(Matched) -> DispatchOutcome,
}

impl Export {
    pub const fn new(
        route: &'static str,
        abi: &'static str,
        operation: &'static str,
        interface: &'static str,
        binding_id: &'static str,
        dispatch: fn(Matched) -> DispatchOutcome,
    ) -> Self {
        Self {
            route,
            abi,
            operation,
            interface,
            binding_id,
            dispatch,
        }
    }
    pub fn binding_id(&self) -> &'static str {
        self.binding_id
    }
    pub fn route(&self) -> &'static str {
        self.route
    }
    pub fn operation(&self) -> &'static str {
        self.operation
    }
    pub fn interface(&self) -> &'static str {
        self.interface
    }
}

pub fn invoke<'a>(exports: &[Export], call: Call<'a>) -> (Correlation<'a>, DispatchOutcome) {
    let mut matching = exports
        .iter()
        .filter(|e| e.operation == call.operation && e.interface == call.interface);
    let result = if call.budget_ms == 0 {
        DispatchOutcome::Rejected("expired")
    } else if let Some(export) = matching.next() {
        if matching.next().is_some() {
            DispatchOutcome::Rejected("ambiguous_export")
        } else if export.abi != call.abi {
            DispatchOutcome::Rejected("wrong_abi")
        } else {
            (export.dispatch)(Matched {
                operation: export.operation,
                interface: export.interface,
                args: call.args,
            })
        }
    } else {
        DispatchOutcome::Rejected("unknown_interface")
    };
    (call.correlation, result)
}

#[cfg(feature = "linked")]
pub mod linked;

/// Verified static entry inputs for generated one-shot guests.
#[cfg(feature = "linked")]
pub mod launch;
