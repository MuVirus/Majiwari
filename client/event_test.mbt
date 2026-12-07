// Decoding tolerates what the contract allows: unknown types and missing
// optional fields never fail.

///|
test "session ready decodes capabilities and resolved identity" {
  let event = @client.decode_server_event(
    "{\"type\":\"session.ready\",\"requestId\":\"c-1\",\"sessionId\":\"s-1\",\"protocolVersion\":\"0.7.0\",\"capabilities\":[\"realtime.task\",\"realtime.permission\"],\"backend\":\"acp\",\"workspace\":\"/work\"}",
  )
  assert_eq(
    event,
    @client.ServerEvent::Ready(
      session_id="s-1",
      capabilities=["realtime.task", "realtime.permission"],
      backend="acp",
      workspace="/work",
    ),
  )
}

///|
test "task updated without step still decodes" {
  let event = @client.decode_server_event(
    "{\"type\":\"task.updated\",\"sessionId\":\"s-1\",\"taskId\":\"t-1\",\"status\":\"running\",\"text\":\"partial\"}",
  )
  assert_eq(
    event,
    @client.ServerEvent::TaskUpdated(
      task_id="t-1",
      status="running",
      step="",
      text="partial",
      goal_id="",
      depends_on=[],
      blocked_by=[],
      result_ref="",
    ),
  )
}

///|
test "task updated graph fields decode and unknown fields are ignored" {
  let event = @client.decode_server_event(
    "{\"type\":\"task.updated\",\"sessionId\":\"s-1\",\"taskId\":\"t-2\",\"status\":\"blocked\",\"text\":\"\",\"goalId\":\"g-1\",\"dependsOn\":[\"t-1\"],\"blockedBy\":[\"t-1\"],\"resultRef\":\"\",\"futureField\":1}",
  )
  assert_eq(
    event,
    @client.ServerEvent::TaskUpdated(
      task_id="t-2",
      status="blocked",
      step="",
      text="",
      goal_id="g-1",
      depends_on=["t-1"],
      blocked_by=["t-1"],
      result_ref="",
    ),
  )
}

///|
test "permission request maps operation and description to display text" {
  let event = @client.decode_server_event(
    "{\"type\":\"permission.request\",\"sessionId\":\"s-1\",\"requestId\":\"p-1\",\"taskId\":\"t-1\",\"operation\":\"edit\",\"description\":\"write file\",\"timeoutMs\":5000}",
  )
  assert_eq(
    event,
    @client.ServerEvent::PermissionRequest(
      id="p-1",
      text="edit · write file",
      timeout_ms=5000,
      options=@client.permission_options(),
    ),
  )
}

///|
test "unknown type is kept as unknown, not an error" {
  let event = @client.decode_server_event(
    "{\"type\":\"future.event\",\"payload\":1}",
  )
  assert_eq(event, @client.ServerEvent::Unknown(kind="future.event"))
}

///|
test "malformed json decodes to an empty unknown" {
  assert_eq(
    @client.decode_server_event("not json"),
    @client.ServerEvent::Unknown(kind=""),
  )
}

///|
test "transcript partial and final differ only in the is_final flag" {
  assert_eq(
    @client.decode_server_event(
      "{\"type\":\"transcript.partial\",\"sessionId\":\"s-1\",\"role\":\"assistant\",\"text\":\"hi\"}",
    ),
    @client.ServerEvent::TextDelta(role="assistant", text="hi", is_final=false),
  )
  assert_eq(
    @client.decode_server_event(
      "{\"type\":\"transcript.final\",\"sessionId\":\"s-1\",\"role\":\"assistant\",\"text\":\"hi\"}",
    ),
    @client.ServerEvent::TextDelta(role="assistant", text="hi", is_final=true),
  )
}

///|
test "error defaults retryable to false when the field is missing" {
  assert_eq(
    @client.decode_server_event(
      "{\"type\":\"error\",\"code\":\"internal_error\",\"message\":\"boom\"}",
    ),
    @client.ServerEvent::ErrorEvent(
      code="internal_error",
      message="boom",
      retryable=false,
    ),
  )
}
