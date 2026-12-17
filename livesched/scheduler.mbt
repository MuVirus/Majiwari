///|
/// Where the scheduler sends northbound events. gateway injects a writer that
/// puts into its WebSocket outbound queue; tests inject an in-memory recorder.
/// The scheduler never imports gateway or touches a socket itself.
pub(open) trait EventSink {
  async fn emit(Self, event : @protocol.ServerEvent) -> Unit
}

///|
/// One accepted task, waiting for a free task runner.
pub(all) struct TaskJob {
  task_id : String
  instruction : String
  /// Agent profile id selected at acceptance. Empty keeps the session's
  /// default backend. The gateway registers the task/target pair on its
  /// routing facade; livesched only carries the value, it never routes.
  target : String
}

///|
/// One typed announcement waiting for the output path.
///
/// `kind` distinguishes progress, result and plan semantically. The presenter
/// path decides how progress and result are presented; a plan is context for
/// the model and never starts a spoken response. An interrupt may drop
/// progress, which is stale by definition, but a result is kept.
pub(all) struct Announcement {
  kind : @ports.AnnouncementKind
  text : String
}

///|
/// How long one running task may stay silent before the kernel stops it.
///
/// An agent can hang inside its own model call: the provider retries without
/// ever answering, so no `session/update` arrives and the task would otherwise
/// stay `running` forever. The kernel bounds that silence and reports a
/// failure, so a stalled backend is visible instead of looking like progress.
pub let default_task_silence_ms : Int32 = 180000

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
  /// Accepted tasks whose prerequisites are not terminal yet. They hold a
  /// reservation in the admission bound but never occupy a runner or the job
  /// queue until every prerequisite reaches `completed`.
  blocked : Ref[Map[String, TaskJob]]
  /// Jobs currently sitting in `jobs`, including the one a runner is taking.
  /// Used together with `blocked` to keep the admission bound stable while a
  /// dependent task waits.
  queued_count : Ref[Int32]
  task_capacity : Int32
  answers : @aqueue.Queue[PermissionAnswer]
  /// The request id the gateway is waiting on, or "" when none.
  pending_permission : Ref[String]
  /// The task that owns `pending_permission`, so a cancel can settle only its
  /// own prompt. "" when none.
  pending_permission_task : Ref[String]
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
  /// Texts waiting to be injected into the voice conversation: task results,
  /// one merged progress note per window, and plan notes, serialized and
  /// merged by the announcer. Unbounded so reordering a plan ahead of a queued
  /// result can never block the announcer on a full queue.
  announcements : @aqueue.Queue[Announcement?]
  /// Progress notes staged inside the current coalescing window, keyed by task
  /// id. A later note from the same task replaces the earlier one, so a burst
  /// of steps or text deltas stays one line per task. Drained as one merged
  /// announcement at window expiry; cleared instead when the task reaches a
  /// terminal state, so no stale progress follows its result.
  progress_buffer : Ref[Map[String, String]]
  /// Goals that stopped because at least one task failed or was cancelled and
  /// every task reached a terminal state. The gateway consumes these and asks
  /// the planner for a revised plan; livesched itself never plans. Unbounded,
  /// so a full runner queue can never drop a stall signal.
  goal_stalls : @aqueue.Queue[String?]
  /// The last emitted `goal.updated` signature per goal. A full snapshot is
  /// resent only when the goal state or a step changed, so committing a plan
  /// does not repeat the same outline once per projected step.
  goal_snapshots : Ref[Map[String, String]]
  /// False when the client did not negotiate `realtime.plan-graph`. Goal
  /// snapshots are then never built or emitted, so the old-client path keeps
  /// exactly the 0.8.0 event stream and timing.
  expose_goals : Bool
  /// Semantic input state at the single modality-neutral entry: current user
  /// turn, finalized text and the latest semantic event seen.
  semantic : Ref[SemanticState]
  /// The application layer that supplies every announcement and status wording.
  profile : &@ports.ApplicationProfile
  /// Bound on how long a running task may produce no backend event. `0`
  /// disables the bound, which keeps deployments that run unbounded work
  /// working; a positive value fails the task and announces why.
  task_silence_ms : Int32
}

///|
pub fn Scheduler::new(
  session_id : String,
  task_capacity : Int32,
  can_ask : Bool,
  profile : &@ports.ApplicationProfile,
  expose_goals~ : Bool = true,
  task_silence_ms~ : Int32 = default_task_silence_ms,
) -> Scheduler {
  {
    session_id,
    store: TaskStore::new(profile),
    jobs: @aqueue.Queue(kind=Blocking(task_capacity)),
    blocked: Ref(Map([])),
    queued_count: Ref(0),
    task_capacity,
    answers: @aqueue.Queue(kind=Blocking(4)),
    pending_permission: Ref(""),
    pending_permission_task: Ref(""),
    permission_lock: @async.Mutex(),
    session_allow: Ref(false),
    can_ask,
    dirty: Ref(Map([])),
    announcements: @aqueue.Queue(kind=Unbounded),
    progress_buffer: Ref(Map([])),
    goal_stalls: @aqueue.Queue(kind=Unbounded),
    goal_snapshots: Ref(Map([])),
    expose_goals,
    semantic: Ref({
      current_turn: 0,
      finalized_turns: 0,
      phase: SemanticTurnPhase::Idle,
      turn_id: "",
      final_text: "",
      latest: None,
    }),
    profile,
    task_silence_ms,
  }
}

///|
/// Accept a task without blocking the realtime reader. Returns `false` when
/// the admission bound is full, so the caller can tell the model to wait or
/// cancel. A blocked task reserves one of the same slots, so promoting it later
/// can never block on a full queue.
pub fn Scheduler::try_submit(self : Scheduler, job : TaskJob) -> Bool {
  if self.queued_count.val + self.blocked.val.length() >= self.task_capacity {
    return false
  }
  let queued = self.jobs.try_put(Some(job)) catch { _ => false }
  if queued {
    self.queued_count.val = self.queued_count.val + 1
  }
  queued
}

///|
/// Accept a task that still has to wait for prerequisites. It is not queued
/// for a runner and does not consume one, but it reserves an admission slot so
/// the deferred task count stays bounded.
pub fn Scheduler::try_block(self : Scheduler, job : TaskJob) -> Bool {
  if self.queued_count.val + self.blocked.val.length() >= self.task_capacity {
    return false
  }
  self.blocked.val.set(job.task_id, job)
  true
}

///|
/// Forget a task that will never run, keeping the blocked map free of stale
/// records after a manual or cascaded cancel.
fn Scheduler::drop_blocked(self : Scheduler, task_id : String) -> Unit {
  self.blocked.val.remove(task_id)
}

///|
/// Wake every waiting runner at session shutdown.
pub async fn Scheduler::close_jobs(self : Scheduler) -> Unit {
  self.jobs.put(None)
}

///|
/// Queue a plan-ready note. The announcer reorders it ahead of any result or
/// progress queued earlier, so the model sees the plan before it narrates an
/// outcome.
pub async fn Scheduler::announce_plan(self : Scheduler, text : String) -> Unit {
  self.announcements.put(Some({ kind: @ports.AnnouncementKind::Plan, text, }))
}

///|
/// Take the next task to run. A task cancelled while queued is already
/// terminal: it is skipped here and never reaches a backend.
pub async fn Scheduler::next_job(self : Scheduler) -> TaskJob? {
  for ;; {
    match self.jobs.get() {
      None => return None
      Some(job) => {
        if self.queued_count.val > 0 {
          self.queued_count.val = self.queued_count.val - 1
        }
        if self.store.is_cancelled(job.task_id) {
          continue
        } else {
          return Some(job)
        }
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
/// Settle the prompt that belongs to a task the user just cancelled, so the
/// runner waiting in `ask_permission` wakes with `deny` instead of holding
/// `permission_lock` until the timeout and blocking every other task's prompt.
///
/// The closing `permission.resolved` (source `cancelled`) is emitted by
/// `ask_permission` on its normal path; this only queues the answer and clears
/// the pending id so a late client answer is rejected.
fn Scheduler::settle_cancelled_permission(
  self : Scheduler,
  task_id : String,
) -> Unit {
  let request_id = self.pending_permission.val
  if request_id == "" || self.pending_permission_task.val != task_id {
    return
  }
  self.pending_permission.val = ""
  self.pending_permission_task.val = ""
  ignore(
    self.answers.try_put({
      request_id,
      decision: @ports.PermissionDecision::Deny,
      source: "cancelled",
    }) catch {
      _ => false
    },
  )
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
  // running. A task cancelled while it waited for the lock never had a prompt
  // on screen, so it is denied without emitting anything northbound.
  self.permission_lock.acquire()
  defer self.permission_lock.release()
  if self.store.is_cancelled(task_id) {
    audit_permission(
      self.session_id,
      task_id,
      request_id,
      operation,
      @ports.PermissionDecision::Deny,
      "cancelled",
    )
    return @ports.PermissionDecision::Deny
  }
  self.pending_permission.val = request_id
  self.pending_permission_task.val = task_id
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
  self.pending_permission_task.val = ""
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
