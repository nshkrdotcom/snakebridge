// Shared by generated Rust modules. No sockets, BEAM terms or OS handles.
pub enum Value { Text(String), Bool(bool), Int(i64) }

pub enum DispatchOutcome {
    Rejected(&'static str),
    Completed(Result<Value, &'static str>),
    // The host/transport owns inference after possible dispatch or lost settlement.
    Unknown(&'static str),
}
pub type Dispatch = fn(&str, &str, &str, Vec<Value>) -> DispatchOutcome;

pub struct Correlation<'a> {
    pub trace_id: &'a str,
    pub span_id: &'a str,
    pub parent_span_id: Option<&'a str>,
    pub request_id: &'a str,
    pub attempt_id: &'a str,
}

pub struct Call<'a> {
    pub correlation: Correlation<'a>,
    pub abi: &'a str,
    pub interface: &'a str,
    pub operation: &'a str,
    pub budget_ms: u64,
    pub args: Vec<Value>,
}

pub struct Export {
    pub route: &'static str,
    pub operation: &'static str,
    pub interface: &'static str,
    pub dispatch: Dispatch,
}

// The binding owns byte limits, authentication, remaining time and settlement.
// Return the same IDs even for a rejected interface. No transport retry here.
pub fn invoke<'a>(exports: &[Export], call: Call<'a>)
    -> (Correlation<'a>, DispatchOutcome) {
    // A combined release cannot resolve an ambiguous pair by registration order.
    let mut matching = exports.iter().filter(|e| e.operation == call.operation && e.interface == call.interface);
    let result = if call.budget_ms == 0 {
        DispatchOutcome::Rejected("expired")
    } else if let Some(export) = matching.next() {
        if matching.next().is_some() {
            DispatchOutcome::Rejected("ambiguous_export")
        } else {
            (export.dispatch)(call.abi, call.interface, call.operation, call.args)
        }
    } else {
        DispatchOutcome::Rejected("unknown_interface")
    };
    (call.correlation, result)
}
