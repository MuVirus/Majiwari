// Outbound envelopes must keep the wire shape the gateway expects.

///|
test "hello sends the current protocol version and backend" {
  let wire = @client.encode_hello(
    request_id="c-1",
    capabilities=[],
    backend="acp",
    workspace="/work",
    agent=None,
  ).stringify()
  assert_true(wire.contains("\"type\":\"session.hello\""))
  assert_true(
    wire.contains("\"protocolVersion\":\"" + @protocol.protocol_version + "\""),
  )
  assert_true(wire.contains("\"backend\":\"acp\""))
  assert_true(wire.contains("\"workspace\":\"/work\""))
}

///|
test "the client core declares the plan graph capability" {
  assert_true(
    @client.base_capabilities().contains(@protocol.capability_plan_graph),
  )
}

///|
test "hello omits agent when the gateway does not advertise it" {
  let wire = @client.encode_hello(
    request_id="c-1",
    capabilities=[],
    backend="acp",
    workspace="",
    agent=None,
  ).stringify()
  assert_false(wire.contains("\"agent\""))
}

///|
test "hello includes the selected agent when supported" {
  let wire = @client.encode_hello(
    request_id="c-1",
    capabilities=[],
    backend="acp",
    workspace="",
    agent=Some("codebuddy"),
  ).stringify()
  assert_true(wire.contains("\"agent\":\"codebuddy\""))
}

///|
test "hello includes model selections only when the capability is present" {
  let capabilities = [@protocol.capability_model_select]
  let wire = @client.encode_hello(
    request_id="c-2",
    capabilities~,
    backend="acp",
    workspace="",
    agent=None,
    realtime_model=Some("qwen3.5-omni-flash-realtime"),
    realtime_voice=Some("Ethan"),
    acp_model=Some("opencode/deepseek-v4.1-flash-free"),
  ).stringify()
  assert_true(
    wire.contains("\"realtimeModel\":\"qwen3.5-omni-flash-realtime\""),
  )
  assert_true(wire.contains("\"realtimeVoice\":\"Ethan\""))
  assert_true(
    wire.contains("\"acpModel\":\"opencode/deepseek-v4.1-flash-free\""),
  )
}

///|
test "hello drops model selections when the capability is absent" {
  let wire = @client.encode_hello(
    request_id="c-2",
    capabilities=[],
    backend="acp",
    workspace="",
    agent=None,
    realtime_model=Some("qwen3.5-omni-flash-realtime"),
    realtime_voice=Some("Ethan"),
    acp_model=Some("opencode/deepseek-v4.1-flash-free"),
  ).stringify()
  assert_false(wire.contains("realtimeModel"))
  assert_false(wire.contains("realtimeVoice"))
  assert_false(wire.contains("acpModel"))
}

///|
test "hello includes the pipeline selection only with the capability" {
  let supported = [@protocol.capability_pipeline_select]
  let wire = @client.encode_hello(
    request_id="c-3",
    capabilities=supported,
    backend="acp",
    workspace="",
    agent=None,
    voice_pipeline=Some("segmented"),
  ).stringify()
  assert_true(wire.contains("\"voicePipeline\":\"segmented\""))
  let unsupported = @client.encode_hello(
    request_id="c-3",
    capabilities=[],
    backend="acp",
    workspace="",
    agent=None,
    voice_pipeline=Some("segmented"),
  ).stringify()
  assert_false(unsupported.contains("voicePipeline"))
  let omitted = @client.encode_hello(
    request_id="c-3",
    capabilities=supported,
    backend="acp",
    workspace="",
    agent=None,
  ).stringify()
  assert_false(omitted.contains("voicePipeline"))
}

///|
test "hello omits model selections when no values are selected" {
  let wire = @client.encode_hello(
    request_id="c-2",
    capabilities=[@protocol.capability_model_select],
    backend="acp",
    workspace="",
    agent=None,
  ).stringify()
  assert_false(wire.contains("realtimeModel"))
  assert_false(wire.contains("realtimeVoice"))
  assert_false(wire.contains("acpModel"))
}

///|
test "hello includes segmented selections only when the capability is present" {
  let supported = [@protocol.capability_segmented_select]
  let wire = @client.encode_hello(
    request_id="c-4",
    capabilities=supported,
    backend="acp",
    workspace="",
    agent=None,
    asr_model=Some("qwen3-asr-flash-realtime"),
    tts_model=Some("qwen3-tts-flash-realtime"),
    tts_voice=Some("Cherry"),
  ).stringify()
  assert_true(wire.contains("\"asrModel\":\"qwen3-asr-flash-realtime\""))
  assert_true(wire.contains("\"ttsModel\":\"qwen3-tts-flash-realtime\""))
  assert_true(wire.contains("\"ttsVoice\":\"Cherry\""))
  let unsupported = @client.encode_hello(
    request_id="c-4",
    capabilities=[],
    backend="acp",
    workspace="",
    agent=None,
    asr_model=Some("qwen3-asr-flash-realtime"),
    tts_model=Some("qwen3-tts-flash-realtime"),
    tts_voice=Some("Cherry"),
  ).stringify()
  assert_false(unsupported.contains("asrModel"))
  assert_false(unsupported.contains("ttsModel"))
  assert_false(unsupported.contains("ttsVoice"))
  let omitted = @client.encode_hello(
    request_id="c-4",
    capabilities=supported,
    backend="acp",
    workspace="",
    agent=None,
  ).stringify()
  assert_false(omitted.contains("asrModel"))
  assert_false(omitted.contains("ttsModel"))
  assert_false(omitted.contains("ttsVoice"))
}

///|
test "permission reply maps the four decisions unchanged" {
  for decision in @client.permission_options() {
    let wire = @client.encode_permission_reply(request_id="p-1", decision~).stringify()
    assert_true(wire.contains("\"type\":\"permission.respond\""))
    assert_true(wire.contains("\"requestId\":\"p-1\""))
    assert_true(wire.contains("\"decision\":\"\{decision}\""))
  }
}

///|
test "audio append names pcm16 and keeps the sample rate" {
  let wire = @client.encode_audio_append(
    data="AAEC",
    sample_rate=16000,
    channels=1,
  ).stringify()
  assert_true(wire.contains("\"type\":\"input.audio.append\""))
  assert_true(wire.contains("\"format\":\"pcm16\""))
  assert_true(wire.contains("\"sampleRate\":16000"))
}
