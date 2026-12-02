///|
fn test_backend() -> AcpBackend {
  AcpBackend::new({
    command: "opencode",
    args: ["acp"],
    cwd: ".",
    inherit_env: true,
    model: "",
  })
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
async test "acp frames are newline-delimited json-rpc" {
  let frame = frame_request(
    7,
    "session/new",
    Json::object({ "cwd": Json::string("/tmp") }),
  )
  assert_true(frame.has_suffix("\n"))
  let parsed = @json.parse(frame.trim_end())
  match parsed {
    Json::Object(map) => {
      assert_eq(map.get("jsonrpc"), Some(Json::string("2.0")))
      assert_eq(map.get("method"), Some(Json::string("session/new")))
      assert_eq(map.get("id"), Some(Json::number(7.0)))
    }
    _ => panic()
  }
}

///|
async test "acp initializes without fs or terminal capabilities" {
  let params = initialize_params()
  match params {
    Json::Object(map) => {
      assert_eq(map.get("protocolVersion"), Some(Json::number(1.0)))
      let capabilities = match map.get("clientCapabilities") {
        Some(Json::Object(value)) => value
        _ => panic()
      }
      assert_eq(capabilities.get("terminal"), Some(Json::boolean(false)))
      let fs = match capabilities.get("fs") {
        Some(Json::Object(value)) => value
        _ => panic()
      }
      assert_eq(fs.get("readTextFile"), Some(Json::boolean(false)))
      assert_eq(fs.get("writeTextFile"), Some(Json::boolean(false)))
    }
    _ => panic()
  }
}

///|
async test "acp maps agent message chunks to text deltas" {
  let backend = test_backend()
  let _ = register_turn(backend, "t-1", "s-1")
  let frame = "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s-1\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"你好\"}}}}"
  backend.handle_frame(frame)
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
  let first = "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s-2\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"B\"}}}}"
  backend.handle_frame(first)
  assert_eq(take_event(backend, "t-1"), None)
  assert_eq(
    take_event(backend, "t-2"),
    Some(@ports.BackendEvent::TextDelta(task_id="t-2", text="B")),
  )
  // An unknown session must not reach any task.
  let ghost = "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s-x\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"?\"}}}}"
  backend.handle_frame(ghost)
  assert_eq(take_event(backend, "t-1"), None)
  assert_eq(take_event(backend, "t-2"), None)
}

///|
async test "acp maps tool calls to progress and ignores unknown updates" {
  let backend = test_backend()
  let _ = register_turn(backend, "t-1", "s-1")
  let tool = "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s-1\",\"update\":{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"c-1\",\"title\":\"Reading gateway/server.mbt\"}}}"
  backend.handle_frame(tool)
  assert_eq(
    take_event(backend, "t-1"),
    Some(
      @ports.BackendEvent::Progress(
        task_id="t-1",
        text="Reading gateway/server.mbt",
      ),
    ),
  )
  let unknown = "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s-1\",\"update\":{\"sessionUpdate\":\"plan\",\"entries\":[]}}}"
  backend.handle_frame(unknown)
  assert_eq(take_event(backend, "t-1"), None)
}

///|
async test "acp surfaces provider retries as progress" {
  let backend = test_backend()
  let _ = register_turn(backend, "t-1", "s-1")
  let retry = "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s-1\",\"update\":{\"sessionUpdate\":\"session_info_update\",\"_meta\":{\"opencode/retry\":{\"attempt\":2,\"nextRetryAt\":\"2026-11-07T01:16:29.000Z\",\"error\":{\"type\":\"provider.rate-limit\",\"message\":\"Rate limit exceeded\",\"status\":429}}}}}}"
  backend.handle_frame(retry)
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
  let cleared = "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s-1\",\"update\":{\"sessionUpdate\":\"session_info_update\",\"_meta\":{\"opencode/retry\":null}}}}"
  backend.handle_frame(cleared)
  assert_eq(take_event(backend, "t-1"), None)
}

///|
async test "acp turns permission requests into backend events" {
  let backend = test_backend()
  let _ = register_turn(backend, "t-1", "s-1")
  let frame = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/request_permission\",\"params\":{\"sessionId\":\"s-1\",\"toolCall\":{\"toolCallId\":\"c-1\",\"title\":\"Run `moon test`\",\"kind\":\"execute\"},\"options\":[{\"optionId\":\"allow-once\",\"name\":\"Allow once\",\"kind\":\"allow_once\"},{\"optionId\":\"reject-once\",\"name\":\"Reject\",\"kind\":\"reject_once\"}]}}"
  backend.handle_frame(frame)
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
  // A permission request for an unknown session is answered as cancelled so
  // the agent never waits.
  let ghost = "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/request_permission\",\"params\":{\"sessionId\":\"s-x\",\"toolCall\":{\"toolCallId\":\"c-2\",\"title\":\"x\",\"kind\":\"execute\"},\"options\":[]}}"
  backend.handle_frame(ghost)
  assert_false(backend.permissions.contains("p-4"))
}

///|
async test "acp routes responses to the waiting request" {
  let backend = test_backend()
  let slot : @aqueue.Queue[Json] = @aqueue.Queue(kind=Blocking(1))
  backend.pending.set(11, slot)
  backend.handle_frame(
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"result\":{\"sessionId\":\"s-9\"}}",
  )
  let response = slot.get()
  match response {
    Json::Object(map) =>
      match map.get("result") {
        Some(Json::Object(result)) =>
          assert_eq(result.get("sessionId"), Some(Json::string("s-9")))
        _ => panic()
      }
    _ => panic()
  }
  assert_false(backend.pending.contains(11))
}

///|
test "acp picks the option that matches the decision" {
  let options : Array[AcpOption] = [
    { option_id: "allow-once", kind: "allow_once", },
    { option_id: "allow-always", kind: "allow_always", },
    { option_id: "reject-once", kind: "reject_once", },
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
  let deny_only : Array[AcpOption] = [
    { option_id: "reject", kind: "reject_once", },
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

// ---------------------------------------------------------------------------
// Windows command resolution
// ---------------------------------------------------------------------------

///|
/// A fake filesystem for `resolve_windows_spawn`: exactly the listed files
/// exist.
fn fake_fs(files : Array[(String, Bool)]) -> async (String) -> Bool {
  let map : Map[String, Bool] = Map(files)
  fn(file) { map.get(file) is Some(true) }
}

///|
/// Assert that `plan` starts `program` with `arg_prefix` before the
/// configured arguments.
fn assert_plan(
  plan : WindowsSpawn?,
  program : String,
  arg_prefix : Array[String],
) -> Unit raise {
  match plan {
    Some(spawn) => {
      assert_eq(spawn.program, program)
      assert_eq(spawn.arg_prefix, arg_prefix)
    }
    None => panic()
  }
}

///|
async test "windows resolves a bare name through path and pathext" {
  // The npm layout on Windows: only a .cmd shim on PATH, no .exe.
  let plan = resolve_windows_spawn(
    "opencode",
    "C:\\Users\\me\\AppData\\Roaming\\npm",
    ".EXE;.CMD",
    exists=fake_fs([
      ("C:\\Users\\me\\AppData\\Roaming\\npm\\opencode.cmd", true),
    ]),
  )
  assert_plan(plan, "cmd", [
    "/c", "C:\\Users\\me\\AppData\\Roaming\\npm\\opencode.cmd",
  ])
}

///|
async test "windows picks the first path entry that has the command" {
  let plan = resolve_windows_spawn(
    "opencode",
    "C:\\tools;C:\\npm",
    ".COM;.EXE;.BAT;.CMD",
    exists=fake_fs([
      ("C:\\tools\\opencode.exe", true),
      ("C:\\npm\\opencode.cmd", true),
    ]),
  )
  assert_plan(plan, "C:\\tools\\opencode.exe", [])
}

///|
async test "windows pathext order decides within one directory" {
  let plan = resolve_windows_spawn(
    "opencode",
    "C:\\npm",
    ".CMD;.EXE",
    exists=fake_fs([
      ("C:\\npm\\opencode.cmd", true),
      ("C:\\npm\\opencode.exe", true),
    ]),
  )
  assert_plan(plan, "cmd", ["/c", "C:\\npm\\opencode.cmd"])
}

///|
async test "windows falls back to the default pathext" {
  let plan = resolve_windows_spawn(
    "opencode",
    "C:\\npm",
    "",
    exists=fake_fs([("C:\\npm\\opencode.com", true)]),
  )
  assert_plan(plan, "C:\\npm\\opencode.com", [])
}

///|
async test "windows resolves an explicit cmd path through cmd /c" {
  let plan = resolve_windows_spawn(
    "C:\\npm dir\\opencode.cmd",
    "C:\\npm",
    ".EXE;.CMD",
    exists=fake_fs([]),
  )
  // An explicit path needs no filesystem probe; a directory name with a space
  // stays intact.
  assert_plan(plan, "cmd", ["/c", "C:\\npm dir\\opencode.cmd"])
}

///|
async test "windows resolves an explicit extensionless path via pathext" {
  let plan = resolve_windows_spawn(
    "C:\\npm\\opencode",
    "C:\\npm",
    ".EXE;.CMD",
    exists=fake_fs([("C:\\npm\\opencode.cmd", true)]),
  )
  assert_plan(plan, "cmd", ["/c", "C:\\npm\\opencode.cmd"])
}

///|
async test "windows matching is case insensitive" {
  let plan = resolve_windows_spawn(
    "OPENCODE",
    "C:\\NPM ",
    ".Cmd",
    exists=fake_fs([("C:\\NPM\\OPENCODE.cmd", true)]),
  )
  assert_plan(plan, "cmd", ["/c", "C:\\NPM\\OPENCODE.cmd"])
}

///|
async test "windows ignores extensions createprocess cannot run" {
  // .ps1 is in PATHEXT but is not spawnable as a child process, so only the
  // shim-less command stays unresolved.
  let plan = resolve_windows_spawn(
    "opencode",
    "C:\\npm",
    ".PS1;.EXE;.CMD",
    exists=fake_fs([("C:\\npm\\opencode.ps1", true)]),
  )
  match plan {
    Some(_) => panic()
    None => ()
  }
}

///|
async test "windows keeps an unknown command as-is" {
  let plan = resolve_windows_spawn(
    "opencode",
    "C:\\npm",
    ".EXE;.CMD",
    exists=fake_fs([]),
  )
  match plan {
    Some(_) => panic()
    None => ()
  }
}
