///|
test "query_token reads only the token parameter" {
  assert_eq(query_token("/api/realtime?token=abc"), Some("abc"))
  assert_eq(query_token("/api/realtime?x=1&token=abc"), Some("abc"))
  assert_eq(query_token("/api/realtime?x=1"), None)
  assert_eq(query_token("/api/realtime"), None)
}

///|
test "route_path strips the query string" {
  assert_eq(route_path("/api/realtime?token=abc"), "/api/realtime")
  assert_eq(route_path("/api/realtime"), "/api/realtime")
  assert_eq(route_path("/?x=1"), "/")
}

///|
test "request_authorized enforces the configured token" {
  let headers : @http.Headers = Map([])
  assert_true(
    request_authorized("/api/realtime?token=secret", headers, "secret"),
  )
  assert_false(
    request_authorized("/api/realtime?token=secret", headers, "other"),
  )
  assert_true(request_authorized("/api/realtime?token=secret", headers, ""))
}

///|
test "SessionLimiter caps concurrent sessions and releases slots" {
  let limiter = SessionLimiter::new(2)
  assert_true(limiter.try_acquire())
  assert_true(limiter.try_acquire())
  assert_false(limiter.try_acquire())
  assert_eq(limiter.active(), 2)
  limiter.release()
  assert_eq(limiter.active(), 1)
  assert_true(limiter.try_acquire())
}

///|
test "is_absolute_path accepts drive, UNC, and POSIX paths" {
  assert_true(is_absolute_path("C:/work"))
  assert_true(is_absolute_path("C:\\work"))
  assert_true(is_absolute_path("/home/user"))
  assert_true(is_absolute_path("\\\\server\\share"))
  assert_false(is_absolute_path("work"))
  assert_false(is_absolute_path("./work"))
  assert_false(is_absolute_path("../work"))
  assert_false(is_absolute_path("C:"))
}

///|
test "percent_decode handles encoded paths and leaves plus alone" {
  assert_eq(percent_decode("D%3A%5Cwork"), "D:\\work")
  assert_eq(percent_decode("%2Fhome%2Fuser"), "/home/user")
  assert_eq(percent_decode("a+b"), "a+b")
  assert_eq(percent_decode("100%25"), "100%")
  assert_eq(percent_decode("%zz"), "%zz")
  assert_eq(percent_decode("plain"), "plain")
}

///|
test "parent_of stops at drive and POSIX roots" {
  assert_eq(parent_of("C:\\work\\alpha"), Some("C:\\work"))
  assert_eq(parent_of("C:\\work"), Some("C:\\"))
  assert_eq(parent_of("C:\\"), None)
  assert_eq(parent_of("/home/user"), Some("/home"))
  assert_eq(parent_of("/"), None)
}

///|
async test "Workspaces accepts any existing directory" {
  let base = @fs.tmpdir(prefix="majiwari-workspace-")
  let child = @fs.realpath(base + "/child") catch { _ => base + "/child" }
  @fs.mkdir(child, recursive=true, allow_existing=true)
  let workspaces = Workspaces::new(@fs.realpath("."))
  match workspaces.resolve("") {
    Ok(path) => assert_true(path.length() > 0)
    Err(_) => fail("the default should resolve")
  }
  match workspaces.resolve(child) {
    Ok(path) =>
      assert_eq(
        path.replace_all(old="\\", new="/"),
        child.replace_all(old="\\", new="/"),
      )
    Err(message) => fail("an existing directory should resolve: " + message)
  }
  match workspaces.resolve(base + "/missing") {
    Ok(_) => fail("a missing directory must be rejected")
    Err(_) => ()
  }
  match workspaces.resolve("relative/path") {
    Ok(_) => fail("a relative path must be rejected")
    Err(_) => ()
  }
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "Workspaces disabled has no default" {
  let workspaces = Workspaces::disabled()
  match workspaces.resolve("") {
    Ok(path) => assert_eq(path, "")
    Err(_) => fail("the empty request should resolve to an empty default")
  }
}

///|
test "BackendCatalog resolves defaults and rejects unknown ids" {
  let catalog = BackendCatalog::new("acp", [
    { id: "acp", label: "ACP", requires_workspace: true, },
    { id: "none", label: "none", requires_workspace: false, },
  ])
  assert_eq(catalog.default_id(), "acp")
  match catalog.resolve("") {
    Ok(entry) => assert_eq(entry.id, "acp")
    Err(_) => fail("an empty id should select the default")
  }
  match catalog.resolve("none") {
    Ok(entry) => assert_false(entry.requires_workspace)
    Err(_) => fail("none should be available")
  }
  match catalog.resolve("ghost") {
    Ok(_) => fail("an unknown backend must be rejected")
    Err(_) => ()
  }
  assert_true(catalog.any_requires_workspace())
}

///|
test "BackendCatalog without an agent defaults to none" {
  let catalog = BackendCatalog::disabled()
  assert_eq(catalog.default_id(), "none")
  match catalog.resolve("") {
    Ok(entry) => assert_eq(entry.id, "none")
    Err(_) => fail("an empty id should select the voice-only default")
  }
  assert_false(catalog.any_requires_workspace())
}

///|
test "BackendCatalog payload lists ids and workspace requirements" {
  let catalog = BackendCatalog::new("none", [
    { id: "none", label: "none", requires_workspace: false, },
  ])
  assert_false(catalog.any_requires_workspace())
  assert_eq(
    catalog.payload(),
    @json.parse(
      "{\"default\":\"none\",\"backends\":[{\"id\":\"none\",\"label\":\"none\",\"requiresWorkspace\":false}],\"agentDefault\":\"\",\"agents\":[]}",
    ),
  )
}

///|
test "AgentCatalog resolves defaults and rejects unknown ids" {
  let catalog = AgentCatalog::new("opencode", [
    { id: "opencode", label: "opencode", },
    { id: "codebuddy", label: "codebuddy", },
  ])
  assert_eq(catalog.default_id(), "opencode")
  assert_eq(catalog.entries().length(), 2)
  match catalog.resolve("") {
    Ok(id) => assert_eq(id, "opencode")
    Err(_) => fail("an empty id should select the default agent")
  }
  match catalog.resolve("codebuddy") {
    Ok(id) => assert_eq(id, "codebuddy")
    Err(_) => fail("a listed agent should be available")
  }
  match catalog.resolve("ghost") {
    Ok(_) => fail("an unknown agent must be rejected")
    Err(_) => ()
  }
  assert_true(AgentCatalog::disabled().is_empty())
}

///|
async test "list_directory returns only sorted subdirectories" {
  let base = @fs.tmpdir(prefix="majiwari-listing-")
  @fs.mkdir(base + "/beta", recursive=true, allow_existing=true)
  @fs.mkdir(base + "/alpha", recursive=true, allow_existing=true)
  @fs.write_text(base + "/file.txt", "x")
  let listing = match list_directory(base) {
    Ok(listing) => listing
    Err(message) => fail("listing failed: " + message)
  }
  assert_eq(listing.path, @fs.realpath(base) catch { _ => base })
  assert_eq(listing.entries.length(), 2)
  assert_eq(listing.entries[0].name, "alpha")
  assert_eq(listing.entries[1].name, "beta")
  assert_false(listing.truncated)
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "list_directory rejects relative and missing paths" {
  match list_directory("relative/path") {
    Ok(_) => fail("a relative path must be rejected")
    Err(_) => ()
  }
  match list_directory("/definitely/not/here-12345") {
    Ok(_) => fail("a missing path must be rejected")
    Err(_) => ()
  }
}

///|
test "static_file maps generated assets and sets MIME by extension" {
  assert_eq(static_file("/"), Some(("index.html", "text/html; charset=utf-8")))
  assert_eq(static_file(""), Some(("index.html", "text/html; charset=utf-8")))
  assert_eq(
    static_file("/index.js"),
    Some(("index.js", "text/javascript; charset=utf-8")),
  )
  assert_eq(
    static_file("/styles.css"),
    Some(("styles.css", "text/css; charset=utf-8")),
  )
  assert_eq(
    static_file("/pcm-worklet.js"),
    Some(("pcm-worklet.js", "text/javascript; charset=utf-8")),
  )
  assert_eq(
    static_file("/data.bin"),
    Some(("data.bin", "application/octet-stream")),
  )
}

///|
test "static_file rejects traversal, separators, and absolute paths" {
  assert_eq(static_file("/../secret.txt"), None)
  assert_eq(static_file("/a/b.js"), None)
  assert_eq(static_file("/a\\b.js"), None)
  assert_eq(static_file("/C:/secret.txt"), None)
  assert_eq(static_file("/\\\\server\\share"), None)
}

///|
async test "static assets resolve only inside the generated root" {
  let base = @fs.tmpdir(prefix="majiwari-static-")
  @fs.mkdir(base + "/web/dist", recursive=true, allow_existing=true)
  @fs.write_text(base + "/web/dist/index.html", "ok")
  @fs.write_text(base + "/web/index.js", "outside")
  let root = base + "/web/dist"
  let inside = @fs.realpath(root + "/index.html") catch { _ => "" }
  let outside = @fs.realpath(base + "/web/index.js") catch { _ => "" }
  let root_real = (@fs.realpath(root) catch { _ => root }).replace_all(
    old="\\",
    new="/",
  )
  let prefix = root_real + "/"
  assert_true(inside.replace_all(old="\\", new="/").has_prefix(prefix))
  assert_false(outside.replace_all(old="\\", new="/").has_prefix(prefix))
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
/// Drive the real static handler against a nested directory. On Windows the
/// canonical root contains several backslashes; normalizing only the first one
/// leaves the prefix mismatched and every asset 404s. This exercises the real
/// resolver instead of repeating its normalization inside the test.
async test "static path with multiple separators" {
  let base = @fs.tmpdir(prefix="majiwari-static-sep-")
  @fs.mkdir(base + "/web/dist", recursive=true, allow_existing=true)
  @fs.write_text(base + "/web/dist/index.html", "ok")
  let root = base + "/web/dist"
  let unused_factory : ProviderFactory = fn(
    _session_id,
    _tools,
    _model,
    _voice,
    _supports_tools,
  ) {
    Err({
      code: @protocol.ErrorCode::ProviderUnavailable,
      message: "unused",
      retryable: false,
    })
  }
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      serve(server, unused_factory, static_root=root)
    }
    @async.sleep(50)
    let (response, body) = @http.get("http://127.0.0.1:\{port}/")
    assert_eq(response.code, 200)
    assert_eq(body.text() catch { _ => "" }, "ok")
  }
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
/// The `delegate_task` receipt tells the model whether the task actually
/// started: a task with prerequisites waits in `blocked` and must not be
/// announced as already processing.
test "delegate_task receipt distinguishes a blocked task" {
  let running = tool_accepted("t-1", false)
  assert_true(running.contains("后台执行"))
  assert_false(running.contains("等待前置"))
  let waiting = tool_accepted("t-2", true)
  assert_true(waiting.contains("等待前置"))
  assert_false(waiting.contains("后台执行"))
}

///|
/// The `submit_plan` receipt follows the projection: only a plan whose steps
/// all start at once says it is already executing.
test "submit_plan receipt distinguishes blocked steps" {
  let root : @livesched.ProjectedTask = {
    task_id: "t-1",
    step_id: "a",
    instruction: "A",
    depends_on: [],
    target: "",
    skip: false,
  }
  let join : @livesched.ProjectedTask = {
    task_id: "t-2",
    step_id: "b",
    instruction: "B",
    depends_on: ["t-1"],
    target: "",
    skip: false,
  }
  let immediate = tool_plan_accepted("g-1", [root])
  assert_true(immediate.contains("开始执行"))
  assert_false(immediate.contains("等待前置"))
  let waiting = tool_plan_accepted("g-1", [root, join])
  assert_true(waiting.contains("等待前置"))
}

///|
fn tool_name(tool : Json) -> String {
  let parsed = @json.parse(tool.stringify()) catch { _ => panic() }
  match parsed {
    Json::Object(root) =>
      match root.get("function") {
        Some(Json::Object(function)) =>
          match function.get("name") {
            Some(Json::String(name)) => name
            _ => panic()
          }
        _ => panic()
      }
    _ => panic()
  }
}

///|
/// The default tool set lets the model hand over a goal, never a step graph:
/// `delegate_task` and `submit_plan` are not offered unless a deployment
/// explicitly assembles the model planner.
test "default tool set is delegate_goal, status and cancel" {
  let names : Array[String] = []
  for tool in task_tools() {
    names.push(tool_name(tool))
  }
  assert_eq(names, [
    "delegate_goal", "get_agent_task_status", "cancel_agent_task",
  ])
  let with_model_planner : Array[String] = []
  for tool in task_tools_with_planner(true) {
    with_model_planner.push(tool_name(tool))
  }
  assert_eq(with_model_planner, [
    "delegate_goal", "get_agent_task_status", "cancel_agent_task", "submit_plan",
  ])
}

///|
test "delegate_goal tool takes only the goal instruction" {
  let tool = delegate_goal_tool()
  let parsed = @json.parse(tool.stringify()) catch { _ => panic() }
  let function = match parsed {
    Json::Object(root) =>
      match root.get("function") {
        Some(Json::Object(function)) => function
        _ => panic()
      }
    _ => panic()
  }
  assert_eq(function.get("name"), Some(Json::string("delegate_goal")))
  let parameters = match function.get("parameters") {
    Some(Json::Object(parameters)) => parameters
    _ => panic()
  }
  assert_eq(
    parameters.get("required"),
    Some(Json::array([Json::string("instruction")])),
  )
  let properties = match parameters.get("properties") {
    Some(Json::Object(properties)) => properties
    _ => panic()
  }
  assert_true(properties.contains("instruction"))
  assert_false(properties.contains("goal_id"))
  assert_false(properties.contains("depends_on"))
  assert_false(properties.contains("steps"))
}

///|
/// A terminal goal snapshot must survive a full outbound queue: the gateway
/// parks it and the writer flushes it once a slot frees, instead of dropping
/// the last snapshot the client will ever see for that goal.
async test "a terminal goal snapshot survives a full outbound queue" {
  let outbound : @aqueue.Queue[@protocol.ServerEvent?] = @aqueue.Queue(
    kind=Blocking(1),
  )
  let flow : SessionFlow = {
    outbound,
    session_id: "s-1",
    sched: @livesched.Scheduler::new("s-1", 4, false),
    task_graph: true,
    plan_graph: true,
    planner: Planner::single(),
    router: None,
    plan_jobs: @aqueue.Queue(kind=Unbounded),
    task_seq: Ref(0),
    plan_timeout_ms: 1000,
    pending_goals: Ref(Map([])),
  }
  let filler = @protocol.ServerEvent::TranscriptFinal(
    session_id="s-1",
    role="assistant",
    text="filler",
  )
  outbound.put(Some(filler))
  let terminal = @protocol.ServerEvent::GoalUpdated(
    session_id="s-1",
    goal_id="g-1",
    state="completed",
    text="目标",
    plan_version=1,
    steps=[],
  )
  @livesched.EventSink::emit(flow, terminal)
  // The queue is still full, so the snapshot waits in its slot rather than
  // being dropped or blocking the caller.
  assert_eq(flow.pending_goals.val.get("g-1"), Some(terminal))
  let first = outbound.try_get() catch { _ => None }
  assert_eq(first, Some(Some(filler)))
  // This is what `writer_pump` does after freeing a slot.
  flush_pending_goals(flow.pending_goals, outbound)
  assert_true(flow.pending_goals.val.is_empty())
  let second = outbound.try_get() catch { _ => None }
  assert_eq(second, Some(Some(terminal)))
}

///|
/// Two snapshots of one goal that both miss a full queue must not pile up: the
/// second replaces the first under the same goal id, so the slot count stays
/// at one and the writer later sends only the freshest state.
async test "a repeated full-queue goal snapshot replaces the parked one" {
  let outbound : @aqueue.Queue[@protocol.ServerEvent?] = @aqueue.Queue(
    kind=Blocking(1),
  )
  let flow : SessionFlow = {
    outbound,
    session_id: "s-1",
    sched: @livesched.Scheduler::new("s-1", 4, false),
    task_graph: true,
    plan_graph: true,
    planner: Planner::single(),
    router: None,
    plan_jobs: @aqueue.Queue(kind=Unbounded),
    task_seq: Ref(0),
    plan_timeout_ms: 1000,
    pending_goals: Ref(Map([])),
  }
  let filler = @protocol.ServerEvent::TranscriptFinal(
    session_id="s-1",
    role="assistant",
    text="filler",
  )
  outbound.put(Some(filler))
  let first = @protocol.ServerEvent::GoalUpdated(
    session_id="s-1",
    goal_id="g-1",
    state="running",
    text="第一步",
    plan_version=1,
    steps=[],
  )
  let latest = @protocol.ServerEvent::GoalUpdated(
    session_id="s-1",
    goal_id="g-1",
    state="completed",
    text="第二步",
    plan_version=1,
    steps=[],
  )
  @livesched.EventSink::emit(flow, first)
  @livesched.EventSink::emit(flow, latest)
  let mut slot_count = 0
  for _ in flow.pending_goals.val {
    slot_count += 1
  }
  assert_eq(slot_count, 1)
  assert_eq(flow.pending_goals.val.get("g-1"), Some(latest))
  // The full queue itself was never touched by the two failed puts.
  let head = outbound.try_get() catch { _ => None }
  assert_eq(head, Some(Some(filler)))
  let empty = outbound.try_get() catch { _ => None }
  assert_eq(empty, None)
}

///|
/// `drain_outbound` frees slots without the writer consuming an item, so it
/// must flush parked goal snapshots itself; otherwise a quiet session would
/// leave the last snapshot waiting behind an already-drained queue.
async test "drain_outbound flushes parked goal snapshots into freed slots" {
  let outbound : @aqueue.Queue[@protocol.ServerEvent?] = @aqueue.Queue(
    kind=Blocking(1),
  )
  let pending_goals : Ref[Map[String, @protocol.ServerEvent]] = Ref(Map([]))
  let speech = @protocol.ServerEvent::TranscriptFinal(
    session_id="s-1",
    role="assistant",
    text="cancelled speech",
  )
  outbound.put(Some(speech))
  let snapshot = @protocol.ServerEvent::GoalUpdated(
    session_id="s-1",
    goal_id="g-1",
    state="completed",
    text="目标",
    plan_version=1,
    steps=[],
  )
  pending_goals.val.set("g-1", snapshot)
  drain_outbound(outbound, pending_goals)
  // The dropped speech freed the only slot and the parked snapshot took it.
  assert_true(pending_goals.val.is_empty())
  let flushed = outbound.try_get() catch { _ => None }
  assert_eq(flushed, Some(Some(snapshot)))
}

///|
/// A provider double that records only the count of writes, never their
/// payload. Used to verify the session proxy counters at the wrapper boundary.
struct MetricProbe {
  background_results : Ref[Array[String]]
  context_notes : Ref[Array[String]]
  tool_outputs : Ref[Array[String]]
}

///|
fn MetricProbe::new() -> MetricProbe {
  {
    background_results: Ref([]),
    context_notes: Ref([]),
    tool_outputs: Ref([]),
  }
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn send_audio(
  _self,
  _data,
) {

}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn send_text(_self, _text) {

}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn interrupt(_self) {

}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn close(_self) {

}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn next_event(_self) {
  None
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn send_tool_result(
  self,
  _call_id,
  output,
  _continue_turn,
) {
  self.tool_outputs.val.push(output)
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn send_background_result(
  self,
  text,
) {
  self.background_results.val.push(text)
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn inject_context(
  self,
  text,
) {
  self.context_notes.val.push(text)
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn input_sample_rate(
  _self,
) {
  16000
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn output_sample_rate(
  _self,
) {
  24000
}

///|
/// Every write to the model is counted exactly once, and the character count
/// is a size proxy explicitly not named tokens.
async test "session metrics count context, speech and tool outputs" {
  let probe = MetricProbe::new()
  let metrics = Ref(SessionMetrics::new())
  let counted = CountingProvider::{
    inner: probe as &@ports.RealtimeProvider,
    metrics,
  }
  let provider = counted as &@ports.RealtimeProvider
  provider.inject_context("plan note")
  provider.send_background_result("result")
  provider.send_tool_result("call-1", "ok", true)
  // Audio is media and user text is not a gateway injection: neither counted.
  provider.send_audio("ZGF0YQ==")
  provider.send_text("user question")
  assert_eq(metrics.val.context_injections, 1)
  assert_eq(metrics.val.spoken_announcements, 1)
  assert_eq(metrics.val.tool_outputs, 1)
  assert_eq(
    metrics.val.injected_chars,
    "plan note".length() + "result".length() + "ok".length(),
  )
  let json = metrics.val.to_json().stringify()
  assert_false(json.to_lower().contains("token"))
  assert_true(json.contains("injectedChars"))
}

///|
/// The announcer merges same-kind notes before writing to the model, so a
/// burst of progress costs one counted announcement, not one per note.
async test "merged progress counts as one spoken announcement" {
  let probe = MetricProbe::new()
  let metrics = Ref(SessionMetrics::new())
  let counted = CountingProvider::{
    inner: probe as &@ports.RealtimeProvider,
    metrics,
  }
  let sched = @livesched.Scheduler::new("s-1", 4, true)
  for text in ["p-1", "p-2", "p-3"] {
    sched.announcements.put(Some({ kind: "progress", text, }))
  }
  sched.announcements.put(Some({ kind: "result", text: "done", }))
  sched.announcements.put(None)
  sched.announcer(counted as &@ports.RealtimeProvider)
  assert_eq(probe.background_results.val.length(), 2)
  assert_eq(metrics.val.spoken_announcements, 2)
  assert_eq(metrics.val.context_injections, 0)
}

///|
/// `target` is a model-tool parameter, not a northbound capability: it is
/// optional in the schema and the tool reader keeps it for the gateway to
/// validate against the agent catalog.
test "submit_plan tool exposes an optional target and parses it" {
  let tool = submit_plan_tool()
  let parsed = @json.parse(tool.stringify()) catch { _ => panic() }
  let function = match parsed {
    Json::Object(root) =>
      match root.get("function") {
        Some(Json::Object(f)) => f
        _ => panic()
      }
    _ => panic()
  }
  let parameters = match function.get("parameters") {
    Some(Json::Object(p)) => p
    _ => panic()
  }
  let required = match parameters.get("required") {
    Some(Json::Array(items)) => items
    _ => panic()
  }
  assert_false(required.contains(Json::string("target")))
  let steps = match parameters.get("properties") {
    Some(Json::Object(props)) =>
      match props.get("steps") {
        Some(Json::Object(s)) => s
        _ => panic()
      }
    _ => panic()
  }
  let item = match steps.get("items") {
    Some(Json::Object(i)) => i
    _ => panic()
  }
  let item_props = match item.get("properties") {
    Some(Json::Object(p)) => p
    _ => panic()
  }
  assert_true(item_props.contains("target"))
  let arguments = "{\"instruction\":\"goal\",\"steps\":[{\"step_id\":\"s1\",\"instruction\":\"A\",\"depends_on\":[],\"target\":\"opencode\"},{\"step_id\":\"s2\",\"instruction\":\"B\",\"depends_on\":[\"s1\"]}]}"
  match tool_submit_plan(arguments, "g-1") {
    Err(message) => fail("a targeted plan must parse: " + message)
    Ok((instruction, plan)) => {
      assert_eq(instruction, "goal")
      assert_eq(plan.steps[0].target, "opencode")
      assert_eq(plan.steps[1].target, "")
    }
  }
}
