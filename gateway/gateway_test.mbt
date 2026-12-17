///|
test "health payload reports the active voice pipeline" {
  let segmented = @gateway.SelectionCatalog::new(
    realtime_models=[],
    acp_models=[],
    voice_pipeline="segmented",
    voice_pipelines=["realtime", "segmented"],
  )
  match @json.parse(@gateway.health_json(selections=segmented)) {
    Json::Object(fields) => {
      assert_eq(fields.get("voicePipeline"), Some(Json::string("segmented")))
      assert_eq(
        fields.get("voicePipelines"),
        Some(Json::array([Json::string("realtime"), Json::string("segmented")])),
      )
      // Incremental field: the existing fields stay unchanged.
      assert_eq(
        fields.get("protocolVersion"),
        Some(Json::string(@protocol.protocol_version)),
      )
      assert_eq(fields.get("status"), Some(Json::string("ok")))
    }
    _ => panic()
  }
  let realtime = @gateway.SelectionCatalog::new(
    realtime_models=[],
    acp_models=[],
    voice_pipeline="realtime",
  )
  match @json.parse(@gateway.health_json(selections=realtime)) {
    Json::Object(fields) =>
      assert_eq(fields.get("voicePipeline"), Some(Json::string("realtime")))
    _ => panic()
  }
  // Catalogues that predate the field stay empty rather than inventing a
  // pipeline; clients treat empty/unknown values as no information.
  let legacy = @gateway.SelectionCatalog::new(realtime_models=[], acp_models=[])
  match @json.parse(@gateway.health_json(selections=legacy)) {
    Json::Object(fields) => {
      assert_eq(fields.get("voicePipeline"), Some(Json::string("")))
      assert_eq(fields.get("voicePipelines"), Some(Json::array([])))
    }
    _ => panic()
  }
}

///|
test "selection catalog resolves and validates the session pipeline" {
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[],
    acp_models=[],
    voice_pipeline="realtime",
    voice_pipelines=["realtime", "segmented"],
  )
  assert_eq(catalog.resolve_pipeline(""), Ok("realtime"))
  assert_eq(catalog.resolve_pipeline("segmented"), Ok("segmented"))
  match catalog.resolve_pipeline("ghost") {
    Ok(_) => fail("an unknown pipeline must be rejected")
    Err(message) => assert_true(message.contains("GET /api/health"))
  }
  // An older/empty catalogue passes requests through to the provider factory.
  let legacy = @gateway.SelectionCatalog::disabled()
  assert_eq(legacy.resolve_pipeline("segmented"), Ok("segmented"))
  assert_eq(legacy.resolve_pipeline(""), Ok(""))
}

///|
test "per-session pipeline select controls tool support" {
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen-audio-3.1-realtime-plus",
        voices: ["longanqian_v3.1"],
        supports_tools: true,
      },
    ],
    acp_models=[],
    default_model="qwen-audio-3.1-realtime-flash",
    default_voice="longanqian_v3.1",
    default_supports_tools=false,
    pipeline_supports_tools=false,
    voice_pipeline="realtime",
    voice_pipelines=["realtime", "segmented"],
  )
  // Default realtime model is tool-less.
  assert_false(catalog.supports_tools_for("", "realtime"))
  assert_false(
    catalog.supports_tools_for("qwen-audio-3.1-realtime-flash", "realtime"),
  )
  assert_true(
    catalog.supports_tools_for("qwen-audio-3.1-realtime-plus", "realtime"),
  )
  // Segmented always supports tools regardless of the realtime model id.
  assert_true(catalog.supports_tools_for("", "segmented"))
  assert_true(
    catalog.supports_tools_for("qwen-audio-3.1-realtime-flash", "segmented"),
  )
  // Legacy empty pipeline keeps the old deployment flag behavior.
  assert_false(catalog.supports_tools_for("", ""))
  let legacy_segmented = @gateway.SelectionCatalog::new(
    realtime_models=[],
    acp_models=[],
    pipeline_supports_tools=true,
  )
  assert_true(legacy_segmented.supports_tools_for("", ""))
}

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
      {
        id: "qwen-audio-3.1-realtime-plus",
        voices: ["longanqian_v3.1"],
        supports_tools: true,
      },
      {
        id: "qwen3.5-omni-flash-realtime",
        voices: ["Ethan"],
        supports_tools: true,
      },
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
        "[{\"id\":\"qwen-audio-3.1-realtime-plus\",\"voices\":[\"longanqian_v3.1\"],\"supportsTools\":true},{\"id\":\"qwen3.5-omni-flash-realtime\",\"voices\":[\"Ethan\"],\"supportsTools\":true}]",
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
    realtime_models=[
      {
        id: "qwen3.5-omni-flash-realtime",
        voices: ["Ethan"],
        supports_tools: true,
      },
    ],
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
        "{\"model\":\"qwen-audio-3.1-realtime-plus\",\"voice\":\"longanqian_v3.1\",\"supportsTools\":true}",
      ),
    ),
  )
  // Defaults differ from the first advertised entry: clients must not guess.
  assert_eq(
    map.get("realtimeModels"),
    Some(
      @json.parse(
        "[{\"id\":\"qwen3.5-omni-flash-realtime\",\"voices\":[\"Ethan\"],\"supportsTools\":true}]",
      ),
    ),
  )
}

///|
test "selection catalog validates model and voice" {
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen3.5-omni-flash-realtime",
        voices: ["Ethan"],
        supports_tools: true,
      },
    ],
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
test "health payload advertises segmented suggestions and defaults" {
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[],
    acp_models=[],
    asr_models=["qwen3-asr-flash-realtime"],
    tts_models=["qwen3-tts-flash-realtime"],
    tts_voices=["Cherry"],
    default_asr_model="qwen3-asr-flash-realtime",
    default_tts_model="qwen3-tts-flash-realtime",
    default_tts_voice="Cherry",
  )
  match @json.parse(@gateway.health_json(selections=catalog)) {
    Json::Object(fields) => {
      assert_eq(
        fields.get("asrModels"),
        Some(@json.parse("[\"qwen3-asr-flash-realtime\"]")),
      )
      assert_eq(
        fields.get("ttsModels"),
        Some(@json.parse("[\"qwen3-tts-flash-realtime\"]")),
      )
      assert_eq(fields.get("ttsVoices"), Some(@json.parse("[\"Cherry\"]")))
      assert_eq(
        fields.get("segmentedDefault"),
        Some(
          @json.parse(
            "{\"asrModel\":\"qwen3-asr-flash-realtime\",\"ttsModel\":\"qwen3-tts-flash-realtime\",\"ttsVoice\":\"Cherry\"}",
          ),
        ),
      )
    }
    _ => panic()
  }
}

///|
test "selection catalog validates segmented selections by charset" {
  let catalog = @gateway.SelectionCatalog::disabled()
  assert_eq(catalog.resolve_segmented("", "", ""), Ok(("", "", "")))
  assert_eq(
    catalog.resolve_segmented(
      "qwen3-asr-flash-realtime", "qwen3-tts-flash-realtime", "Cherry",
    ),
    Ok(("qwen3-asr-flash-realtime", "qwen3-tts-flash-realtime", "Cherry")),
  )
  // Suggestions are not a whitelist: an unlisted id passes through and the
  // provider reports an unknown id as a provider failure.
  assert_eq(
    catalog.resolve_segmented("future-asr-id", "future-tts-id", "future-voice"),
    Ok(("future-asr-id", "future-tts-id", "future-voice")),
  )
  match catalog.resolve_segmented("bad model!", "", "") {
    Ok(_) => fail("an unsafe asrModel must be rejected")
    Err(message) => assert_true(message.contains("asrModel"))
  }
  match catalog.resolve_segmented("", "", "Cherry; rm -rf /") {
    Ok(_) => fail("an unsafe ttsVoice must be rejected")
    Err(message) => assert_true(message.contains("ttsVoice"))
  }
}

///|
test "capability negotiation keeps only the intersection" {
  let negotiated = @gateway.negotiate_capabilities([
    @protocol.capability_audio_in, "future.capability",
  ])
  assert_eq(negotiated, [@protocol.capability_audio_in])
}

///|
test "capability negotiation drops task capabilities for tool-less models" {
  let client = [
    @protocol.capability_audio_in, @protocol.capability_task, @protocol.capability_task_graph,
    @protocol.capability_plan_graph, @protocol.capability_permission, @protocol.capability_model_select,
    "future.capability",
  ]
  assert_eq(@gateway.negotiate_capabilities(client, tools=false), [
    @protocol.capability_audio_in, @protocol.capability_model_select,
  ])
  // Tool-capable sessions keep the old behavior exactly.
  assert_eq(@gateway.negotiate_capabilities(client, tools=true), [
    @protocol.capability_audio_in, @protocol.capability_task, @protocol.capability_task_graph,
    @protocol.capability_plan_graph, @protocol.capability_permission, @protocol.capability_model_select,
  ])
}

///|
test "health marks a tool-less process default explicitly" {
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen-audio-3.1-realtime-plus",
        voices: ["longanqian_v3.1"],
        supports_tools: true,
      },
    ],
    acp_models=[],
    default_model="qwen-audio-3.1-realtime-flash",
    default_voice="longanqian_v3.1",
    default_supports_tools=false,
  )
  assert_false(catalog.supports_tools(""))
  assert_true(catalog.supports_tools("qwen-audio-3.1-realtime-plus"))
  match @json.parse(@gateway.health_json(selections=catalog)) {
    Json::Object(fields) =>
      match fields.get("realtimeDefault") {
        Some(Json::Object(defaults)) => {
          assert_eq(
            defaults.get("model"),
            Some(Json::string("qwen-audio-3.1-realtime-flash")),
          )
          assert_eq(defaults.get("supportsTools"), Some(Json::boolean(false)))
        }
        _ => panic()
      }
    _ => panic()
  }
}

///|
test "an empty model id follows the process default tool flag" {
  let tool_less = @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen-audio-3.1-realtime-plus",
        voices: ["longanqian_v3.1"],
        supports_tools: true,
      },
    ],
    acp_models=[],
    default_supports_tools=false,
  )
  // No default model id plus an explicit tool-less flag: the empty id must
  // stay gated, matching resolve_model_profile("").
  assert_false(tool_less.supports_tools(""))
  // A tool-capable process default keeps the legacy behavior.
  let with_tools = @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen-audio-3.1-realtime-plus",
        voices: ["longanqian_v3.1"],
        supports_tools: true,
      },
    ],
    acp_models=[],
  )
  assert_true(with_tools.supports_tools(""))
  // Omitting the flag keeps the old default, and unknown models stay gated.
  assert_true(with_tools.supports_tools("qwen-audio-3.1-realtime-plus"))
  assert_false(with_tools.supports_tools("unknown-model"))
}

///|
test "health payload defaults realtimeDefault.supportsTools to true" {
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen-audio-3.1-realtime-plus",
        voices: ["longanqian_v3.1"],
        supports_tools: true,
      },
    ],
    acp_models=[],
  )
  match @json.parse(@gateway.health_json(selections=catalog)) {
    Json::Object(fields) =>
      match fields.get("realtimeDefault") {
        Some(Json::Object(defaults)) =>
          assert_eq(defaults.get("supportsTools"), Some(Json::boolean(true)))
        _ => panic()
      }
    _ => panic()
  }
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

///|
/// The selection payload publishes the deployment default agent model so a
/// shell can preselect it instead of guessing from the first entry.
test "payload publishes the default agent model" {
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[],
    acp_models=["opencode/free"],
    default_acp_model="opencode/free",
  )
  let payload = catalog.payload().stringify()
  assert_true(payload.contains("\"acpModelDefault\":\"opencode/free\""))
}
