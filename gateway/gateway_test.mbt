///|
test "health payload advertises the protocol version" {
  let parsed = @json.parse(@gateway.health_json())
  let map = match parsed {
    Json::Object(map) => map
    _ => panic()
  }
  assert_eq(
    map.get("protocolVersion"),
    Some(Json::string(@protocol.protocol_version)),
  )
  assert_eq(map.get("status"), Some(Json::string("ok")))
}

///|
test "health payload lists every capability" {
  let parsed = @json.parse(@gateway.health_json())
  let capabilities = match parsed {
    Json::Object(map) =>
      match map.get("capabilities") {
        Some(Json::Array(items)) => items
        _ => panic()
      }
    _ => panic()
  }
  assert_eq(capabilities.length(), @protocol.all_capabilities().length())
  for capability in @protocol.all_capabilities() {
    assert_true(capabilities.contains(Json::string(capability)))
  }
}

///|
test "health payload reports session usage" {
  let limiter = @gateway.SessionLimiter::new(3)
  assert_true(limiter.try_acquire())
  let parsed = @json.parse(@gateway.health_json(limiter~))
  let map = match parsed {
    Json::Object(map) => map
    _ => panic()
  }
  assert_eq(map.get("sessions"), Some(Json::number(1.0)))
  assert_eq(map.get("maxSessions"), Some(Json::number(3.0)))
}

///|
test "health payload advertises model selections without config" {
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[
      { id: "qwen-audio-3.1-realtime-plus", voices: ["longanqian_v3.1"], },
      { id: "qwen3.5-omni-flash-realtime", voices: ["Ethan"], },
    ],
    acp_models=["opencode/deepseek-v4.1-flash-free"],
  )
  let parsed = @json.parse(@gateway.health_json(selections=catalog))
  let map = match parsed {
    Json::Object(map) => map
    _ => panic()
  }
  assert_eq(
    map.get("realtimeModels"),
    Some(
      @json.parse(
        "[{\"id\":\"qwen-audio-3.1-realtime-plus\",\"voices\":[\"longanqian_v3.1\"]},{\"id\":\"qwen3.5-omni-flash-realtime\",\"voices\":[\"Ethan\"]}]",
      ),
    ),
  )
  assert_eq(
    map.get("acpModels"),
    Some(@json.parse("[\"opencode/deepseek-v4.1-flash-free\"]")),
  )
  assert_false(@gateway.health_json(selections=catalog).contains("api_key"))
}

///|
test "health payload publishes the configured default model and voice" {
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[{ id: "qwen3.5-omni-flash-realtime", voices: ["Ethan"], }],
    acp_models=[],
    default_model="qwen-audio-3.1-realtime-plus",
    default_voice="longanqian_v3.1",
  )
  let parsed = @json.parse(@gateway.health_json(selections=catalog))
  let map = match parsed {
    Json::Object(map) => map
    _ => panic()
  }
  assert_eq(
    map.get("realtimeDefault"),
    Some(
      @json.parse(
        "{\"model\":\"qwen-audio-3.1-realtime-plus\",\"voice\":\"longanqian_v3.1\"}",
      ),
    ),
  )
  // Defaults differ from the first advertised entry: clients must not guess.
  assert_eq(
    map.get("realtimeModels"),
    Some(
      @json.parse(
        "[{\"id\":\"qwen3.5-omni-flash-realtime\",\"voices\":[\"Ethan\"]}]",
      ),
    ),
  )
}

///|
test "selection catalog validates model and voice" {
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[{ id: "qwen3.5-omni-flash-realtime", voices: ["Ethan"], }],
    acp_models=[],
  )
  assert_eq(catalog.resolve("", ""), Ok(("", "")))
  assert_eq(
    catalog.resolve("qwen3.5-omni-flash-realtime", "Ethan"),
    Ok(("qwen3.5-omni-flash-realtime", "Ethan")),
  )
  assert_true(catalog.resolve("ghost-model", "") is Err(_))
  assert_true(
    catalog.resolve("qwen3.5-omni-flash-realtime", "longanqian_v3.1") is Err(_),
  )
  assert_true(catalog.resolve("", "Ethan") is Err(_))
}

///|
test "selection catalog without entries passes overrides through" {
  let catalog = @gateway.SelectionCatalog::disabled()
  assert_eq(
    catalog.resolve("any-model", "any-voice"),
    Ok(("any-model", "any-voice")),
  )
}

///|
test "capability negotiation keeps only the intersection" {
  let negotiated = @gateway.negotiate_capabilities([
    @protocol.capability_audio_in, "future.capability",
  ])
  assert_eq(negotiated, [@protocol.capability_audio_in])
}

///|
test "capability negotiation preserves server order" {
  let negotiated = @gateway.negotiate_capabilities([
    @protocol.capability_interrupt, @protocol.capability_audio_out, @protocol.capability_audio_in,
  ])
  assert_eq(negotiated, [
    @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_interrupt,
  ])
}

///|
test "unknown client capabilities are dropped, not fatal" {
  let negotiated = @gateway.negotiate_capabilities(["nope"])
  assert_eq(negotiated, [])
}
