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
