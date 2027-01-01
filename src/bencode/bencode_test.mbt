///|
fn bencode_bytes_to_string(data : Bytes) -> String {
  @utf8.decode(data[:]) catch {
    _ => ""
  }
}

///|
fn bencode_test_bytes(text : String) -> Bytes {
  @utf8.encode(text[:])
}

///|
fn expect_bencode_error(f : () -> Unit raise @common.BtError) -> Bool {
  let ok = try {
    f()
    false
  } catch {
    _ => true
  }
  ok
}

///|
test "bencode decode and canonical encode" {
  let value = @bencode.decode(bencode_test_bytes("d3:bar4:spam3:fooi42ee"))
  let entries = value.as_dict().unwrap()
  assert_eq(@bencode.dict_get_string(entries, "bar"), Some("spam"))
  assert_eq(@bencode.dict_get_int(entries, "foo"), Some(42L))
  assert_eq(
    bencode_bytes_to_string(@bencode.encode(value)),
    "d3:bar4:spam3:fooi42ee",
  )
  // Nested list and negative integers.
  let nested = @bencode.decode(bencode_test_bytes("d1:al1:xi-7e1:ye1:bi0ee"))
  assert_eq(
    bencode_bytes_to_string(@bencode.encode(nested)),
    "d1:al1:xi-7e1:ye1:bi0ee",
  )
}

///|
test "bencode preserves binary bytes and exposes raw top-level values" {
  let input = b"d4:infod1:x3:\x00\x01\xffe1:ai1ee"
  let (value, raw) = @bencode.decode_with_top_level_raw(input)
  assert_eq(raw.length(), 2)
  let entries = value.as_dict().unwrap()
  assert_eq(@bencode.dict_get_dict(entries, "info").unwrap().length(), 1)
  assert_eq(raw[0].1, b"d1:x3:\x00\x01\xffe")
  assert_eq(raw[1].1, b"i1e")
}

///|
test "bencode rejects malformed input and enforces limits" {
  assert_true(
    expect_bencode_error(() => {
      ignore(@bencode.decode(bencode_test_bytes("i03e")))
    }),
  )
  assert_true(
    expect_bencode_error(() => {
      ignore(@bencode.decode(bencode_test_bytes("i-0e")))
    }),
  )
  assert_true(
    expect_bencode_error(() => ignore(@bencode.decode(bencode_test_bytes("i")))),
  )
  assert_true(
    expect_bencode_error(() => {
      ignore(@bencode.decode(bencode_test_bytes("3:ab")))
    }),
  )
  assert_true(
    expect_bencode_error(() => {
      ignore(@bencode.decode(bencode_test_bytes("i1ei2e")))
    }),
  )
  assert_true(
    expect_bencode_error(() => {
      ignore(@bencode.decode(bencode_test_bytes("d1:a1:x1:a1:ye")))
    }),
  )
  // Unsorted keys are accepted by default, rejected in strict mode.
  let unsorted = bencode_test_bytes("d1:b1:x1:a1:ye")
  ignore(@bencode.decode(unsorted))
  assert_true(
    expect_bencode_error(() => {
      ignore(
        @bencode.decode(unsorted, options=@bencode.DecodeOptions::strict()),
      )
    }),
  )
  // Depth limit.
  let deep = bencode_test_bytes("lllllllllleeeeee")
  let opts : @bencode.DecodeOptions = {
    max_depth: 3,
    max_string_length: 1024,
    max_items: 100,
    strict: false,
  }
  assert_true(
    expect_bencode_error(() => ignore(@bencode.decode(deep, options=opts))),
  )
}

///|
test "bencode accepts full Int64 range including min" {
  match @bencode.decode(bencode_test_bytes("i-9223372036854775808e")) {
    @bencode.Int(v) => assert_eq(v, -9223372036854775807L - 1L)
    _ => abort("expected integer")
  }
  match @bencode.decode(bencode_test_bytes("i9223372036854775807e")) {
    @bencode.Int(v) => assert_eq(v, 9223372036854775807L)
    _ => abort("expected integer")
  }
  assert_true(
    expect_bencode_error(() => {
      ignore(@bencode.decode(bencode_test_bytes("i9223372036854775808e")))
    }),
  )
  assert_true(
    expect_bencode_error(() => {
      ignore(@bencode.decode(bencode_test_bytes("i-9223372036854775809e")))
    }),
  )
}
