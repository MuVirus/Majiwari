// Base64 in MoonBit so no authored JavaScript is needed for wire payloads.
// Kept here because it is target-agnostic: both shells encode audio the same
// way, and the browser shell no longer carries its own copy.

///|
let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

///|
fn value_of(char : Char?) -> Int32 {
  match char {
    None => -1
    Some(c) => {
      let code = c.to_int()
      if code >= 65 && code <= 90 {
        code - 65
      } else if code >= 97 && code <= 122 {
        code - 71
      } else if code >= 48 && code <= 57 {
        code + 4
      } else if code == 43 {
        62
      } else if code == 47 {
        63
      } else {
        -1
      }
    }
  }
}

///|
pub fn base64_decode(text : String) -> Bytes {
  let bytes : Array[Byte] = []
  let mut accumulator = 0
  let mut bits = 0
  for index = 0; index < text.length(); index = index + 1 {
    let value = value_of(text.get_char(index))
    if value < 0 {
      continue
    }
    accumulator = (accumulator << 6) | value
    bits = bits + 6
    if bits >= 8 {
      bits = bits - 8
      bytes.push(((accumulator >> bits) & 0xff).to_byte())
    }
  }
  Bytes::from_array(bytes)
}

///|
pub fn base64_encode(bytes : Bytes) -> String {
  let builder = StringBuilder()
  let mut index = 0
  while index + 3 <= bytes.length() {
    let chunk = (bytes[index].to_int() << 16) |
      (bytes[index + 1].to_int() << 8) |
      bytes[index + 2].to_int()
    builder.write_char(alphabet.get_char((chunk >> 18) & 0x3f).unwrap())
    builder.write_char(alphabet.get_char((chunk >> 12) & 0x3f).unwrap())
    builder.write_char(alphabet.get_char((chunk >> 6) & 0x3f).unwrap())
    builder.write_char(alphabet.get_char(chunk & 0x3f).unwrap())
    index = index + 3
  }
  let remaining = bytes.length() - index
  if remaining == 1 {
    let chunk = bytes[index].to_int() << 16
    builder.write_char(alphabet.get_char((chunk >> 18) & 0x3f).unwrap())
    builder.write_char(alphabet.get_char((chunk >> 12) & 0x3f).unwrap())
    builder.write_char('=')
    builder.write_char('=')
  } else if remaining == 2 {
    let chunk = (bytes[index].to_int() << 16) | (bytes[index + 1].to_int() << 8)
    builder.write_char(alphabet.get_char((chunk >> 18) & 0x3f).unwrap())
    builder.write_char(alphabet.get_char((chunk >> 12) & 0x3f).unwrap())
    builder.write_char(alphabet.get_char((chunk >> 6) & 0x3f).unwrap())
    builder.write_char('=')
  }
  builder.to_string()
}
