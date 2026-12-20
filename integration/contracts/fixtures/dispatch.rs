// Compiled beside a real generated module by the consumer test.
mod generated;
use snakebridge_guest::{invoke, Call, Correlation, Value};
fn call(name: &str, arg: Value, interface: &str) -> Result<Value, &'static str> {
    let ids = Correlation {
        trace_id: "0123456789abcdef0123456789abcdef", span_id: "fedcba9876543210",
        parent_span_id: None, request_id: "intent", attempt_id: "once",
    };
    let call = Call { correlation: ids, abi: "snakebridge.rust/1", interface,
                      operation: name, args: vec![arg], budget_ms: 5000 };
    let (receipt, result) = invoke(&[generated::EXPORT], call);
    assert_eq!(receipt.attempt_id, "once");
    assert_eq!(receipt.trace_id, "0123456789abcdef0123456789abcdef");
    result
}

#[test]
fn emitted_calls_reach_the_selected_crate() {
    let id = generated::INTERFACE;
    for n in [i64::MIN, -1, 0, i64::MAX] {
        assert!(matches!(call("increment", Value::Int(n), id),
                         Ok(Value::Int(v)) if v == n.saturating_add(1)));
    }
    assert!(matches!(call("echo", Value::Text("λ".into()), id), Ok(Value::Text(v)) if v == "λ"));
    assert!(matches!(call("nested_invert", Value::Bool(true), id), Ok(Value::Bool(false))));
}

#[test]
fn wrong_interface_or_shape_cannot_be_a_success() {
    assert!(call("increment", Value::Int(1), "wrong").is_err());
    assert!(call("increment", Value::Bool(false), generated::INTERFACE).is_err());
    assert!(call("unknown", Value::Int(1), generated::INTERFACE).is_err());
}
