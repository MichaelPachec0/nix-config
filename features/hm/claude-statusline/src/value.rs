//! JSON value helpers with the original Python script's semantics.

use serde_json::Value;

/// Walk a key path. Missing keys, non-object steps, null and false all give
/// None (the script's `get`, i.e. jq `// empty`).
pub fn get<'a>(v: &'a Value, path: &[&str]) -> Option<&'a Value> {
    let mut cur = v;
    for key in path {
        cur = cur.as_object()?.get(*key)?;
    }
    match cur {
        Value::Null | Value::Bool(false) => None,
        other => Some(other),
    }
}

/// Python truthiness of a decoded JSON value.
pub fn truthy(v: &Value) -> bool {
    match v {
        Value::Null => false,
        Value::Bool(b) => *b,
        Value::Number(n) => n.as_f64().is_some_and(|x| x != 0.0),
        Value::String(s) => !s.is_empty(),
        Value::Array(a) => !a.is_empty(),
        Value::Object(o) => !o.is_empty(),
    }
}

/// Non-negative integer from a number or a string; 0 when unusable.
pub fn to_int(v: Option<&Value>) -> u64 {
    match v {
        None | Some(Value::Null) | Some(Value::Bool(_)) => 0,
        Some(Value::Number(n)) => {
            if let Some(u) = n.as_u64() {
                u
            } else if n.as_i64().is_some() {
                0
            } else {
                // `as` truncates toward zero and saturates, like max(int(x), 0).
                n.as_f64().map_or(0, |x| if x > 0.0 { x as u64 } else { 0 })
            }
        }
        Some(other) => to_int_str(&py_str(other)),
    }
}

/// Digits of the part before the first '.', 0 when there are none.
pub fn to_int_str(s: &str) -> u64 {
    let head = s.split('.').next().unwrap_or("");
    let digits: String = head.chars().filter(|c| c.is_ascii_digit()).collect();
    digits
        .parse()
        .unwrap_or(if digits.is_empty() { 0 } else { u64::MAX })
}

/// Python `str()` for the value types Claude Code sends. Arrays, objects and
/// float repr edge cases use serde_json's text (accepted drift).
pub fn py_str(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Bool(true) => "True".into(),
        Value::Bool(false) => "False".into(),
        Value::Null => "None".into(),
        other => other.to_string(),
    }
}

/// Python `float()` of a value; None when it would raise.
pub fn py_float(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => n.as_f64(),
        Value::Bool(b) => Some(if *b { 1.0 } else { 0.0 }),
        Value::String(s) => s.parse::<f64>().ok(),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn get_treats_false_as_missing() {
        assert_eq!(get(&json!({"a":{"b":false}}), &["a", "b"]), None);
        assert_eq!(get(&json!({"a":{"b":0}}), &["a", "b"]), Some(&json!(0)));
        assert_eq!(get(&json!({"a":1}), &["a", "b"]), None);
        assert_eq!(get(&json!({"a":null}), &["a"]), None);
    }

    #[test]
    fn truthy_follows_python() {
        assert!(!truthy(&json!("")));
        assert!(!truthy(&json!(0)));
        assert!(!truthy(&json!(0.0)));
        assert!(!truthy(&json!([])));
        assert!(!truthy(&json!({})));
        assert!(!truthy(&json!(null)));
        assert!(truthy(&json!("x")));
        assert!(truthy(&json!(true)));
    }

    #[test]
    fn to_int_follows_python() {
        assert_eq!(to_int(Some(&json!(42.9))), 42);
        assert_eq!(to_int(Some(&json!(-3))), 0);
        assert_eq!(to_int(Some(&json!("42.7"))), 42);
        assert_eq!(to_int(Some(&json!("-5"))), 5);
        assert_eq!(to_int(Some(&json!(true))), 0);
        assert_eq!(to_int(Some(&json!("abc"))), 0);
        assert_eq!(to_int(None), 0);
    }

    #[test]
    fn py_str_and_py_float() {
        assert_eq!(py_str(&json!(true)), "True");
        assert_eq!(py_str(&json!(3)), "3");
        assert_eq!(py_str(&json!("Opus")), "Opus");
        assert_eq!(py_float(&json!("1.5")), Some(1.5));
        assert_eq!(py_float(&json!(2)), Some(2.0));
        assert_eq!(py_float(&json!(true)), Some(1.0));
        assert!(py_float(&json!("nan")).unwrap().is_nan());
        assert_eq!(py_float(&json!("x")), None);
        assert_eq!(py_float(&json!([1])), None);
    }
}
