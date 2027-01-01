///|
/// A decoded bencoded value. Dictionary entries preserve their original order;
/// keys are arbitrary byte strings.
#derive(Eq, Debug)
pub(all) enum BValue {
  Int(Int64)
  Bytes(Bytes)
  List(Array[BValue])
  Dict(Array[(Bytes, BValue)])
}

///|
/// Returns the integer value when this is `Int`.
pub fn BValue::as_int(self : BValue) -> Int64? {
  match self {
    Int(v) => Some(v)
    _ => None
  }
}

///|
/// Returns the byte string value when this is `Bytes`.
pub fn BValue::as_bytes(self : BValue) -> Bytes? {
  match self {
    Bytes(v) => Some(v)
    _ => None
  }
}

///|
/// Returns the list value when this is `List`.
pub fn BValue::as_list(self : BValue) -> Array[BValue]? {
  match self {
    List(v) => Some(v)
    _ => None
  }
}

///|
/// Returns dictionary entries when this is `Dict`.
pub fn BValue::as_dict(self : BValue) -> Array[(Bytes, BValue)]? {
  match self {
    Dict(v) => Some(v)
    _ => None
  }
}

///|
/// Returns the text value when this is a UTF-8 string.
pub fn BValue::as_string(self : BValue) -> String? {
  match self {
    Bytes(v) => Some(@utf8.decode(v[:])) catch { _ => None }
    _ => None
  }
}

///|
/// Looks up a dictionary key using raw bytes.
pub fn dict_get(entries : Array[(Bytes, BValue)], key : BytesView) -> BValue? {
  for entry in entries {
    if entry.0[:].equal(key) {
      return Some(entry.1)
    }
  }
  None
}

///|
/// Looks up an ASCII/UTF-8 dictionary key.
pub fn dict_get_str(entries : Array[(Bytes, BValue)], key : String) -> BValue? {
  let bytes = @utf8.encode(key[:])
  dict_get(entries, bytes[:])
}

///|
/// Looks up a dictionary key and returns its string form when the value is a
/// UTF-8 byte string.
pub fn dict_get_string(
  entries : Array[(Bytes, BValue)],
  key : String,
) -> String? {
  match dict_get_str(entries, key) {
    Some(Bytes(v)) => Some(@utf8.decode(v[:])) catch { _ => None }
    _ => None
  }
}

///|
/// Looks up a dictionary key and returns its integer value when present.
pub fn dict_get_int(entries : Array[(Bytes, BValue)], key : String) -> Int64? {
  match dict_get_str(entries, key) {
    Some(Int(v)) => Some(v)
    _ => None
  }
}

///|
/// Looks up a dictionary key and returns its raw bytes value when present.
pub fn dict_get_bytes(entries : Array[(Bytes, BValue)], key : String) -> Bytes? {
  match dict_get_str(entries, key) {
    Some(Bytes(v)) => Some(v)
    _ => None
  }
}

///|
/// Looks up a dictionary key and returns its list value when present.
pub fn dict_get_list(
  entries : Array[(Bytes, BValue)],
  key : String,
) -> Array[BValue]? {
  match dict_get_str(entries, key) {
    Some(List(v)) => Some(v)
    _ => None
  }
}

///|
/// Looks up a dictionary key and returns its dictionary value when present.
pub fn dict_get_dict(
  entries : Array[(Bytes, BValue)],
  key : String,
) -> Array[(Bytes, BValue)]? {
  match dict_get_str(entries, key) {
    Some(Dict(v)) => Some(v)
    _ => None
  }
}
