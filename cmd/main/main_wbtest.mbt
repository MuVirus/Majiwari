///|
test "acp backend label has no fullwidth paren or agent command" {
  let label = acp_backend_label()
  assert_true(!label.contains("（"))
  assert_true(!label.contains("opencode"))
  assert_true(!label.contains("codebuddy"))
}

///|
test "default backend is acp when an agent is available" {
  assert_eq(resolve_default_backend(None, true), Ok("acp"))
}

///|
test "default backend falls back to none without an available agent" {
  assert_eq(resolve_default_backend(None, false), Ok("none"))
}

///|
test "explicit acp keeps the availability gate" {
  match resolve_default_backend(Some("acp"), false) {
    Ok(_) => fail("an explicit acp request must not degrade silently")
    Err(message) =>
      assert_true(message.contains("MAJIWARI_ACP_COMMAND was not found"))
  }
}

///|
test "explicit none is accepted without an agent" {
  assert_eq(resolve_default_backend(Some("none"), false), Ok("none"))
}

///|
test "an unknown backend id is rejected" {
  match resolve_default_backend(Some("llm"), true) {
    Ok(_) => fail("the removed llm id must be rejected")
    Err(message) =>
      assert_true(message.contains("MAJIWARI_BACKEND must be acp or none"))
  }
}

///|
test "the catalogue advertises only tool-capable models" {
  let catalog = selection_catalog(
    "qwen-audio-3.1-realtime-flash", "longanqian_v3.1",
  )
  // The precise JSON shape is locked in gateway/gateway_test.mbt; here the
  // cmd-level check is that the assembled catalogue carries the right flags.
  let health = @gateway.health_json(selections=catalog)
  assert_true(health.contains("\"supportsTools\":true"))
  assert_true(health.contains("\"supportsTools\":false"))
  // Still present as the process default, but not as a selectable option.
  assert_false(health.contains("\"id\":\"qwen-audio-3.1-realtime-flash\""))
  // A session on the tool-less process default is gated; selecting a
  // tool-capable model per session is still allowed.
  assert_false(catalog.supports_tools(""))
  assert_true(catalog.supports_tools("qwen-audio-3.1-realtime-plus"))
}

///|
test "a tool-capable default keeps the full tool instructions" {
  let catalog = selection_catalog(
    @realtime.dashscope_default_model, "longanqian_v3.1",
  )
  assert_true(catalog.supports_tools(""))
  assert_false(
    @gateway.health_json(selections=catalog).contains("\"supportsTools\":false"),
  )
}

///|
test "voice pipeline defaults to auto and rejects unknown values" {
  assert_eq(resolve_voice_pipeline(None), Ok("auto"))
  assert_eq(resolve_voice_pipeline(Some("auto")), Ok("auto"))
  assert_eq(resolve_voice_pipeline(Some("realtime")), Ok("realtime"))
  assert_eq(resolve_voice_pipeline(Some("segmented")), Ok("segmented"))
  match resolve_voice_pipeline(Some("llm")) {
    Ok(_) => fail("an unknown pipeline must be rejected")
    Err(message) =>
      assert_true(
        message.contains("VOICE_PIPELINE must be auto, realtime or segmented"),
      )
  }
}

///|
fn test_realtime_parts(
  model~ : String = "qwen-audio-3.1-realtime-plus",
) -> Array[@ports.Capability] {
  [@realtime.dashscope_model_capability(model)]
}

///|
fn test_segmented_parts(llm~ : Bool = true) -> Array[@ports.Capability] {
  let parts : Array[@ports.Capability] = [@asr.dashscope_asr_capability()]
  if llm {
    parts.push(@llm.chat_model_capability())
  }
  parts.push(@tts.dashscope_tts_capability())
  parts
}

///|
test "auto assembly picks realtime when only the realtime model is available" {
  assert_eq(
    decide_voice_pipeline(
      "auto",
      test_realtime_parts(),
      test_segmented_parts(llm=false),
    ),
    Ok("realtime"),
  )
  // The configured realtime model is still directly selectable when it is
  // tool-less; the duplex voice part itself holds the dialogue.
  assert_eq(
    decide_voice_pipeline(
      "auto",
      test_realtime_parts(model="qwen-audio-3.1-realtime-flash"),
      test_segmented_parts(llm=false),
    ),
    Ok("realtime"),
  )
}

///|
test "auto assembly prefers segmented when both assemble" {
  assert_eq(
    decide_voice_pipeline("auto", test_realtime_parts(), test_segmented_parts()),
    Ok("segmented"),
  )
}

///|
test "auto assembly picks segmented when only segmented parts exist" {
  assert_eq(
    decide_voice_pipeline("auto", [], test_segmented_parts()),
    Ok("segmented"),
  )
}

///|
test "explicit segmented requires complete asr, dialogue and tts parts" {
  assert_eq(
    decide_voice_pipeline(
      "segmented",
      test_realtime_parts(),
      test_segmented_parts(),
    ),
    Ok("segmented"),
  )
  match
    decide_voice_pipeline(
      "segmented",
      test_realtime_parts(),
      test_segmented_parts(llm=false),
    ) {
    Ok(_) => fail("segmented without an LLM part must not assemble")
    Err(message) => {
      assert_true(message.contains("VOICE_PIPELINE=segmented"))
      assert_true(message.contains("missing dialogue"))
    }
  }
}

///|
test "explicit realtime validates the realtime capability path" {
  assert_eq(
    decide_voice_pipeline(
      "realtime",
      test_realtime_parts(),
      test_segmented_parts(),
    ),
    Ok("realtime"),
  )
  match decide_voice_pipeline("realtime", [], test_segmented_parts()) {
    Ok(_) => fail("realtime without a realtime part must not assemble")
    Err(message) => {
      assert_true(message.contains("VOICE_PIPELINE=realtime"))
      assert_true(message.contains("missing audio input"))
    }
  }
}

///|
test "auto assembly reports every missing part when nothing assembles" {
  match decide_voice_pipeline("auto", [], test_segmented_parts(llm=false)) {
    Ok(_) => fail("no complete pipeline should not assemble")
    Err(message) => {
      assert_true(message.contains("voice pipeline cannot be assembled"))
      assert_true(message.contains("missing dialogue"))
      assert_true(message.contains("missing audio input"))
    }
  }
}

///|
test "segmented output planning validates voice, text and subtitles" {
  let tts = @tts.dashscope_tts_capability()
  let text = @outputs.text_output_capability()
  assert_eq(validate_segmented_outputs([tts, text]), Ok(()))
  match validate_segmented_outputs([tts]) {
    Ok(_) => fail("tts alone cannot present text or subtitles")
    Err(message) => {
      assert_true(message.contains("missing output form text"))
      assert_true(message.contains("missing output form subtitles"))
    }
  }
}

///|
test "available pipelines list every assembler-accepted path" {
  assert_eq(
    available_voice_pipelines(test_realtime_parts(), test_segmented_parts()),
    ["realtime", "segmented"],
  )
  assert_eq(
    available_voice_pipelines(
      test_realtime_parts(),
      test_segmented_parts(llm=false),
    ),
    ["realtime"],
  )
  assert_eq(available_voice_pipelines([], test_segmented_parts()), ["segmented"])
  assert_eq(available_voice_pipelines([], test_segmented_parts(llm=false)), [])
}

///|
test "session pipeline request overrides the default only when available" {
  let available = ["realtime", "segmented"]
  let realtime_error = None
  let segmented_error = None
  // An explicit client selection wins over the deployment default.
  assert_eq(
    select_session_pipeline(
      "segmented",
      "realtime",
      None,
      available,
      realtime_error,
      segmented_error,
    ),
    Ok("segmented"),
  )
  assert_eq(
    select_session_pipeline(
      "realtime",
      "segmented",
      None,
      available,
      realtime_error,
      segmented_error,
    ),
    Ok("realtime"),
  )
  // An omitted request keeps the default.
  assert_eq(
    select_session_pipeline(
      "",
      "realtime",
      None,
      available,
      realtime_error,
      segmented_error,
    ),
    Ok("realtime"),
  )
  // An unavailable explicit request is an error, never a silent fallback.
  match
    select_session_pipeline(
      "segmented",
      "realtime",
      None,
      ["realtime"],
      None,
      Some("VOICE_PIPELINE=segmented: missing dialogue"),
    ) {
    Ok(_) => fail("an unavailable pipeline must not fall back")
    Err(message) => assert_true(message.contains("missing dialogue"))
  }
  // A failed default returns the assembly error instead of an unknown name.
  match
    select_session_pipeline(
      "",
      "auto",
      Some("voice pipeline cannot be assembled: missing audio input"),
      [],
      Some("VOICE_PIPELINE=realtime: missing audio input"),
      Some("VOICE_PIPELINE=segmented: missing dialogue"),
    ) {
    Ok(_) => fail("a failed default must not open a pipeline")
    Err(message) =>
      assert_true(message.contains("voice pipeline cannot be assembled"))
  }
}

///|
test "llm config falls back to OPENROUTER keys per key" {
  let loaded = @config.LoadedConfig::{
    root: "",
    files: [],
    values: Map([
      ("OPENROUTER_BASE_URL", "https://openrouter.ai/api/v1"),
      ("OPENROUTER_MODEL", "or-model"),
      ("OPENROUTER_API_KEY", "or-key"),
    ]),
  }
  let (base_url, model, api_key) = resolve_llm_config(loaded)
  assert_eq(base_url, "https://openrouter.ai/api/v1")
  assert_eq(model, "or-model")
  assert_eq(api_key, "or-key")
  let mixed = @config.LoadedConfig::{
    root: "",
    files: [],
    values: Map([
      ("LLM_BASE_URL", "https://llm.example/v1"),
      ("OPENROUTER_BASE_URL", "https://openrouter.ai/api/v1"),
      ("OPENROUTER_MODEL", "or-model"),
      ("OPENROUTER_API_KEY", "or-key"),
    ]),
  }
  let (base_url, model, api_key) = resolve_llm_config(mixed)
  assert_eq(base_url, "https://llm.example/v1")
  assert_eq(model, "or-model")
  assert_eq(api_key, "or-key")
}

///|
test "selection catalog publishes the resolved voice pipeline" {
  let segmented = selection_catalog(
    "qwen-audio-3.1-realtime-plus",
    "longanqian_v3.1",
    pipeline_supports_tools=true,
    voice_pipeline="segmented",
    voice_pipelines=["realtime", "segmented"],
  )
  let health = @gateway.health_json(selections=segmented)
  assert_true(health.contains("\"voicePipeline\":\"segmented\""))
  assert_true(
    health.contains("\"voicePipelines\":[\"realtime\",\"segmented\"]"),
  )
  let realtime = selection_catalog(
    "qwen-audio-3.1-realtime-plus",
    "longanqian_v3.1",
    voice_pipeline="realtime",
  )
  assert_true(
    @gateway.health_json(selections=realtime).contains(
      "\"voicePipeline\":\"realtime\"",
    ),
  )
}

///|
test "segmented pipeline selection always supports tools" {
  let catalog = selection_catalog(
    "qwen-audio-3.1-realtime-flash",
    "longanqian_v3.1",
    pipeline_supports_tools=true,
  )
  assert_true(catalog.supports_tools(""))
  assert_true(catalog.supports_tools("qwen-audio-3.1-realtime-flash"))
  assert_true(catalog.supports_tools("unknown-model"))
  assert_true(
    @gateway.health_json(selections=catalog).contains("\"supportsTools\":true"),
  )
  // Per-session pipeline gates tools independent of the deployment default:
  // segmented always supports them, while an explicit realtime selection
  // follows the selected realtime model.
  assert_true(
    catalog.supports_tools_for("qwen-audio-3.1-realtime-flash", "segmented"),
  )
  assert_false(
    catalog.supports_tools_for("qwen-audio-3.1-realtime-flash", "realtime"),
  )
  assert_true(
    catalog.supports_tools_for("qwen-audio-3.1-realtime-plus", "realtime"),
  )
}

///|
test "llm_tools_from_json converts gateway tool definitions" {
  let tools = Some(
    Json::array([
      Json::object({
        "type": Json::string("function"),
        "function": Json::object({
          "name": Json::string("delegate_goal"),
          "description": Json::string("delegate a goal"),
          "parameters": Json::object({
            "type": Json::string("object"),
            "required": Json::array([Json::string("goal")]),
          }),
        }),
      }),
      Json::object({ "type": Json::string("function") }),
    ]),
  )
  let converted = llm_tools_from_json(tools)
  assert_eq(converted.length(), 1)
  assert_eq(converted[0].name, "delegate_goal")
  assert_eq(converted[0].description, "delegate a goal")
  assert_true(converted[0].parameters.contains("\"object\""))
  assert_true(converted[0].parameters.contains("\"goal\""))
  assert_eq(llm_tools_from_json(None).length(), 0)
}

///|
test "parse_model_list trims, drops empties and dedups" {
  let models = parse_model_list(" qwen-tts , ,qwen-tts,cosyvoice-v2 ")
  assert_eq(models.length(), 2)
  assert_eq(models[0], "qwen-tts")
  assert_eq(models[1], "cosyvoice-v2")
  assert_eq(parse_model_list("").length(), 0)
  assert_eq(parse_model_list(" , ").length(), 0)
}

///|
test "the catalogue merges http tts models into the tts suggestions" {
  let catalog = selection_catalog(
    "qwen-audio-3.1-realtime-flash",
    "longanqian_v3.1",
    tts_model="qwen3-tts-flash-realtime",
    tts_voice="Cherry",
    extra_tts_models=["qwen-tts", "qwen3-tts-flash-realtime"],
  )
  let health = @gateway.health_json(selections=catalog)
  assert_true(
    health.contains("\"ttsModels\":[\"qwen3-tts-flash-realtime\",\"qwen-tts\"]"),
  )
}

///|
test "the catalogue lists http tts models even without a realtime tts default" {
  let catalog = selection_catalog(
    "qwen-audio-3.1-realtime-flash",
    "longanqian_v3.1",
    extra_tts_models=["qwen-tts"],
  )
  let health = @gateway.health_json(selections=catalog)
  assert_true(health.contains("\"ttsModels\":[\"qwen-tts\"]"))
}
