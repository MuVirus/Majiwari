///|
/// A backend double that records which calls reached it and owns one event
/// queue per task. Its label/ working directory stand in for the profile and
/// cwd a real AcpBackend would build from its config.
struct ProbeBackend {
  label : String
  workspace : String
  submits : Ref[Array[String]]
  cancels : Ref[Array[String]]
  answers : Ref[Array[(String, @ports.PermissionDecision)]]
  queues : Ref[Map[String, @aqueue.Queue[@ports.BackendEvent?]]]
  closed : Ref[Bool]
}

///|
fn ProbeBackend::new(label : String, workspace : String) -> ProbeBackend {
  {
    label,
    workspace,
    submits: Ref([]),
    cancels: Ref([]),
    answers: Ref([]),
    queues: Ref(Map([])),
    closed: Ref(false),
  }
}

///|
fn ProbeBackend::queue(
  self : ProbeBackend,
  task_id : String,
) -> @aqueue.Queue[@ports.BackendEvent?] {
  match self.queues.val.get(task_id) {
    Some(queue) => queue
    None => {
      let queue = @aqueue.Queue(kind=Unbounded)
      self.queues.val.set(task_id, queue)
      queue
    }
  }
}

///|
/// Test-only injection: put an event on this backend's queue for a task.
async fn ProbeBackend::emit(
  self : ProbeBackend,
  task_id : String,
  event : @ports.BackendEvent,
) -> Unit {
  self.queue(task_id).put(Some(event))
}

///|
pub impl @ports.BackendPort for ProbeBackend with fn warmup(self) {
  let _ = self
}

///|
pub impl @ports.BackendPort for ProbeBackend with fn run(self) {
  let _ = self
}

///|
pub impl @ports.BackendPort for ProbeBackend with fn submit(
  self,
  task_id,
  _instruction,
) {
  self.submits.val.push(task_id)
}

///|
pub impl @ports.BackendPort for ProbeBackend with fn cancel(self, task_id) {
  self.cancels.val.push(task_id)
}

///|
pub impl @ports.BackendPort for ProbeBackend with fn respond_tool(
  self,
  _call_id,
  _output,
) {
  let _ = self
}

///|
pub impl @ports.BackendPort for ProbeBackend with fn respond_permission(
  self,
  request_id,
  decision,
) {
  self.answers.val.push((request_id, decision))
}

///|
pub impl @ports.BackendPort for ProbeBackend with fn next_event(self, task_id) {
  self.queue(task_id).get()
}

///|
pub impl @ports.BackendPort for ProbeBackend with fn close(self) {
  self.closed.val = true
}

///|
/// Each target gets its own workspace here so a test can prove the factory
/// received the target and built a distinct process configuration from it.
fn probe_factory(created : Ref[Array[ProbeBackend]]) -> BackendFactory {
  fn(_session_id, _backend_id, workspace, target, _acp_model) {
    let probe = ProbeBackend::new(target, workspace + "/" + target)
    created.val.push(probe)
    Ok(probe as &@ports.BackendPort)
  }
}

///|
fn new_router(
  default : ProbeBackend,
  factory : BackendFactory,
  max_backends~ : Int32 = default_max_backends,
) -> RoutingBackend {
  RoutingBackend::new(
    default as &@ports.BackendPort,
    factory,
    "s-1",
    "acp",
    "ws",
    "",
    ["opencode", "codebuddy"],
    max_backends~,
  )
}

///|
/// An empty target keeps the exact single-backend path: no factory call, no
/// extra process, and the original backend receives the task.
async test "empty target reuses the original backend verbatim" {
  let created : Ref[Array[ProbeBackend]] = Ref([])
  let default = ProbeBackend::new("default", "ws/default")
  let router = new_router(default, probe_factory(created))
  router.register("t-1", "")
  router.submit("t-1", "do it")
  assert_eq(default.submits.val, ["t-1"])
  assert_eq(created.val.length(), 0)
  assert_eq(router.backend_count(), 0)
  router.close()
}

///|
/// Two targets create two backends, each configured by its own profile and
/// cwd. Their event queues stay independent: draining one never consumes the
/// other's event.
async test "two targets route to distinct backends without crossing events" {
  let created : Ref[Array[ProbeBackend]] = Ref([])
  let default = ProbeBackend::new("default", "ws/default")
  let router = new_router(default, probe_factory(created))
  router.register("t-1", "opencode")
  router.register("t-2", "codebuddy")
  router.submit("t-1", "A")
  router.submit("t-2", "B")
  assert_eq(router.backend_count(), 2)
  assert_eq(created.val[0].label, "opencode")
  assert_eq(created.val[1].label, "codebuddy")
  assert_eq(created.val[0].workspace, "ws/opencode")
  assert_eq(created.val[1].workspace, "ws/codebuddy")
  assert_eq(default.submits.val, [])
  assert_eq(created.val[0].submits.val, ["t-1"])
  assert_eq(created.val[1].submits.val, ["t-2"])
  created.val[0].emit(
    "t-1",
    @ports.BackendEvent::TextDelta(task_id="t-1", text="alpha"),
  )
  created.val[1].emit(
    "t-2",
    @ports.BackendEvent::TextDelta(task_id="t-2", text="beta"),
  )
  assert_eq(
    router.next_event("t-1"),
    Some(@ports.BackendEvent::TextDelta(task_id="t-1", text="alpha")),
  )
  assert_eq(
    router.next_event("t-2"),
    Some(@ports.BackendEvent::TextDelta(task_id="t-2", text="beta")),
  )
  router.close()
}

///|
/// Cancel and permission answers are routed by task id / request id, not by
/// whichever backend happens to be first.
async test "cancel and permission answers follow their task's target" {
  let created : Ref[Array[ProbeBackend]] = Ref([])
  let default = ProbeBackend::new("default", "ws/default")
  let router = new_router(default, probe_factory(created))
  router.register("t-1", "opencode")
  router.register("t-2", "codebuddy")
  router.submit("t-1", "A")
  router.submit("t-2", "B")
  router.cancel("t-2")
  assert_eq(created.val[0].cancels.val, [])
  assert_eq(created.val[1].cancels.val, ["t-2"])
  created.val[0].emit(
    "t-1",
    @ports.BackendEvent::PermissionRequest(
      task_id="t-1",
      request_id="p-1",
      operation="edit",
      description="d",
    ),
  )
  match router.next_event("t-1") {
    Some(@ports.BackendEvent::PermissionRequest(request_id~, ..)) =>
      assert_eq(request_id, "p-1")
    _ => panic()
  }
  router.respond_permission_for(
    "t-1",
    "p-1",
    @ports.PermissionDecision::AllowOnce,
  )
  // respond_tool is an ACP no-op and must be safe on any target.
  router.respond_tool("c-1", "output")
  assert_eq(created.val[0].answers.val, [
    ("p-1", @ports.PermissionDecision::AllowOnce),
  ])
  assert_eq(created.val[1].answers.val, [])
  router.close()
}

///|
/// Unknown profiles and targets beyond the per-session cap degrade to the
/// original backend instead of spawning an unbounded number of processes.
async test "unknown and over-cap targets degrade to the default backend" {
  let created : Ref[Array[ProbeBackend]] = Ref([])
  let default = ProbeBackend::new("default", "ws/default")
  let router = new_router(default, probe_factory(created), max_backends=1)
  router.register("t-1", "opencode")
  router.register("t-2", "codebuddy")
  router.register("t-3", "not-a-profile")
  router.submit("t-1", "A")
  router.submit("t-2", "B")
  router.submit("t-3", "C")
  assert_eq(router.backend_count(), 1)
  assert_eq(created.val[0].submits.val, ["t-1"])
  assert_eq(default.submits.val, ["t-2", "t-3"])
  // A degradation is never silent: task id, target and a stable reason.
  assert_eq(router.degradations.val, [
    "task=t-2 target=codebuddy reason=over-cap", "task=t-3 target=not-a-profile reason=unknown-target",
  ])
  router.close()
}

///|
/// Closing the facade closes every backend it created, so no child process is
/// left behind when a session ends.
async test "close broadcasts to the default and every routed backend" {
  let created : Ref[Array[ProbeBackend]] = Ref([])
  let default = ProbeBackend::new("default", "ws/default")
  let router = new_router(default, probe_factory(created))
  router.register("t-1", "opencode")
  router.register("t-2", "codebuddy")
  router.submit("t-1", "A")
  router.submit("t-2", "B")
  router.close()
  assert_true(default.closed.val)
  assert_true(created.val[0].closed.val)
  assert_true(created.val[1].closed.val)
  // Idempotent.
  router.close()
}

///|
/// A task target is internal: the northbound task event built from a record
/// with a non-empty target carries no `target` field. The model-side
/// `submit_plan` schema, in contrast, does expose it.
async test "target stays out of northbound task events" {
  let outbound : @aqueue.Queue[@protocol.ServerEvent?] = @aqueue.Queue(
    kind=Blocking(4),
  )
  let profile = TestProfile::new()
  let flow : SessionFlow = {
    outbound,
    session_id: "s-1",
    sched: @livesched.Scheduler::new(
      "s-1",
      4,
      false,
      profile as &@ports.ApplicationProfile,
      expose_goals=false,
    ),
    task_graph: false,
    plan_graph: false,
    planner: Planner::single(),
    profile: profile as &@ports.ApplicationProfile,
    router: None,
    plan_jobs: @aqueue.Queue(kind=Unbounded),
    task_seq: Ref(0),
    plan_timeout_ms: 1000,
    pending_goals: Ref(Map([])),
  }
  flow.sched.store.register_task(
    "t-1",
    "g-1",
    [],
    "",
    target="opencode",
    instruction="A",
  )
  flow.sched.task_updated(
    flow as &@livesched.EventSink,
    "t-1",
    "queued",
    "",
    "",
  )
  let event = outbound.get()
  let json = match event {
    Some(value) => @protocol.encode_server_event_string(value)
    _ => panic()
  }
  assert_false(json.contains("target"))
  let schema = tool_parameters(@ports.TaskTool::SubmitPlan).stringify()
  assert_true(schema.contains("target"))
}

///|
/// Force the scheduling order that used to hang: `next_event` enters before
/// any `submit` has run. The backend is bound at acceptance, so the event is
/// read from the target's queue instead of parking on the default one.
async test "next_event preceding submit still reads the registered target" {
  let created : Ref[Array[ProbeBackend]] = Ref([])
  let default = ProbeBackend::new("default", "ws/default")
  let router = new_router(default, probe_factory(created))
  router.register("t-1", "opencode")
  assert_eq(router.bound_task_count(), 1)

  created.val[0].emit(
    "t-1",
    @ports.BackendEvent::TextDelta(task_id="t-1", text="target-first"),
  )
  assert_eq(
    router.next_event("t-1"),
    Some(@ports.BackendEvent::TextDelta(task_id="t-1", text="target-first")),
  )
  // Submit runs late but must still use the same bound handle.
  router.submit("t-1", "A")
  assert_eq(created.val[0].submits.val, ["t-1"])
  assert_eq(default.submits.val, [])
  router.close()
}

///|
/// ACP request ids are per process ("p-1" in both children is normal). The
/// composite (task id, request id) key keeps the two answers apart and deletes
/// each route once used.
async test "duplicate request ids on two targets answer the right process" {
  let created : Ref[Array[ProbeBackend]] = Ref([])
  let default = ProbeBackend::new("default", "ws/default")
  let router = new_router(default, probe_factory(created))
  router.register("t-1", "opencode")
  router.register("t-2", "codebuddy")
  let first = @ports.BackendEvent::PermissionRequest(
    task_id="t-1",
    request_id="p-1",
    operation="edit",
    description="first",
  )
  let second = @ports.BackendEvent::PermissionRequest(
    task_id="t-2",
    request_id="p-1",
    operation="execute",
    description="second",
  )
  created.val[0].emit("t-1", first)
  created.val[1].emit("t-2", second)
  assert_eq(router.next_event("t-1"), Some(first))
  assert_eq(router.next_event("t-2"), Some(second))
  assert_eq(router.permission_route_count(), 2)

  router.respond_permission_for(
    "t-1",
    "p-1",
    @ports.PermissionDecision::AllowOnce,
  )
  router.respond_permission_for("t-2", "p-1", @ports.PermissionDecision::Deny)
  assert_eq(created.val[0].answers.val, [
    ("p-1", @ports.PermissionDecision::AllowOnce),
  ])
  assert_eq(created.val[1].answers.val, [
    ("p-1", @ports.PermissionDecision::Deny),
  ])
  assert_eq(router.permission_route_count(), 0)
  router.close()
}

///|
/// Terminal handling clears every per-task route without waiting for session
/// close, so a long session does not accumulate stale task/answer bindings.
async test "finish_task releases routes and answer bindings" {
  let created : Ref[Array[ProbeBackend]] = Ref([])
  let default = ProbeBackend::new("default", "ws/default")
  let router = new_router(default, probe_factory(created))
  router.register("t-1", "opencode")
  router.register("t-2", "codebuddy")
  assert_eq(router.route_count(), 2)
  assert_eq(router.bound_task_count(), 2)
  created.val[0].emit(
    "t-1",
    @ports.BackendEvent::PermissionRequest(
      task_id="t-1",
      request_id="p-1",
      operation="edit",
      description="d",
    ),
  )
  let _ = router.next_event("t-1")
  assert_eq(router.permission_route_count(), 1)
  // Answer deletes just that request; cancel drops the task's pending answers.
  router.respond_permission_for(
    "t-1",
    "p-1",
    @ports.PermissionDecision::AllowOnce,
  )
  assert_eq(router.permission_route_count(), 0)
  router.cancel("t-2")
  assert_eq(router.permission_route_count(), 0)
  // Terminal cleanup on both tasks, long before close.
  router.finish_task("t-1")
  router.finish_task("t-2")
  assert_eq(router.route_count(), 0)
  assert_eq(router.bound_task_count(), 0)
  assert_eq(router.permission_route_count(), 0)
  router.close()
}

///|
/// A session that is already closed never lazily creates another backend.
async test "register after close fails fast to the default backend" {
  let created : Ref[Array[ProbeBackend]] = Ref([])
  let default = ProbeBackend::new("default", "ws/default")
  let router = new_router(default, probe_factory(created))
  router.close()
  router.register("t-1", "opencode")
  assert_eq(created.val.length(), 0)
  assert_eq(router.backend_count(), 0)
  assert_eq(router.degradations.val, ["task=t-1 target=opencode reason=closed"])
  router.submit("t-1", "A")
  assert_eq(default.submits.val, ["t-1"])
}

///|
/// Northbound events carry no target. A sink records what the runner emits.
struct RoutingSink {
  events : Ref[Array[@protocol.ServerEvent]]
}

///|
impl @livesched.EventSink for RoutingSink with fn emit(self, event) {
  self.events.val.push(event)
}

///|
/// End-to-end through `tool_runner` (which calls the private
/// `handle_tool_call`), not just the facade: a routed task completes on the
/// target process, its northbound event has no `target`, and its routes are
/// released at the terminal state.
async test "routed task completes through tool_runner" {
  let created : Ref[Array[ProbeBackend]] = Ref([])
  let default = ProbeBackend::new("default", "ws/default")
  let router = new_router(default, probe_factory(created))
  router.register("t-1", "opencode")

  let profile = TestProfile::new()
  let sched = @livesched.Scheduler::new(
    "s-1",
    4,
    false,
    profile as &@ports.ApplicationProfile,
    expose_goals=false,
  )
  sched.store.register_task(
    "t-1",
    "g-1",
    [],
    "",
    target="opencode",
    instruction="A",
  )
  ignore(
    sched.try_submit({ task_id: "t-1", instruction: "A", target: "opencode", }),
  )
  let sink : RoutingSink = { events: Ref([]), }

  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      sched.tool_runner(
        sink as &@livesched.EventSink,
        router as &@ports.BackendPort,
      )
    }
    created.val[0].emit(
      "t-1",
      @ports.BackendEvent::TextDelta(task_id="t-1", text="routed-answer"),
    )
    created.val[0].emit("t-1", @ports.BackendEvent::Completed(task_id="t-1"))
    for ;; {
      let mut done = false
      for event in sink.events.val {
        match event {
          @protocol.ServerEvent::TaskUpdated(status~, ..) =>
            if status == "completed" {
              done = true
            }
          _ => ()
        }
      }
      if done {
        break
      }
      @async.sleep(2)
    }
  }

  assert_eq(created.val[0].submits.val, ["t-1"])
  assert_eq(default.submits.val, [])
  assert_eq(router.route_count(), 0)
  assert_eq(router.bound_task_count(), 0)
  assert_eq(router.permission_route_count(), 0)

  let mut terminal : @protocol.ServerEvent? = None
  for event in sink.events.val {
    match event {
      @protocol.ServerEvent::TaskUpdated(status="completed", ..) =>
        terminal = Some(event)
      _ => ()
    }
  }
  let json = match terminal {
    Some(value) => @protocol.encode_server_event_string(value)
    _ => panic()
  }
  assert_false(json.contains("target"))
  assert_true(json.contains("routed-answer"))
  router.close()
}
