///|
fn test_backend() -> AcpBackend {
  AcpBackend::new(
    AcpConfig::from_profile(
      profile=@acp_profiles.opencode_profile(),
      cwd=".",
      inherit_env=true,
      command_override=None,
      args_override=None,
      model_override=None,
    ),
  )
}

///|
/// Register a live turn so notifications route to it, and return its queue.
fn register_turn(
  backend : AcpBackend,
  task_id : String,
  session_id : String,
) -> @aqueue.Queue[@ports.BackendEvent?] {
  backend.turns.set(task_id, { session_id, text: "", cancelled: false, })
  backend.sessions.set(session_id, task_id)
  backend.queue(task_id)
}

///|
/// Take one queued backend event, or `None`.
fn take_event(backend : AcpBackend, task_id : String) -> @ports.BackendEvent? {
  try {
    match backend.queue(task_id).try_get() {
      Some(Some(event)) => Some(event)
      _ => None
    }
  } catch {
    _ => None
  }
}

///|
fn test_text_chunk(
  session_id : String,
  text : String,
) -> @acp_session.SessionUpdateParams {
  {
    session_id,
    update: @acp_protocol.SessionUpdate::AgentMessageChunk({
      content: @acp_protocol.ContentBlock::Text({
        annotations: @acp_protocol.ProtocolNullable::Omitted,
        text,
        meta: @acp_protocol.ProtocolNullable::Omitted,
      }),
      message_id: @acp_protocol.ProtocolNullable::Omitted,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    }),
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
}

///|
fn test_tool_call(session_id : String) -> @acp_session.SessionUpdateParams {
  {
    session_id,
    update: @acp_protocol.SessionUpdate::ToolCall({
      tool_call_id: "c-1",
      title: "Reading gateway/server.mbt",
      kind: @acp_protocol.ProtocolNullable::Omitted,
      status: @acp_protocol.ProtocolNullable::Omitted,
      content: @acp_protocol.ProtocolNullable::Omitted,
      locations: @acp_protocol.ProtocolNullable::Omitted,
      raw_input: @acp_protocol.ProtocolNullable::Omitted,
      raw_output: @acp_protocol.ProtocolNullable::Omitted,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    }),
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
}

///|
fn test_permission_request(
  session_id : String,
  title : String,
) -> @acp_protocol.RequestPermissionRequest {
  {
    session_id,
    tool_call: {
      tool_call_id: "c-1",
      kind: @acp_protocol.ProtocolNullable::Value(
        @acp_protocol.ToolKind::Execute,
      ),
      status: @acp_protocol.ProtocolNullable::Omitted,
      title: @acp_protocol.ProtocolNullable::Value(title),
      content: @acp_protocol.ProtocolNullable::Omitted,
      locations: @acp_protocol.ProtocolNullable::Omitted,
      raw_input: @acp_protocol.ProtocolNullable::Omitted,
      raw_output: @acp_protocol.ProtocolNullable::Omitted,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    },
    options: [
      {
        option_id: "allow-once",
        name: "Allow once",
        kind: @acp_protocol.PermissionOptionKind::AllowOnce,
        meta: @acp_protocol.ProtocolNullable::Omitted,
      },
      {
        option_id: "reject-once",
        name: "Reject",
        kind: @acp_protocol.PermissionOptionKind::RejectOnce,
        meta: @acp_protocol.ProtocolNullable::Omitted,
      },
    ],
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
}

///|
async test "acp initializes without fs or terminal capabilities" {
  let params = initialize_params()
  assert_eq(params.protocol_version, 1)
  match params.client_capabilities {
    @acp_protocol.ProtocolNullable::Value(capabilities) => {
      assert_eq(
        capabilities.terminal,
        @acp_protocol.ProtocolNullable::Value(false),
      )
      match capabilities.fs {
        @acp_protocol.ProtocolNullable::Value(fs) => {
          assert_eq(
            fs.read_text_file,
            @acp_protocol.ProtocolNullable::Value(false),
          )
          assert_eq(
            fs.write_text_file,
            @acp_protocol.ProtocolNullable::Value(false),
          )
        }
        _ => panic()
      }
    }
    _ => panic()
  }
}

///|
async test "acp maps agent message chunks to text deltas" {
  let backend = test_backend()
  let _ = register_turn(backend, "t-1", "s-1")
  backend.apply_session_update(test_text_chunk("s-1", "你好"))
  assert_eq(
    take_event(backend, "t-1"),
    Some(@ports.BackendEvent::TextDelta(task_id="t-1", text="你好")),
  )
  match backend.turns.get("t-1") {
    Some(turn) => assert_eq(turn.text, "你好")
    None => panic()
  }
}

///|
async test "acp routes updates to the task that owns the session" {
  let backend = test_backend()
  let _ = register_turn(backend, "t-1", "s-1")
  let _ = register_turn(backend, "t-2", "s-2")
  backend.apply_session_update(test_text_chunk("s-2", "B"))
  assert_eq(take_event(backend, "t-1"), None)
  assert_eq(
    take_event(backend, "t-2"),
    Some(@ports.BackendEvent::TextDelta(task_id="t-2", text="B")),
  )
  // An unknown session must not reach any task.
  backend.apply_session_update(test_text_chunk("s-x", "?"))
  assert_eq(take_event(backend, "t-1"), None)
  assert_eq(take_event(backend, "t-2"), None)
}

///|
async test "acp maps tool calls to progress and ignores unknown updates" {
  let backend = test_backend()
  let _ = register_turn(backend, "t-1", "s-1")
  backend.apply_session_update(test_tool_call("s-1"))
  assert_eq(
    take_event(backend, "t-1"),
    Some(
      @ports.BackendEvent::Progress(
        task_id="t-1",
        text="Reading gateway/server.mbt",
      ),
    ),
  )
  // Plans, thoughts, and usage are not user-visible progress.
  let plan : @acp_session.SessionUpdateParams = {
    session_id: "s-1",
    update: @acp_protocol.SessionUpdate::Plan({
      entries: [],
      meta: @acp_protocol.ProtocolNullable::Omitted,
    }),
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
  backend.apply_session_update(plan)
  let thought : @acp_session.SessionUpdateParams = {
    session_id: "s-1",
    update: @acp_protocol.SessionUpdate::AgentThoughtChunk({
      content: @acp_protocol.ContentBlock::Text({
        annotations: @acp_protocol.ProtocolNullable::Omitted,
        text: "thinking",
        meta: @acp_protocol.ProtocolNullable::Omitted,
      }),
      message_id: @acp_protocol.ProtocolNullable::Omitted,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    }),
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
  backend.apply_session_update(thought)
  assert_eq(take_event(backend, "t-1"), None)
}

///|
async test "acp surfaces provider retries as progress" {
  let backend = test_backend()
  let _ = register_turn(backend, "t-1", "s-1")
  let retry : @acp_session.SessionUpdateParams = {
    session_id: "s-1",
    update: @acp_protocol.SessionUpdate::SessionInfoUpdate({
      title: @acp_protocol.ProtocolNullable::Omitted,
      updated_at: @acp_protocol.ProtocolNullable::Omitted,
      meta: @acp_protocol.ProtocolNullable::Value(
        Json::object({
          "opencode/retry": Json::object({
            "attempt": Json::number(2),
            "nextRetryAt": Json::string("2026-11-07T01:16:29.000Z"),
            "error": Json::object({
              "type": Json::string("provider.rate-limit"),
              "message": Json::string("Rate limit exceeded"),
              "status": Json::number(429),
            }),
          }),
        }),
      ),
    }),
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
  backend.apply_session_update(retry)
  assert_eq(
    take_event(backend, "t-1"),
    Some(
      @ports.BackendEvent::Progress(
        task_id="t-1",
        text="模型调用失败（provider.rate-limit），正在重试第 2 次",
      ),
    ),
  )
  // OpenCode clears the status with `"opencode/retry": null`; that must not
  // produce an event.
  let cleared : @acp_session.SessionUpdateParams = {
    session_id: "s-1",
    update: @acp_protocol.SessionUpdate::SessionInfoUpdate({
      title: @acp_protocol.ProtocolNullable::Omitted,
      updated_at: @acp_protocol.ProtocolNullable::Omitted,
      meta: @acp_protocol.ProtocolNullable::Value(
        Json::object({ "opencode/retry": Json::null() }),
      ),
    }),
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
  backend.apply_session_update(cleared)
  assert_eq(take_event(backend, "t-1"), None)
}

///|
async test "acp maps only the progress meta keys named by the profile" {
  let backend = AcpBackend::new(
    AcpConfig::from_profile(
      profile={
        name: "probe",
        command: "probe",
        args: [],
        model: None,
        env: [],
        progress_meta_keys: ["probe/retry"],
      },
      cwd=".",
      inherit_env=true,
      command_override=None,
      args_override=None,
      model_override=None,
    ),
  )
  let _ = register_turn(backend, "t-1", "s-1")
  let update : @acp_session.SessionUpdateParams = {
    session_id: "s-1",
    update: @acp_protocol.SessionUpdate::SessionInfoUpdate({
      title: @acp_protocol.ProtocolNullable::Omitted,
      updated_at: @acp_protocol.ProtocolNullable::Omitted,
      meta: @acp_protocol.ProtocolNullable::Value(
        Json::object({
          "probe/retry": Json::object({
            "attempt": Json::number(3),
            "error": Json::object({ "type": Json::string("provider.busy") }),
          }),
          "opencode/retry": Json::object({
            "attempt": Json::number(9),
            "error": Json::object({ "type": Json::string("must.be.ignored") }),
          }),
        }),
      ),
    }),
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
  backend.apply_session_update(update)
  assert_eq(
    take_event(backend, "t-1"),
    Some(
      @ports.BackendEvent::Progress(
        task_id="t-1",
        text="模型调用失败（provider.busy），正在重试第 3 次",
      ),
    ),
  )
  // The other agent's key is not in this profile: no second event.
  assert_eq(take_event(backend, "t-1"), None)
}

///|
async test "acp turns permission requests into backend events" {
  let backend = test_backend()
  let _ = register_turn(backend, "t-1", "s-1")
  let request = test_permission_request("s-1", "Run `moon test`")
  @async.with_task_group(group => {
    let handler = group.spawn(() => {
      backend.await_permission(@acp_jsonrpc.RequestId::Number(3), request)
    })
    @async.pause()
    match take_event(backend, "t-1") {
      Some(
        @ports.BackendEvent::PermissionRequest(
          task_id~,
          request_id~,
          operation~,
          description~,
        ),
      ) => {
        assert_eq(task_id, "t-1")
        assert_eq(request_id, "p-3")
        assert_eq(operation, "execute")
        assert_eq(description, "Run `moon test`")
      }
      _ => panic()
    }
    assert_true(backend.permissions.contains("p-3"))
    backend.respond_permission("p-3", @ports.PermissionDecision::AllowOnce)
    let response = handler.wait()
    match response.outcome {
      @acp_protocol.RequestPermissionOutcome::Selected(selected) =>
        assert_eq(selected.option_id, "allow-once")
      @acp_protocol.RequestPermissionOutcome::Cancelled => panic()
    }
  })
  // A permission request for an unknown session is answered as cancelled so
  // the agent never waits.
  let ghost = test_permission_request("s-x", "x")
  let response = backend.await_permission(
    @acp_jsonrpc.RequestId::Number(4),
    ghost,
  )
  assert_true(
    response.outcome is @acp_protocol.RequestPermissionOutcome::Cancelled,
  )
  assert_false(backend.permissions.contains("p-4"))
}

///|
test "acp picks the option that matches the decision" {
  let options : Array[@acp_protocol.PermissionOption] = [
    {
      option_id: "allow-once",
      name: "Allow once",
      kind: @acp_protocol.PermissionOptionKind::AllowOnce,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    },
    {
      option_id: "allow-always",
      name: "Always",
      kind: @acp_protocol.PermissionOptionKind::AllowAlways,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    },
    {
      option_id: "reject-once",
      name: "Reject",
      kind: @acp_protocol.PermissionOptionKind::RejectOnce,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    },
  ]
  assert_eq(
    choose_option(options, @ports.PermissionDecision::AllowOnce),
    "allow-once",
  )
  assert_eq(
    choose_option(options, @ports.PermissionDecision::AllowSession),
    "allow-always",
  )
  assert_eq(
    choose_option(options, @ports.PermissionDecision::Deny),
    "reject-once",
  )
  let deny_only : Array[@acp_protocol.PermissionOption] = [
    {
      option_id: "reject",
      name: "Reject",
      kind: @acp_protocol.PermissionOptionKind::RejectOnce,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    },
  ]
  assert_eq(choose_option(deny_only, @ports.PermissionDecision::AllowOnce), "")
}

///|
test "permission decision tokens round trip" {
  let tokens = ["allow_once", "allow_task", "allow_session", "deny"]
  let decisions = [
    @ports.PermissionDecision::AllowOnce,
    @ports.PermissionDecision::AllowTask,
    @ports.PermissionDecision::AllowSession,
    @ports.PermissionDecision::Deny,
  ]
  for i in 0..<tokens.length() {
    assert_eq(decisions[i].to_token(), tokens[i])
    assert_eq(
      @ports.PermissionDecision::from_token(tokens[i]),
      Some(decisions[i]),
    )
  }
  assert_eq(@ports.PermissionDecision::from_token("always"), None)
  assert_true(@ports.PermissionDecision::AllowOnce.allows())
  assert_false(@ports.PermissionDecision::Deny.allows())
}
