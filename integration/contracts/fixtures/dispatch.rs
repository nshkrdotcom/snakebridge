// Compiled beside a real generated module by the consumer test.
mod generated;
use snakebridge_guest::{invoke, Call, Correlation, DispatchOutcome, Value};
fn call(name: &str, arg: Value, interface: &str) -> DispatchOutcome {
    let ids = Correlation::new(
        "0123456789abcdef0123456789abcdef",
        "fedcba9876543210",
        None,
        "intent",
        "once",
    );
    let call = Call::new(ids, "snakebridge.rust/1", name, interface, 5000, vec![arg]);
    let (receipt, result) = invoke(generated::EXPORTS, call);
    assert_eq!(receipt.attempt_id(), "once");
    assert_eq!(receipt.trace_id(), "0123456789abcdef0123456789abcdef");
    result
}

fn export(path: &str) -> &'static snakebridge_guest::Export {
    generated::EXPORTS
        .iter()
        .find(|e| e.route() == path)
        .unwrap()
}

#[test]
fn emitted_calls_reach_the_selected_crate() {
    let inc = export("reference_guest::increment");
    for n in [i64::MIN, -1, 0, i64::MAX] {
        assert!(
            matches!(call(inc.operation(), Value::Int(n), inc.interface()),
                         DispatchOutcome::Completed(Ok(Value::Int(v))) if v == n.saturating_add(1))
        );
    }
    let echo = export("reference_guest::echo");
    let inv = export("reference_guest::nested::invert");
    assert!(
        matches!(call(echo.operation(), Value::Text("λ".into()), echo.interface()), DispatchOutcome::Completed(Ok(Value::Text(v))) if v == "λ")
    );
    assert!(matches!(
        call(inv.operation(), Value::Bool(true), inv.interface()),
        DispatchOutcome::Completed(Ok(Value::Bool(false)))
    ));
}

#[test]
fn wrong_interface_or_shape_cannot_be_a_success() {
    let inc = export("reference_guest::increment");
    assert!(matches!(
        call(inc.operation(), Value::Int(1), "wrong"),
        DispatchOutcome::Rejected(_)
    ));
    assert!(matches!(
        call(inc.operation(), Value::Bool(false), inc.interface()),
        DispatchOutcome::Rejected(_)
    ));
    assert!(matches!(
        call("unknown", Value::Int(1), inc.interface()),
        DispatchOutcome::Rejected(_)
    ));
}

#[test]
fn ambiguous_expired_or_wrong_abi_calls_cannot_enter_native_code() {
    use snakebridge_guest::Export;
    let export = || {
        Export::new("probe", "abi", "op", "pair", "binding", |_| {
            panic!("unexpected effect")
        })
    };
    let call = |abi, budget| {
        Call::new(
            Correlation::new(
                "0123456789abcdef0123456789abcdef",
                "fedcba9876543210",
                None,
                "req",
                "attempt",
            ),
            abi,
            "op",
            "pair",
            budget,
            vec![],
        )
    };
    for (table, input) in [
        (vec![export(), export()], call("abi", 1)),
        (vec![export()], call("wrong", 1)),
        (vec![export()], call("abi", 0)),
    ] {
        assert!(matches!(
            invoke(&table, input).1,
            DispatchOutcome::Rejected(_)
        ));
    }
}
