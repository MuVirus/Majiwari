///|
/// Northbound events recorded in memory: scheduler tests need no socket.
struct RecordingSink {
  events : Ref[Array[@protocol.ServerEvent]]
}

///|
fn RecordingSink::new() -> RecordingSink {
  { events: Ref([]), }
}

///|
impl EventSink for RecordingSink with fn emit(self, event) {
  self.events.val.push(event)
}

///|
/// A backend double: it records submissions and the permission decisions the
/// scheduler sends back, the way the real ACP adapter does.
struct FakeBackend {
  submitted : Array[String]
  permissions : Array[(String, @ports.PermissionDecision)]
  cancelled : Array[String]
  closed : Ref[Bool]
}

///|
fn FakeBackend::new() -> FakeBackend {
  { submitted: [], permissions: [], cancelled: [], closed: Ref(false), }
}

///|
pub impl @ports.BackendPort for FakeBackend with fn warmup(_self) {

}

///|
pub impl @ports.BackendPort for FakeBackend with fn run(_self) {

}

///|
pub impl @ports.BackendPort for FakeBackend with fn submit(
  self,
  task_id,
  _instruction,
) {
  self.submitted.push(task_id)
}

///|
pub impl @ports.BackendPort for FakeBackend with fn cancel(self, task_id) {
  self.cancelled.push(task_id)
}

///|
pub impl @ports.BackendPort for FakeBackend with fn respond_tool(
  _self,
  _call_id,
  _output,
) {

}

///|
pub impl @ports.BackendPort for FakeBackend with fn respond_permission(
  self,
  request_id,
  decision,
) {
  self.permissions.push((request_id, decision))
}

///|
pub impl @ports.BackendPort for FakeBackend with fn next_event(_self, _task_id) {
  None
}

///|
pub impl @ports.BackendPort for FakeBackend with fn close(self) {
  self.closed.val = true
}

///|
async test "permission timeout resolves to deny" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  let backend = FakeBackend::new()
  let decision = sched.ask_permission(
    sink as &EventSink,
    "t-1",
    "p-1",
    "execute",
    "run moon test",
    timeout_ms=40,
  )
  (backend as &@ports.BackendPort).respond_permission("p-1", decision)
  assert_eq(decision, @ports.PermissionDecision::Deny)
  assert_eq(backend.permissions, [("p-1", @ports.PermissionDecision::Deny)])
  assert_eq(sink.events.val.length(), 2)
  match sink.events.val[0] {
    @protocol.ServerEvent::PermissionRequest(
      request_id~,
      task_id~,
      timeout_ms~,
      ..
    ) => {
      assert_eq(request_id, "p-1")
      assert_eq(task_id, "t-1")
      assert_eq(timeout_ms, 40)
    }
    _ => fail("expected a PermissionRequest")
  }
  match sink.events.val[1] {
    @protocol.ServerEvent::PermissionResolved(
      request_id~,
      decision~,
      source~,
      ..
    ) => {
      assert_eq(request_id, "p-1")
      assert_eq(decision, "deny")
      assert_eq(source, "timeout")
    }
    _ => fail("expected a PermissionResolved")
  }
}

///|
async test "a client answer resolves the pending permission" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  // The client can only answer after the prompt is on screen. Simulate that
  // state, then let the scheduler pick up the queued answer.
  sched.pending_permission.val = "p-1"
  assert_true(
    sched.answer("p-1", @ports.PermissionDecision::AllowOnce, "client"),
  )
  assert_false(sched.answer("p-2", @ports.PermissionDecision::Deny, "client"))
  let decision = sched.ask_permission(
    sink as &EventSink,
    "t-1",
    "p-1",
    "execute",
    "run moon test",
    timeout_ms=200,
  )
  assert_eq(decision, @ports.PermissionDecision::AllowOnce)
  assert_eq(sched.pending_permission_id(), "")
  match sink.events.val[1] {
    @protocol.ServerEvent::PermissionResolved(decision~, source~, ..) => {
      assert_eq(decision, "allow_once")
      assert_eq(source, "client")
    }
    _ => fail("expected a PermissionResolved")
  }
}

///|
async test "a client without the capability is denied by policy" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, false)
  let decision = sched.ask_permission(
    sink as &EventSink,
    "t-1",
    "p-1",
    "execute",
    "x",
  )
  assert_eq(decision, @ports.PermissionDecision::Deny)
  assert_eq(sink.events.val.length(), 1)
  match sink.events.val[0] {
    @protocol.ServerEvent::PermissionResolved(decision~, source~, ..) => {
      assert_eq(decision, "deny")
      assert_eq(source, "policy")
    }
    _ => fail("expected a PermissionResolved")
  }
}

///|
async test "a cancelled job is skipped and stays terminal" {
  let sched = test_scheduler("s-1", 4, true)
  let backend = FakeBackend::new()
  let _ = sched.try_submit({ task_id: "t-1", instruction: "x", target: "", })
  let _ = sched.store.task_store("t-1", "cancelled", "", "")
  sched.close_jobs()
  match sched.next_job() {
    Some(job) =>
      (backend as &@ports.BackendPort).submit(job.task_id, job.instruction)
    None => ()
  }
  assert_eq(backend.submitted, [])
  assert_true(sched.store.is_cancelled("t-1"))
  match sched.store.task_store("t-1", "completed", "late answer", "") {
    None => ()
    Some(_) => fail("a cancelled task must reject late updates")
  }
  assert_eq(sched.store.task_status("t-1"), Some("cancelled"))
}

///|
/// Acceptance metadata is stored beside the lifecycle state, so a task that
/// carries a goal still emits the same one `queued` update as before.
async test "acceptance metadata does not change the queued event shape" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  sched.store.register_task("t-1", "g-1", [], "")
  assert_true(
    sched.try_submit({ task_id: "t-2", instruction: "x", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "")
  sched.task_updated(sink as &EventSink, "t-2", "queued", "", "")
  assert_eq(sink.events.val.length(), 1)
  match sink.events.val[0] {
    @protocol.ServerEvent::TaskUpdated(task_id~, status~, text~, step~, ..) => {
      assert_eq(task_id, "t-2")
      assert_eq(status, "queued")
      assert_eq(text, "")
      assert_eq(step, "")
    }
    _ => fail("expected a queued task.updated")
  }
  match sched.store.tasks.val.get("t-2") {
    Some(record) => {
      assert_eq(record.goal_id, "g-1")
      assert_eq(record.depends_on, ["t-1"])
    }
    None => fail("the task must be registered")
  }
}

///|
async test "the task queue is bounded" {
  let sched = test_scheduler("s-1", 1, true)
  assert_true(
    sched.try_submit({ task_id: "t-1", instruction: "x", target: "", }),
  )
  assert_false(
    sched.try_submit({ task_id: "t-2", instruction: "y", target: "", }),
  )
  match sched.next_job() {
    Some(job) => assert_eq(job.task_id, "t-1")
    None => fail("the accepted job must be queued")
  }
  sched.close_jobs()
}

///|
/// `task_allow` is the caller-side task grant (gateway sets it on AllowTask /
/// AllowSession). With it set, resolve_permission resolves from policy: no
/// dialog, and it must not silently widen the grant to the whole session.
async test "resolve_permission reuses a task grant from policy" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  let backend = FakeBackend::new()
  let decision = sched.resolve_permission(
    sink as &EventSink,
    "t-1",
    "p-1",
    "execute",
    "run moon test",
    true,
  )
  (backend as &@ports.BackendPort).respond_permission("p-1", decision)
  assert_eq(decision, @ports.PermissionDecision::AllowOnce)
  assert_false(sched.session_allow.val)
  assert_eq(sched.pending_permission_id(), "")
  assert_eq(sink.events.val.length(), 1)
  match sink.events.val[0] {
    @protocol.ServerEvent::PermissionResolved(
      request_id~,
      decision~,
      source~,
      ..
    ) => {
      assert_eq(request_id, "p-1")
      assert_eq(decision, "allow_once")
      assert_eq(source, "policy")
    }
    _ => fail("expected a policy PermissionResolved")
  }
  assert_eq(backend.permissions, [("p-1", @ports.PermissionDecision::AllowOnce)])
}

///|
/// AllowTask is remembered by the caller, not by the Scheduler: it must not
/// set session_allow, and the next request with task_allow=true resolves from
/// policy as allow_once without another prompt.
async test "a task grant does not widen to the session" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  sched.pending_permission.val = "p-1"
  assert_true(
    sched.answer("p-1", @ports.PermissionDecision::AllowTask, "client"),
  )
  let first = sched.resolve_permission(
    sink as &EventSink,
    "t-1",
    "p-1",
    "execute",
    "first",
    false,
  )
  assert_eq(first, @ports.PermissionDecision::AllowTask)
  assert_false(sched.session_allow.val)
  let second = sched.resolve_permission(
    sink as &EventSink,
    "t-1",
    "p-2",
    "execute",
    "second",
    true,
  )
  assert_eq(second, @ports.PermissionDecision::AllowOnce)
  assert_false(sched.session_allow.val)
  assert_eq(sched.pending_permission_id(), "")
  assert_eq(sink.events.val.length(), 3)
  match sink.events.val[2] {
    @protocol.ServerEvent::PermissionResolved(
      request_id~,
      decision~,
      source~,
      ..
    ) => {
      assert_eq(request_id, "p-2")
      assert_eq(decision, "allow_once")
      assert_eq(source, "policy")
    }
    _ => fail("expected a policy PermissionResolved")
  }
}

///|
/// AllowSession sets session_allow in the Scheduler; a later task in the same
/// session is resolved from policy with no second prompt.
async test "a session grant is remembered for later tasks" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  let backend = FakeBackend::new()
  sched.pending_permission.val = "p-1"
  assert_true(
    sched.answer("p-1", @ports.PermissionDecision::AllowSession, "client"),
  )
  let first = sched.resolve_permission(
    sink as &EventSink,
    "t-1",
    "p-1",
    "execute",
    "first",
    false,
  )
  assert_eq(first, @ports.PermissionDecision::AllowSession)
  assert_true(sched.session_allow.val)
  assert_eq(sched.pending_permission_id(), "")
  assert_eq(sink.events.val.length(), 2)
  match sink.events.val[1] {
    @protocol.ServerEvent::PermissionResolved(decision~, source~, ..) => {
      assert_eq(decision, "allow_session")
      assert_eq(source, "client")
    }
    _ => fail("expected a PermissionResolved")
  }
  let second = sched.resolve_permission(
    sink as &EventSink,
    "t-2",
    "p-2",
    "execute",
    "second",
    false,
  )
  assert_eq(second, @ports.PermissionDecision::AllowSession)
  assert_eq(sched.pending_permission_id(), "")
  assert_eq(sink.events.val.length(), 3)
  match sink.events.val[2] {
    @protocol.ServerEvent::PermissionResolved(
      request_id~,
      decision~,
      source~,
      ..
    ) => {
      assert_eq(request_id, "p-2")
      assert_eq(decision, "allow_session")
      assert_eq(source, "policy")
    }
    _ => fail("expected a policy PermissionResolved")
  }
  (backend as &@ports.BackendPort).respond_permission("p-1", first)
  (backend as &@ports.BackendPort).respond_permission("p-2", second)
  assert_eq(backend.permissions, [
    ("p-1", @ports.PermissionDecision::AllowSession),
    ("p-2", @ports.PermissionDecision::AllowSession),
  ])
}

///|
/// A client rejection resolves to deny, clears pending, and reports source
/// "client" on the resolved event (the same source audit_permission writes).
async test "a client rejection denies and clears pending" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  let backend = FakeBackend::new()
  sched.pending_permission.val = "p-1"
  assert_true(sched.answer("p-1", @ports.PermissionDecision::Deny, "client"))
  let decision = sched.resolve_permission(
    sink as &EventSink,
    "t-1",
    "p-1",
    "execute",
    "x",
    false,
  )
  assert_eq(decision, @ports.PermissionDecision::Deny)
  assert_false(sched.session_allow.val)
  assert_eq(sched.pending_permission_id(), "")
  assert_eq(sink.events.val.length(), 2)
  match sink.events.val[1] {
    @protocol.ServerEvent::PermissionResolved(decision~, source~, ..) => {
      assert_eq(decision, "deny")
      assert_eq(source, "client")
    }
    _ => fail("expected a PermissionResolved")
  }
  (backend as &@ports.BackendPort).respond_permission("p-1", decision)
  assert_eq(backend.permissions, [("p-1", @ports.PermissionDecision::Deny)])
}

///|
/// A stale answer queued under a different request id must not approve the
/// prompt on screen: it resolves to deny with source "timeout", and pending
/// is cleared.
async test "a mismatched answer resolves to deny and clears pending" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  sched.pending_permission.val = "p-2"
  assert_true(
    sched.answer("p-2", @ports.PermissionDecision::AllowSession, "client"),
  )
  sched.pending_permission.val = "p-1"
  let decision = sched.ask_permission(
    sink as &EventSink,
    "t-1",
    "p-1",
    "execute",
    "x",
    timeout_ms=200,
  )
  assert_eq(decision, @ports.PermissionDecision::Deny)
  assert_eq(sched.pending_permission_id(), "")
  assert_eq(sink.events.val.length(), 2)
  match sink.events.val[1] {
    @protocol.ServerEvent::PermissionResolved(decision~, source~, ..) => {
      assert_eq(decision, "deny")
      assert_eq(source, "timeout")
    }
    _ => fail("expected a PermissionResolved")
  }
}

///|
/// Two concurrent tasks share one permission_lock: only the first prompt is
/// on screen. The second appears after the first is resolved, and pending is
/// empty once both answers are in.
async test "concurrent permission requests show one dialog at a time" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  @async.with_task_group() <| group => {
    let h1 = group.spawn(() => {
      sched.ask_permission(
        sink as &EventSink,
        "t-1",
        "p-1",
        "execute",
        "first",
        timeout_ms=2000,
      )
    })
    let h2 = group.spawn(() => {
      sched.ask_permission(
        sink as &EventSink,
        "t-2",
        "p-2",
        "execute",
        "second",
        timeout_ms=2000,
      )
    })
    // The prompts are raised from other tasks; poll rather than assume a fixed
    // delay, which is unreliable when the whole suite runs in parallel.
    for _ in 0..<200 {
      if sched.pending_permission_id() == "p-1" {
        break
      }
      @async.sleep(5)
    }
    assert_eq(sched.pending_permission_id(), "p-1")
    assert_eq(sink.events.val.length(), 1)
    assert_true(
      sched.answer("p-1", @ports.PermissionDecision::AllowOnce, "client"),
    )
    for _ in 0..<200 {
      if sched.pending_permission_id() == "p-2" {
        break
      }
      @async.sleep(5)
    }
    assert_eq(sched.pending_permission_id(), "p-2")
    assert_eq(sink.events.val.length(), 3)
    assert_true(sched.answer("p-2", @ports.PermissionDecision::Deny, "client"))
    assert_eq(h1.wait(), @ports.PermissionDecision::AllowOnce)
    assert_eq(h2.wait(), @ports.PermissionDecision::Deny)
  }
  assert_eq(sched.pending_permission_id(), "")
  assert_eq(sink.events.val.length(), 4)
  match sink.events.val[0] {
    @protocol.ServerEvent::PermissionRequest(request_id~, task_id~, ..) => {
      assert_eq(request_id, "p-1")
      assert_eq(task_id, "t-1")
    }
    _ => fail("expected the first PermissionRequest")
  }
  match sink.events.val[1] {
    @protocol.ServerEvent::PermissionResolved(request_id~, source~, ..) => {
      assert_eq(request_id, "p-1")
      assert_eq(source, "client")
    }
    _ => fail("expected the first PermissionResolved")
  }
  match sink.events.val[2] {
    @protocol.ServerEvent::PermissionRequest(request_id~, task_id~, ..) => {
      assert_eq(request_id, "p-2")
      assert_eq(task_id, "t-2")
    }
    _ => fail("expected the second PermissionRequest")
  }
  match sink.events.val[3] {
    @protocol.ServerEvent::PermissionResolved(request_id~, source~, ..) => {
      assert_eq(request_id, "p-2")
      assert_eq(source, "client")
    }
    _ => fail("expected the second PermissionResolved")
  }
}

///|
/// An interrupt drains the response the user just stopped. Only audio and
/// transcripts belong to that response; task state must survive or the client
/// UI stays on `running`, and a blocked node would lose its `blockedBy`.
test "drain drops audio and transcripts but keeps task state" {
  let audio = @protocol.ServerEvent::AudioDelta(
    session_id="s-1",
    data="x",
    format="pcm16",
    sample_rate=24000,
    channels=1,
  )
  let partial = @protocol.ServerEvent::TranscriptPartial(
    session_id="s-1",
    role="assistant",
    text="partial",
  )
  let final_text = @protocol.ServerEvent::TranscriptFinal(
    session_id="s-1",
    role="assistant",
    text="final",
  )
  assert_false(keep_on_drain(audio))
  assert_false(keep_on_drain(partial))
  assert_false(keep_on_drain(final_text))
  for status in ["completed", "failed", "cancelled", "blocked"] {
    assert_true(
      keep_on_drain(
        @protocol.ServerEvent::TaskUpdated(
          session_id="s-1",
          task_id="t-1",
          status~,
          text="",
          step="",
          goal_id="",
          depends_on=[],
          blocked_by=[],
          result_ref="",
          plan_step_id="",
        ),
      ),
    )
  }
  for status in ["queued", "running"] {
    assert_false(
      keep_on_drain(
        @protocol.ServerEvent::TaskUpdated(
          session_id="s-1",
          task_id="t-1",
          status~,
          text="",
          step="",
          goal_id="",
          depends_on=[],
          blocked_by=[],
          result_ref="",
          plan_step_id="",
        ),
      ),
    )
  }
  assert_true(
    keep_on_drain(
      @protocol.ServerEvent::PlaybackClear(
        session_id="s-1",
        reason="client_interrupt",
      ),
    ),
  )
}

///|
/// Whitebox check of the whole fix: the terminal `task.updated` is emitted to
/// the sink, survives the interrupt filter, and its state is kept in the store
/// so status queries still report it.
async test "terminal task.updated survives an interrupt drain" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  sched.task_updated(sink as &EventSink, "t-1", "queued", "", "")
  sched.task_updated(sink as &EventSink, "t-1", "running", "", "")
  sched.task_updated(sink as &EventSink, "t-1", "completed", "done", "")
  assert_eq(sink.events.val.length(), 3)
  let kept = sink.events.val.filter(event => keep_on_drain(event))
  assert_eq(kept.length(), 1)
  match kept[0] {
    @protocol.ServerEvent::TaskUpdated(status~, text~, ..) => {
      assert_eq(status, "completed")
      assert_eq(text, "done")
    }
    _ => fail("expected the terminal task.updated to survive")
  }
  assert_eq(sched.store.task_status("t-1"), Some("completed"))
}

///|
/// `blocked` is the only event carrying `blockedBy`, so an interrupt must not
/// drop it: the waiting node would vanish from the plan graph even though it
/// still sits in the task table.
async test "a blocked task.updated survives an interrupt drain" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  sched.task_updated(sink as &EventSink, "t-2", "blocked", "", "")
  let kept = sink.events.val.filter(event => keep_on_drain(event))
  assert_eq(kept.length(), 1)
  match kept[0] {
    @protocol.ServerEvent::TaskUpdated(status~, blocked_by~, ..) => {
      assert_eq(status, "blocked")
      assert_eq(blocked_by, ["t-1"])
    }
    _ => fail("expected the blocked task.updated to survive")
  }
  assert_eq(sched.store.task_status("t-2"), Some("blocked"))
}

///|
/// An interrupt drops stale progress notes but keeps a queued result, and the
/// shutdown sentinel still ends the announcer.
async test "an interrupt clears progress announcements but keeps results" {
  let sched = test_scheduler("s-1", 4, true)
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Progress, text: "still working", }),
  )
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Result, text: "done", }),
  )
  sched.clear_progress_announcements()
  assert_eq(sched.next_announcement(), Some("done"))
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Progress, text: "stale", }),
  )
  sched.announcements.put(None)
  sched.clear_progress_announcements()
  assert_eq(sched.next_announcement(), None)
}

///|
/// A plan note queued after a result still dequeues first: the model must see
/// the plan before it narrates the outcome.
async test "a plan note is taken before a queued result" {
  let sched = test_scheduler("s-1", 4, true)
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Result, text: "done", }),
  )
  sched.announce_plan("plan text")
  assert_eq(sched.next_announcement(), Some("plan text"))
  assert_eq(sched.next_announcement(), Some("done"))
}

///|
/// The announcement queue preserves typed kinds: equal kinds merge in order,
/// plans keep jumping ahead, and an interrupt drops only progress.
async test "typed announcement kinds classify merge and clear" {
  let sched = test_scheduler("s-1", 4, true)
  sched.announce_plan("plan text")
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Progress, text: "p-1", }),
  )
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Progress, text: "p-2", }),
  )
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Result, text: "r-1", }),
  )
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Progress, text: "p-late", }),
  )
  match sched.take_announcement() {
    Some(announcement) => {
      assert_eq(announcement.kind, @ports.AnnouncementKind::Plan)
      assert_eq(announcement.text, "plan text")
    }
    None => fail("the plan should come first")
  }
  match sched.take_announcement() {
    Some(announcement) => {
      assert_eq(announcement.kind, @ports.AnnouncementKind::Progress)
      assert_eq(announcement.text, "p-1\n\np-2")
    }
    None => fail("progress should merge and stay typed")
  }
  // A result followed by a later progress of a different kind does not merge;
  // the kind boundary keeps them separate.
  match sched.take_announcement() {
    Some(announcement) => {
      assert_eq(announcement.kind, @ports.AnnouncementKind::Result)
      assert_eq(announcement.text, "r-1")
    }
    None => fail("the result should stay its own kind")
  }
  match sched.take_announcement() {
    Some(announcement) => {
      assert_eq(announcement.kind, @ports.AnnouncementKind::Progress)
      assert_eq(announcement.text, "p-late")
    }
    None => fail("the late progress should be kept")
  }
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Progress, text: "stale", }),
  )
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Result, text: "done", }),
  )
  sched.announce_plan("plan kept")
  sched.clear_progress_announcements()
  match sched.take_announcement() {
    Some(announcement) => {
      assert_eq(announcement.kind, @ports.AnnouncementKind::Plan)
      assert_eq(announcement.text, "plan kept")
    }
    None => fail("a plan survives an interrupt clear")
  }
  match sched.take_announcement() {
    Some(announcement) => {
      assert_eq(announcement.kind, @ports.AnnouncementKind::Result)
      assert_eq(announcement.text, "done")
    }
    None => fail("a result survives an interrupt clear")
  }
}

///|
/// Cancelling a running task closes its open permission prompt instead of
/// leaving the dialog up for the timeout. The runner wakes with `deny`, the
/// closing event carries `source = "cancelled"`, and the lock is free for the
/// next task.
async test "cancelling a running task settles its pending permission" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  sched.store.register_task("t-1", "", [], "")
  sched.task_updated(sink as &EventSink, "t-1", "running", "", "")
  @async.with_task_group() <| group => {
    let pending = group.spawn(() => {
      sched.ask_permission(
        sink as &EventSink,
        "t-1",
        "p-1",
        "execute",
        "run moon test",
        timeout_ms=5000,
      )
    })
    @async.sleep(30)
    assert_eq(sched.pending_permission_id(), "p-1")
    ignore(sched.cancel_json(sink as &EventSink, None, "{\"task_id\":\"t-1\"}"))
    assert_eq(sched.pending_permission_id(), "")
    assert_eq(pending.wait(), @ports.PermissionDecision::Deny)
  }
  // The cancelled prompt was closed northbound as a deny caused by the cancel.
  let mut settled = false
  for event in sink.events.val {
    match event {
      @protocol.ServerEvent::PermissionResolved(
        request_id~,
        decision~,
        source~,
        ..
      ) =>
        if request_id == "p-1" && decision == "deny" && source == "cancelled" {
          settled = true
        }
      _ => ()
    }
  }
  assert_true(settled)
  // permission_lock is released: another task can ask and be answered.
  @async.with_task_group() <| group => {
    let next = group.spawn(() => {
      sched.ask_permission(
        sink as &EventSink,
        "t-2",
        "p-2",
        "execute",
        "second",
        timeout_ms=2000,
      )
    })
    @async.sleep(30)
    assert_eq(sched.pending_permission_id(), "p-2")
    assert_true(
      sched.answer("p-2", @ports.PermissionDecision::AllowOnce, "client"),
    )
    assert_eq(next.wait(), @ports.PermissionDecision::AllowOnce)
  }
  assert_eq(sched.pending_permission_id(), "")
}

///|
/// A task cancelled while it waits for `permission_lock` must not put a stale
/// prompt on screen once it gets the lock.
async test "a task cancelled while waiting for the lock never prompts" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  sched.store.register_task("t-1", "", [], "")
  sched.store.register_task("t-2", "", [], "")
  sched.task_updated(sink as &EventSink, "t-1", "running", "", "")
  sched.task_updated(sink as &EventSink, "t-2", "running", "", "")
  @async.with_task_group() <| group => {
    let first = group.spawn(() => {
      sched.ask_permission(
        sink as &EventSink,
        "t-1",
        "p-1",
        "execute",
        "first",
        timeout_ms=5000,
      )
    })
    @async.sleep(30)
    let second = group.spawn(() => {
      sched.ask_permission(
        sink as &EventSink,
        "t-2",
        "p-2",
        "execute",
        "second",
        timeout_ms=5000,
      )
    })
    @async.sleep(30)
    assert_eq(sched.pending_permission_id(), "p-1")
    // Cancel the waiting task, then the one holding the dialog.
    ignore(sched.cancel_json(sink as &EventSink, None, "{\"task_id\":\"t-2\"}"))
    ignore(sched.cancel_json(sink as &EventSink, None, "{\"task_id\":\"t-1\"}"))
    assert_eq(first.wait(), @ports.PermissionDecision::Deny)
    assert_eq(second.wait(), @ports.PermissionDecision::Deny)
  }
  assert_eq(sched.pending_permission_id(), "")
  let mut prompted_second = false
  for event in sink.events.val {
    match event {
      @protocol.ServerEvent::PermissionRequest(request_id~, ..) =>
        if request_id == "p-2" {
          prompted_second = true
        }
      _ => ()
    }
  }
  assert_false(prompted_second)
}

///|
/// A dependent task is a `blocked` pre-queue state: it reserves an admission
/// slot but no runner, and only becomes `queued` after every prerequisite
/// completes.
async test "a blocked task waits for its prerequisite" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  assert_true(
    sched.try_submit({ task_id: "t-1", instruction: "first", target: "", }),
  )
  sched.store.register_task("t-1", "g-1", [], "")
  sched.task_updated(sink as &EventSink, "t-1", "queued", "", "")
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  sched.task_updated(sink as &EventSink, "t-2", "blocked", "", "")
  assert_eq(sched.store.task_status("t-2"), Some("blocked"))
  // Only the prerequisite is reachable by a runner.
  match sched.next_job() {
    Some(job) => assert_eq(job.task_id, "t-1")
    None => fail("the prerequisite must be queued")
  }
  let extra = sched.jobs.try_get() catch { _ => None }
  match extra {
    None => ()
    Some(_) => fail("a blocked task must not enter the runner queue")
  }
  // Completing the prerequisite promotes and injects the upstream result.
  sched.task_updated(sink as &EventSink, "t-1", "completed", "first done", "")
  assert_eq(sched.store.task_status("t-2"), Some("queued"))
  match sched.next_job() {
    Some(job) => {
      assert_true(job.instruction.contains("t-1"))
      assert_true(job.instruction.contains("first done"))
      assert_true(job.instruction.contains("task:t-1"))
      assert_true(job.instruction.contains("second"))
    }
    None => fail("the promoted task must reach the runner queue")
  }
}

///|
async test "a failed prerequisite cancels direct and indirect downstream tasks" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  assert_true(
    sched.try_submit({ task_id: "t-1", instruction: "first", target: "", }),
  )
  sched.store.register_task("t-1", "g-1", [], "")
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  assert_true(
    sched.try_block({ task_id: "t-3", instruction: "third", target: "", }),
  )
  sched.store.register_task("t-3", "g-1", ["t-2"], "", status="blocked")
  // An independent branch must keep its own state.
  assert_true(
    sched.try_submit({ task_id: "t-4", instruction: "other", target: "", }),
  )
  sched.store.register_task("t-4", "g-2", [], "")
  sched.task_updated(sink as &EventSink, "t-1", "failed", "boom", "")
  assert_eq(sched.store.task_status("t-1"), Some("failed"))
  assert_eq(sched.store.task_status("t-2"), Some("cancelled"))
  assert_eq(sched.store.task_status("t-3"), Some("cancelled"))
  assert_eq(sched.store.task_status("t-4"), Some("queued"))
  assert_eq(sched.blocked.val.length(), 0)
}

///|
async test "cancelling a blocked task's prerequisite cascades cancellation" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  assert_true(
    sched.try_submit({ task_id: "t-1", instruction: "first", target: "", }),
  )
  sched.store.register_task("t-1", "g-1", [], "")
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  let result = sched.cancel_json(
    sink as &EventSink,
    None,
    "{\"task_id\":\"t-1\"}",
  )
  assert_true(result.contains("\"status\":\"ok\""))
  assert_eq(sched.store.task_status("t-1"), Some("cancelled"))
  assert_eq(sched.store.task_status("t-2"), Some("cancelled"))
  assert_eq(sched.blocked.val.length(), 0)
}

///|
async test "injection only uses the task's own prerequisites" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  // An unrelated branch completes first; its result must never leak into t-2.
  assert_true(
    sched.try_submit({ task_id: "t-9", instruction: "other", target: "", }),
  )
  sched.store.register_task("t-9", "g-1", [], "")
  sched.task_updated(sink as &EventSink, "t-9", "completed", "other result", "")
  // Consume the unrelated queued job so the next runner call is the promoted
  // dependent.
  match sched.next_job() {
    Some(job) => assert_eq(job.task_id, "t-9")
    None => fail("the unrelated job must be queued")
  }
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  sched.store.register_task("t-1", "g-1", [], "")
  sched.task_updated(
    sink as &EventSink,
    "t-1",
    "completed",
    "upstream result",
    "",
  )
  match sched.next_job() {
    Some(job) => {
      assert_true(job.instruction.contains("upstream result"))
      assert_false(job.instruction.contains("other result"))
    }
    None => fail("the dependent task must be promoted")
  }
}

///|
async test "injection truncates a long upstream summary and keeps the reference" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  let long = "x".repeat(2000)
  sched.store.register_task("t-1", "g-1", [], "")
  sched.task_updated(sink as &EventSink, "t-1", "completed", long, "")
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  sched.task_updated(sink as &EventSink, "t-1", "completed", long, "")
  match sched.next_job() {
    Some(job) => {
      assert_true(job.instruction.contains("task:t-1"))
      assert_true(job.instruction.contains("…"))
      assert_true(job.instruction.contains("second"))
      assert_true(
        job.instruction.length() <= injection_limit + "second".length(),
      )
    }
    None => fail("the dependent task must be promoted")
  }
}

///|
/// Safety net below the gateway: if a task somehow enters `blocked` while a
/// prerequisite is already terminal, its first `blocked` update cancels it
/// immediately instead of waiting for an event that already happened.
async test "a blocked task cancels itself when a prerequisite is already terminal" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  sched.store.register_task("t-1", "g-1", [], "", status="cancelled")
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  sched.task_updated(sink as &EventSink, "t-2", "blocked", "", "")
  assert_eq(sched.store.task_status("t-2"), Some("cancelled"))
  assert_eq(sched.blocked.val.length(), 0)
}

///|
async test "result_ref points at the completed result" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  sched.store.register_task("t-1", "g-1", [], "")
  sched.task_updated(sink as &EventSink, "t-1", "completed", "done", "")
  match sched.store.tasks.val.get("t-1") {
    Some(record) => assert_eq(record.result_ref, "task:t-1")
    None => fail("the task must be stored")
  }
}

///|
async test "cancel all counts a blocked task and its cascaded downstream" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 8, true)
  assert_true(
    sched.try_submit({ task_id: "t-1", instruction: "first", target: "", }),
  )
  sched.store.register_task("t-1", "g-1", [], "")
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  assert_true(
    sched.try_block({ task_id: "t-3", instruction: "third", target: "", }),
  )
  sched.store.register_task("t-3", "g-1", ["t-2"], "", status="blocked")
  let result = sched.cancel_json(sink as &EventSink, None, "{\"all\":true}")
  match @json.parse(result) {
    Json::Object(map) => {
      assert_eq(map.get("status"), Some(Json::string("ok")))
      match map.get("cancelled") {
        Some(Json::Array(items)) => assert_eq(items.length(), 3)
        _ => fail("cancelled must be an array")
      }
      assert_eq(
        map.get("message"),
        Some(Json::string("已取消 3 项任务。")),
      )
    }
    _ => fail("cancel_json must return an object")
  }
  assert_eq(sched.store.task_status("t-3"), Some("cancelled"))
  assert_eq(sched.blocked.val.length(), 0)
}

///|
async test "cancelling a blocked task releases its admission slot" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 1, true)
  sched.store.register_task("t-0", "g-1", [], "")
  assert_true(
    sched.try_block({ task_id: "t-1", instruction: "first", target: "", }),
  )
  sched.store.register_task("t-1", "g-1", ["t-0"], "", status="blocked")
  assert_false(
    sched.try_submit({ task_id: "t-2", instruction: "second", target: "", }),
  )
  let result = sched.cancel_json(
    sink as &EventSink,
    None,
    "{\"task_id\":\"t-1\"}",
  )
  assert_true(result.contains("\"status\":\"ok\""))
  assert_eq(sched.blocked.val.length(), 0)
  assert_true(
    sched.try_submit({ task_id: "t-2", instruction: "second", target: "", }),
  )
}

///|
async test "one completed prerequisite promotes all its dependents" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 8, true)
  assert_true(
    sched.try_submit({ task_id: "t-1", instruction: "first", target: "", }),
  )
  sched.store.register_task("t-1", "g-1", [], "")
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  assert_true(
    sched.try_block({ task_id: "t-3", instruction: "third", target: "", }),
  )
  sched.store.register_task("t-3", "g-1", ["t-1"], "", status="blocked")
  sched.task_updated(sink as &EventSink, "t-1", "completed", "first done", "")
  assert_eq(sched.store.task_status("t-2"), Some("queued"))
  assert_eq(sched.store.task_status("t-3"), Some("queued"))
  assert_eq(sched.blocked.val.length(), 0)
}

///|
async test "a running sibling survives a failed prerequisite" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 8, true)
  assert_true(
    sched.try_submit({ task_id: "t-1", instruction: "first", target: "", }),
  )
  sched.store.register_task("t-1", "g-1", [], "")
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  assert_true(
    sched.try_submit({ task_id: "t-3", instruction: "sibling", target: "", }),
  )
  sched.store.register_task("t-3", "g-2", [], "")
  sched.task_updated(sink as &EventSink, "t-3", "running", "", "")
  sched.task_updated(sink as &EventSink, "t-1", "failed", "boom", "")
  assert_eq(sched.store.task_status("t-2"), Some("cancelled"))
  assert_eq(sched.store.task_status("t-3"), Some("running"))
}

///|
async test "a cascaded cancel writes a summary that names the vanished prerequisite" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  assert_true(
    sched.try_submit({ task_id: "t-1", instruction: "first", target: "", }),
  )
  sched.store.register_task("t-1", "g-1", [], "")
  assert_true(
    sched.try_block({ task_id: "t-2", instruction: "second", target: "", }),
  )
  sched.store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  let result = sched.cancel_json(
    sink as &EventSink,
    None,
    "{\"task_id\":\"t-1\"}",
  )
  assert_true(result.contains("\"status\":\"ok\""))
  match sched.store.tasks.val.get("t-2") {
    Some(record) => {
      assert_eq(record.status, "cancelled")
      assert_eq(record.cancel_mode, "graceful")
      assert_true(record.cancel_reason.contains("prerequisite"))
      assert_true(record.text.contains("已取消"))
      assert_true(record.text.contains("不是完成"))
      assert_true(record.text.contains("剩余"))
      assert_true(
        record.text.contains("等待前置") ||
        record.text.contains("已中断"),
      )
    }
    None => fail("the cascaded task must remain archived")
  }
}

///|
async test "forced cancel seals at once, keeps the backend usable and never announces" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  let backend = FakeBackend::new()
  sched.store.register_task("t-1", "g-1", [], "")
  let _ = sched.store.task_store("t-1", "running", "partial", "动作")
  let backend_ref : &@ports.BackendPort? = Some(backend as &@ports.BackendPort)
  let result = sched.cancel_json(
    sink as &EventSink,
    backend_ref,
    "{\"task_id\":\"t-1\",\"force\":true}",
  )
  assert_true(result.contains("\"status\":\"ok\""))
  assert_true(result.contains("已强制取消"))
  assert_false(result.contains("销毁"))
  assert_true(result.contains("残留未知"))
  assert_true(result.contains("\"cancelMode\":\"forced\""))
  // A stop request is sent, but the session backend is not closed.
  assert_false(backend.closed.val)
  assert_eq(backend.cancelled, ["t-1"])
  match sched.store.tasks.val.get("t-1") {
    Some(record) => {
      assert_eq(record.cancel_mode, "forced")
      assert_true(record.scene_sealed)
      assert_eq(record.scene_text, "partial")
      assert_true(record.text.contains("残留未知"))
      assert_false(record.text.contains("任务已完成"))
    }
    None => fail("the cancelled task must remain archived")
  }
  // Cancellation is never announced (see the gateway integration test), and
  // only status queries read the snapshot.
  // The same backend still accepts a new task in this session.
  (backend as &@ports.BackendPort).submit("t-2", "next")
  assert_eq(backend.submitted, ["t-2"])
  assert_false(backend.closed.val)
}

///|
async test "graceful cancel asks the backend to stop and seals the scene at once" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true)
  let backend = FakeBackend::new()
  sched.store.register_task("t-1", "g-1", [], "")
  let _ = sched.store.task_store("t-1", "running", "partial", "动作")
  let backend_ref : &@ports.BackendPort? = Some(backend as &@ports.BackendPort)
  let result = sched.cancel_json(
    sink as &EventSink,
    backend_ref,
    "{\"task_id\":\"t-1\"}",
  )
  assert_true(result.contains("\"status\":\"ok\""))
  assert_true(result.contains("\"cancelMode\":\"graceful\""))
  assert_eq(backend.cancelled, ["t-1"])
  assert_false(backend.closed.val)
  match sched.store.tasks.val.get("t-1") {
    Some(record) => {
      assert_eq(record.scene_text, "partial")
      assert_true(record.text.contains("不是完成"))
      assert_true(record.scene_sealed)
    }
    None => fail("the gracefully cancelled task must remain archived")
  }
  // A late text event drains through `task_progress` -> `task_store`, which
  // rejects cancelled records. The sealed scene must not change.
  sched.task_progress("t-1", "late answer", "收尾")
  match sched.store.tasks.val.get("t-1") {
    Some(record) => {
      assert_eq(record.scene_text, "partial")
      assert_false(record.text.contains("late answer"))
      assert_eq(record.step, "动作")
    }
    None => fail("the record must remain")
  }
}

///|
/// A backend that never answers. `next_event` parks forever, which is how a
/// stalled agent looks to the kernel: the prompt was accepted and nothing else
/// ever arrives.
struct SilentBackend {
  cancelled : Ref[Array[String]]
  closed : Ref[Bool]
}

///|
fn SilentBackend::new() -> SilentBackend {
  { cancelled: Ref([]), closed: Ref(false), }
}

///|
pub impl @ports.BackendPort for SilentBackend with fn warmup(_self) {

}

///|
pub impl @ports.BackendPort for SilentBackend with fn run(_self) {

}

///|
pub impl @ports.BackendPort for SilentBackend with fn submit(
  _self,
  _task_id,
  _instruction,
) {

}

///|
pub impl @ports.BackendPort for SilentBackend with fn cancel(self, task_id) {
  self.cancelled.val.push(task_id)
}

///|
pub impl @ports.BackendPort for SilentBackend with fn respond_tool(
  _self,
  _call_id,
  _output,
) {

}

///|
pub impl @ports.BackendPort for SilentBackend with fn respond_permission(
  _self,
  _request_id,
  _decision,
) {

}

///|
pub impl @ports.BackendPort for SilentBackend with fn next_event(
  _self,
  _task_id,
) {
  @async.sleep(60000)
  None
}

///|
pub impl @ports.BackendPort for SilentBackend with fn close(self) {
  self.closed.val = true
}

///|
/// A stalled agent must not leave the task `running` forever: after the silence
/// bound the kernel fails it, announces why, and asks the agent to stop.
async test "a silent agent is failed after the silence bound and told to stop" {
  let sink = RecordingSink::new()
  let sched = test_scheduler("s-1", 4, true, task_silence_ms=40)
  let backend = SilentBackend::new()
  sched.store.register_task("t-1", "g-1", [], "weather", instruction="weather")
  assert_true(
    sched.try_submit({ task_id: "t-1", instruction: "weather", target: "", }),
  )
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      sched.tool_runner(sink as &EventSink, backend as &@ports.BackendPort)
    }
    let mut tries = 0
    while sched.store.task_status("t-1") != Some("failed") && tries < 400 {
      @async.sleep(5)
      tries = tries + 1
    }
    sched.close_jobs()
  }
  assert_eq(sched.store.task_status("t-1"), Some("failed"))
  assert_eq(backend.cancelled.val, ["t-1"])
  let announcement = @async.with_timeout_opt(200, () => {
    sched.take_announcement()
  })
  match announcement {
    Some(Some(value)) => assert_eq(value.kind, @ports.AnnouncementKind::Result)
    _ => fail("the stalled task must announce its failure")
  }
}
