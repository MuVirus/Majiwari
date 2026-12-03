///|
fn omitted_annotations() -> @protocol.ProtocolNullable[@protocol.Annotations] {
  Omitted
}

///|
fn omitted_json() -> @protocol.ProtocolNullable[Json] {
  Omitted
}

///|
test "all five content block variants round trip" {
  let text : @protocol.ContentBlock = Text({
    annotations: omitted_annotations(),
    text: "hello",
    meta: omitted_json(),
  })
  let image : @protocol.ContentBlock = Image({
    annotations: omitted_annotations(),
    data: "aGVsbG8=",
    mime_type: "image/png",
    uri: Value("https://example.test/image.png"),
    meta: omitted_json(),
  })
  let audio : @protocol.ContentBlock = Audio({
    annotations: omitted_annotations(),
    data: "aGVsbG8=",
    mime_type: "audio/wav",
    meta: omitted_json(),
  })
  let link : @protocol.ContentBlock = ResourceLink({
    annotations: omitted_annotations(),
    description: Value("a document"),
    mime_type: Value("text/plain"),
    name: "readme",
    size: Value(7L),
    title: Value("README"),
    uri: "file:///tmp/readme",
    meta: omitted_json(),
  })
  let resource : @protocol.ContentBlock = Resource({
    annotations: omitted_annotations(),
    resource: Text({
      mime_type: Value("text/plain"),
      text: "embedded",
      uri: "file:///tmp/embedded",
      meta: omitted_json(),
    }),
    meta: omitted_json(),
  })
  let blocks : Array[@protocol.ContentBlock] = [
    text, image, audio, link, resource,
  ]
  for block in blocks {
    let encoded = @protocol.content_block_to_json(block)
    assert_eq(@protocol.content_block_from_json(encoded), block)
  }
}

///|
test "content wrappers preserve omitted and explicit null fields" {
  let block : @protocol.ContentBlock = Text({
    annotations: Null,
    text: "nullable",
    meta: Null,
  })
  let chunk : @protocol.ContentChunk = {
    content: block,
    message_id: Null,
    meta: Null,
  }
  let decoded_block = @protocol.content_block_from_json(
    @protocol.content_block_to_json(block),
  )
  let decoded_chunk = @protocol.content_chunk_from_json(
    @protocol.content_chunk_to_json(chunk),
  )
  assert_eq(decoded_block, block)
  assert_eq(decoded_chunk, chunk)
  let wrapper : @protocol.Content = { content: block, meta: Null, }
  assert_eq(
    @protocol.content_from_json(@protocol.content_to_json(wrapper)),
    wrapper,
  )
}

///|
test "content chunks ignore unknown extension fields" {
  let chunk = @protocol.content_chunk_from_json(
    @protocol.protocol_parse_json(
      "{\"content\":{\"type\":\"text\",\"text\":\"ok\"},\"messageId\":\"m\",\"future\":{\"nested\":true}}",
    ),
  )
  assert_eq(chunk.message_id, Value("m"))
  match chunk.content {
    Text({ text, .. }) => assert_eq(text, "ok")
    _ => fail("expected a text chunk")
  }
}

///|
test "annotations round trip roles priority and metadata" {
  let annotations : @protocol.Annotations = {
    audience: Value([User, Assistant]),
    last_modified: Value("2026-08-11T00:00:00Z"),
    priority: Value(0.75),
    meta: Value({ "trace": Json::string("kept") }),
  }
  assert_eq(
    @protocol.annotations_from_json(@protocol.annotations_to_json(annotations)),
    annotations,
  )
}

///|
test "content codecs reject malformed discriminators and fields" {
  try
    @protocol.content_block_from_json(
      @protocol.protocol_parse_json("{\"type\":\"video\"}"),
    )
  catch {
    InvalidDiscriminator(path="content.type", value="video") => ()
    _ => fail("expected unknown content discriminator")
  } noraise {
    _ => fail("expected content decoding to fail")
  }
  try
    @protocol.content_block_from_json(
      @protocol.protocol_parse_json("{\"type\":\"text\",\"text\":3}"),
    )
  catch {
    ExpectedString(path="content.text") => ()
    _ => fail("expected text type error")
  } noraise {
    _ => fail("expected text decoding to fail")
  }
  try
    @protocol.content_block_from_json(
      @protocol.protocol_parse_json("{\"type\":\"text\"}"),
    )
  catch {
    MissingField(path="content.text") => ()
    _ => fail("expected missing text error")
  } noraise {
    _ => fail("expected text decoding to fail")
  }
  try
    @protocol.content_block_from_json(
      @protocol.protocol_parse_json(
        "{\"type\":\"text\",\"text\":\"ok\",\"extra\":true}",
      ),
    )
  catch {
    UnknownField(path="content.extra") => ()
    _ => fail("expected unknown field error")
  } noraise {
    _ => fail("expected text decoding to fail")
  }
}

///|
test "media and blob payloads validate base64 without fallback" {
  let bad_image : @protocol.ContentBlock = Image({
    annotations: omitted_annotations(),
    data: "%%%",
    mime_type: "image/png",
    uri: Omitted,
    meta: omitted_json(),
  })
  try @protocol.content_block_to_json(bad_image) catch {
    InvalidBase64(path="data") => ()
    _ => fail("expected image base64 validation")
  } noraise {
    _ => fail("expected image encoding to fail")
  }
  try
    @protocol.content_block_from_json(
      @protocol.protocol_parse_json(
        "{\"type\":\"audio\",\"data\":\"%%%\",\"mimeType\":\"audio/wav\"}",
      ),
    )
  catch {
    InvalidBase64(path="content.data") => ()
    _ => fail("expected audio base64 validation")
  } noraise {
    _ => fail("expected audio decoding to fail")
  }
  try
    @protocol.embedded_resource_resource_from_json(
      @protocol.protocol_parse_json(
        "{\"text\":\"text\",\"blob\":\"aA==\",\"uri\":\"file:///x\"}",
      ),
    )
  catch {
    InvalidField(path="resource", reason=_) => ()
    _ => fail("expected ambiguous resource payload")
  } noraise {
    _ => fail("expected resource decoding to fail")
  }
}

///|
test "embedded blob resources validate payload shape and base64" {
  let blob : @protocol.BlobResourceContents = {
    blob: "aGVsbG8=",
    mime_type: Value("application/octet-stream"),
    uri: "file:///tmp/blob",
    meta: omitted_json(),
  }
  assert_eq(
    @protocol.blob_resource_contents_from_json(
      @protocol.blob_resource_contents_to_json(blob),
    ),
    blob,
  )

  try
    @protocol.blob_resource_contents_from_json(
      @protocol.protocol_parse_json("{\"blob\":\"%%%\",\"uri\":\"file:///x\"}"),
    )
  catch {
    InvalidBase64(path="resource.blob") => ()
    _ => fail("expected direct blob base64 validation")
  } noraise {
    _ => fail("expected direct blob decoding to fail")
  }

  let bad_blob : @protocol.BlobResourceContents = {
    blob: "%%%",
    mime_type: Omitted,
    uri: "file:///x",
    meta: omitted_json(),
  }
  try @protocol.blob_resource_contents_to_json(bad_blob) catch {
    InvalidBase64(path="blob") => ()
    _ => fail("expected blob encoding base64 validation")
  } noraise {
    _ => fail("expected blob encoding to fail")
  }

  try
    @protocol.content_block_from_json(
      @protocol.protocol_parse_json(
        "{\"type\":\"resource\",\"resource\":{\"blob\":\"%%%\",\"uri\":\"file:///x\"}}",
      ),
    )
  catch {
    InvalidBase64(path="content.resource.blob") => ()
    _ => fail("expected nested blob base64 validation")
  } noraise {
    _ => fail("expected nested blob decoding to fail")
  }

  try
    @protocol.blob_resource_contents_from_json(
      @protocol.protocol_parse_json("{\"blob\":\"aA==\"}"),
    )
  catch {
    MissingField(path="resource.uri") => ()
    _ => fail("expected blob uri requirement")
  } noraise {
    _ => fail("expected blob without uri to fail")
  }

  try
    @protocol.embedded_resource_resource_from_json(
      @protocol.protocol_parse_json("{\"uri\":\"file:///x\"}"),
    )
  catch {
    InvalidField(
      path="resource",
      reason="resource payload must contain text or blob",
    ) => ()
    _ => fail("expected embedded resource payload requirement")
  } noraise {
    _ => fail("expected embedded resource without payload to fail")
  }
}

///|
test "resource link size preserves exact signed int64 boundaries" {
  let max = @protocol.resource_link_from_json(
    @protocol.protocol_parse_json(
      "{\"name\":\"max\",\"uri\":\"file:///max\",\"size\":9223372036854775807}",
    ),
  )
  let min = @protocol.resource_link_from_json(
    @protocol.protocol_parse_json(
      "{\"name\":\"min\",\"uri\":\"file:///min\",\"size\":-9223372036854775808}",
    ),
  )
  assert_eq(max.size, Value(9223372036854775807L))
  assert_eq(min.size, Value(-9223372036854775808L))
  assert_eq(
    @protocol.resource_link_from_json(@protocol.resource_link_to_json(max)),
    max,
  )
  assert_eq(
    @protocol.resource_link_from_json(@protocol.resource_link_to_json(min)),
    min,
  )
}

///|
test "resource link size preserves values above the binary-safe range" {
  let large = @protocol.resource_link_from_json(
    @protocol.protocol_parse_json(
      "{\"name\":\"large\",\"uri\":\"file:///large\",\"size\":9007199254740993}",
    ),
  )
  assert_eq(large.size, Value(9007199254740993L))
  assert_eq(
    @protocol.resource_link_from_json(@protocol.resource_link_to_json(large)),
    large,
  )

  // The core JSON parser may return a rounded, repr-less Double for this
  // decimal form.  The protocol must reject it rather than fabricate an
  // Int64 from the rounded value.
  try
    @protocol.resource_link_from_json(
      @protocol.protocol_parse_json(
        "{\"name\":\"rounded\",\"uri\":\"file:///rounded\",\"size\":9007199254740993.0}",
      ),
    )
  catch {
    InvalidField(path="resource_link.size", reason=_) => ()
    _ => fail("expected imprecise repr-less integer to fail")
  } noraise {
    _ => fail("expected imprecise repr-less integer to fail")
  }
}

///|
test "resource link size accepts integral exponents and rejects invalid int64 values" {
  let positive_exponent = @protocol.resource_link_from_json(
    @protocol.protocol_parse_json(
      "{\"name\":\"positive\",\"uri\":\"file:///positive\",\"size\":1e+3}",
    ),
  )
  let negative_exponent = @protocol.resource_link_from_json(
    @protocol.protocol_parse_json(
      "{\"name\":\"negative\",\"uri\":\"file:///negative\",\"size\":1000e-3}",
    ),
  )
  assert_eq(positive_exponent.size, Value(1000L))
  assert_eq(negative_exponent.size, Value(1L))

  for
    source in [
      "{\"name\":\"fraction\",\"uri\":\"file:///fraction\",\"size\":1.5}", "{\"name\":\"fraction-exponent\",\"uri\":\"file:///fraction-exponent\",\"size\":1e-3}",
      "{\"name\":\"positive-overflow\",\"uri\":\"file:///positive-overflow\",\"size\":9223372036854775808}",
      "{\"name\":\"negative-overflow\",\"uri\":\"file:///negative-overflow\",\"size\":-9223372036854775809}",
    ] {
    try
      @protocol.resource_link_from_json(@protocol.protocol_parse_json(source))
    catch {
      InvalidField(path="resource_link.size", reason=_) => ()
      _ => fail("expected invalid signed int64 size")
    } noraise {
      _ => fail("expected invalid signed int64 size to fail")
    }
  }
}
