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
test "a tool-less default keeps pure voice instructions" {
  let voice = select_instructions(default_instructions, false)
  assert_eq(voice, voice_only_instructions)
  assert_false(voice.contains("delegate_goal"))
  assert_false(voice.contains("submit_plan"))
  assert_false(voice.contains("cancel_agent_task"))
  assert_false(voice.contains("get_agent_task_status"))
  assert_false(voice.to_lower().contains("tool"))
  assert_false(voice.to_lower().contains("delegation"))
  assert_eq(
    select_instructions(default_instructions, true),
    default_instructions,
  )
}

///|
test "both instruction variants follow the user's language" {
  let language_rule = "Always reply in the same language the user is speaking."
  assert_true(default_instructions.contains(language_rule))
  assert_true(voice_only_instructions.contains(language_rule))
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
