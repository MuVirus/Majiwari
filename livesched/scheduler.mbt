///|
/// Where the scheduler sends northbound events. gateway injects a writer that
/// puts into its WebSocket outbound queue; tests inject an in-memory recorder.
/// The scheduler never imports gateway or touches a socket itself.
pub(open) trait EventSink {
  async fn emit(Self, event : @protocol.ServerEvent) -> Unit
}

///|
/// One accepted `delegate_task`, waiting for a free task runner.
pub(all) struct TaskJob {
  task_id : String
  instruction : String
}

///|
/// A client answer to one `permission.request`.
pub(all) struct PermissionAnswer {
  request_id : String
  decision : @ports.PermissionDecision
  /// `client`, `timeout`, `policy`, or `cancelled`.
  source : String
}

///|
/// How long the scheduler waits for a client answer before treating a
/// permission request as denied.
pub let permission_timeout_ms : Int32 = 60000

///|
/// Session-scoped scheduling state: task store, task queue and permission
/// arbitration. It owns no transport; northbound events go through an
/// injected `EventSink`.
pub(all) struct Scheduler {
  session_id : String
  store : TaskStore
  jobs : @aqueue.Queue[TaskJob?]
  answers : @aqueue.Queue[PermissionAnswer]
  /// The request id the gateway is waiting on, or "" when none.
  pending_permission : Ref[String]
  /// Serializes permission prompts: one dialog at a time, a second task that
  /// needs approval waits here while the first prompt is on screen.
  permission_lock : @async.Mutex
  /// Set once the client allows everything for the rest of the session.
  session_allow : Ref[Bool]
  /// A client that did not negotiate `realtime.permission` is denied by policy
  /// instead of waiting on the timeout.
  can_ask : Bool
  /// Running tasks whose `text` or `step` changed since the last flush.
  dirty : Ref[Map[String, Bool]]
  /// Texts waiting to be injected into the voice conversation: task results
  /// and periodic progress notes, serialized and merged by the announcer.
  announcements : @aqueue.Queue[String?]
}

///|
pub fn Scheduler::new(
  session_id : String,
  task_capacity : Int32,
  can_ask : Bool,
) -> Scheduler {
  {
    session_id,
    store: TaskStore::new(),
    jobs: @aqueue.Queue(kind=Blocking(task_capacity)),
    answers: @aqueue.Queue(kind=Blocking(4)),
    pending_permission: Ref(""),
    permission_lock: @async.Mutex(),
    session_allow: Ref(false),
    can_ask,
    dirty: Ref(Map([])),
    announcements: @aqueue.Queue(kind=Blocking(64)),
  }
}

///|
/// Accept a task without blocking the realtime reader. Returns `false` when
/// the queue is full, so the caller can tell the model to wait or cancel.
pub fn Scheduler::try_submit(self : Scheduler, job : TaskJob) -> Bool {
  self.jobs.try_put(Some(job)) catch {
    _ => false
  }
}

///|
/// Wake every waiting runner at session shutdown.
pub async fn Scheduler::close_jobs(self : Scheduler) -> Unit {
  self.jobs.put(None)
}

///|
/// Take the next task to run. A task cancelled while queued is already
/// terminal: it is skipped here and never reaches a backend.
pub async fn Scheduler::next_job(self : Scheduler) -> TaskJob? {
  for ;; {
    match self.jobs.get() {
      None => return None
      Some(job) =>
        if self.store.is_cancelled(job.task_id) {
          continue
        } else {
          return Some(job)
        }
    }
  }
}

///|
/// Record a client answer. Returns `false` when no request with that id is
/// pending, so the caller can report the same error it reports today without
/// letting a stale answer approve anything.
pub async fn Scheduler::answer(
  self : Scheduler,
  request_id : String,
  decision : @ports.PermissionDecision,
  source : String,
) -> Bool {
  if self.pending_permission.val != request_id {
    return false
  }
  self.answers.put({ request_id, decision, source, })
  true
}

///|
/// The request id currently on screen, or "" when no prompt is pending.
pub fn Scheduler::pending_permission_id(self : Scheduler) -> String {
  self.pending_permission.val
}

///|
/// Serializes audit writes. The async stdio writer is not reentrant, and one
/// process can host several sessions.
let audit_lock : @async.Mutex = @async.Mutex()

///|
/// One audit line per permission decision.
///
/// Writes to stderr unbuffered so the line survives a redirected log and a
/// later kill. Deliberately excludes the description: it is agent-authored
/// text that may echo commands or file contents.
async fn audit_permission(
  session_id : String,
  task_id : String,
  request_id : String,
  operation : String,
  decision : @ports.PermissionDecision,
  source : String,
) -> Unit {
  let line = "[audit] permission session=" +
    session_id +
    " task=" +
    task_id +
    " request=" +
    request_id +
    " operation=" +
    operation +
    " decision=" +
    decision.to_token() +
    " source=" +
    source +
    "\n"
  audit_lock.acquire()
  defer audit_lock.release()
  @stdio.stderr.write(@utf8.encode(line)) catch {
    _ => ()
  }
}

///|
/// Ask the client for permission and wait for an answer or the timeout.
/// Timeout and a mismatched answer both resolve to `deny`.
pub async fn Scheduler::ask_permission(
  self : Scheduler,
  sink : &EventSink,
  task_id : String,
  request_id : String,
  operation : String,
  description : String,
  timeout_ms~ : Int32 = permission_timeout_ms,
) -> @ports.PermissionDecision {
  if !self.can_ask {
    // No permission capability was negotiated, so asking would hang on the
    // timeout. Deny and tell the client why.
    sink.emit(
      @protocol.ServerEvent::PermissionResolved(
        session_id=self.session_id,
        request_id~,
        decision="deny",
        source="policy",
      ),
    )
    audit_permission(
      self.session_id,
      task_id,
      request_id,
      operation,
      @ports.PermissionDecision::Deny,
      "policy",
    )
    return @ports.PermissionDecision::Deny
  }
  // One dialog at a time: a second task that needs approval waits here while
  // the first prompt is on screen. Everything else about both tasks keeps
  // running.
  self.permission_lock.acquire()
  defer self.permission_lock.release()
  self.pending_permission.val = request_id
  sink.emit(
    @protocol.ServerEvent::PermissionRequest(
      session_id=self.session_id,
      request_id~,
      task_id~,
      operation~,
      description~,
      timeout_ms~,
    ),
  )
  let answer = try
    @async.with_timeout_opt(timeout_ms) <| () => { self.answers.get() }
  catch {
    _ => None
  }
  self.pending_permission.val = ""
  let (decision, source) = match answer {
    Some(answer) =>
      if answer.request_id == request_id {
        (answer.decision, answer.source)
      } else {
        (@ports.PermissionDecision::Deny, "timeout")
      }
    None => (@ports.PermissionDecision::Deny, "timeout")
  }
  sink.emit(
    @protocol.ServerEvent::PermissionResolved(
      session_id=self.session_id,
      request_id~,
      decision=decision.to_token(),
      source~,
    ),
  )
  audit_permission(
    self.session_id,
    task_id,
    request_id,
    operation,
    decision,
    source,
  )
  decision
}

///|
/// Decide one `PermissionRequest` for a running task.
///
/// A remembered task/session grant is resolved from policy without a prompt;
/// otherwise the client is asked. A session grant is remembered here, and the
/// caller still records a task grant via its own `task_allow` flag.
pub async fn Scheduler::resolve_permission(
  self : Scheduler,
  sink : &EventSink,
  task_id : String,
  request_id : String,
  operation : String,
  description : String,
  task_allow : Bool,
) -> @ports.PermissionDecision {
  let inherited = if self.session_allow.val {
    Some(@ports.PermissionDecision::AllowSession)
  } else if task_allow {
    Some(@ports.PermissionDecision::AllowOnce)
  } else {
    None
  }
  let decision = match inherited {
    Some(value) => {
      sink.emit(
        @protocol.ServerEvent::PermissionResolved(
          session_id=self.session_id,
          request_id~,
          decision=value.to_token(),
          source="policy",
        ),
      )
      audit_permission(
        self.session_id,
        task_id,
        request_id,
        operation,
        value,
        "policy",
      )
      value
    }
    None =>
      self.ask_permission(sink, task_id, request_id, operation, description)
  }
  if decision == @ports.PermissionDecision::AllowSession {
    self.session_allow.val = true
  }
  decision
}
