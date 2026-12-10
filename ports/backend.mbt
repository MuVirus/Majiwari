///|
/// What a backend produces while it works on a task.
///
/// Every event names the task it belongs to, because one backend may run
/// several tasks concurrently. The gateway turns these into northbound events:
/// `TextDelta`/`TextDone` become speech, `Progress` becomes the `step` field of
/// `task.updated`, `PermissionRequest` becomes a northbound permission prompt.
#derive(Eq, Debug)
pub(all) enum BackendEvent {
  /// Incremental assistant text.
  TextDelta(task_id~ : String, text~ : String)
  /// The complete assistant text for this task.
  TextDone(task_id~ : String, text~ : String)
  /// A short human-readable step, such as "正在执行 `git status`". Not part of
  /// the answer; the gateway forwards it as progress only.
  Progress(task_id~ : String, text~ : String)
  /// The backend wants a tool executed. The gateway executes it and calls
  /// `respond_tool` with the result.
  ToolCall(
    task_id~ : String,
    call_id~ : String,
    name~ : String,
    arguments~ : String,
  )
  /// The backend needs the user to approve an action before continuing.
  ///
  /// `operation` is a stable token (`read`, `edit`, `execute`, …); `description`
  /// is human-readable text authored by the backend and must not be used for
  /// decisions.
  PermissionRequest(
    task_id~ : String,
    request_id~ : String,
    operation~ : String,
    description~ : String,
  )
  /// The task failed. `retryable` follows the same rule as the wire contract.
  Failed(
    task_id~ : String,
    code~ : @protocol.ErrorCode,
    message~ : String,
    retryable~ : Bool,
  )
  /// The task finished successfully. Always the last event of a submission.
  Completed(task_id~ : String)
}

///|
pub extend BackendEvent with Eq::{not_equal, equal}

///|
pub extend BackendEvent with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// How long a remembered permission decision lasts.
///
/// The backend maps these onto whatever option vocabulary it has. A backend
/// without an "always" option must fall back to `AllowOnce`; the gateway
/// remembers the wider scope itself, so the user is not asked again either way.
#derive(Eq, Debug)
pub(all) enum PermissionDecision {
  /// This request only.
  AllowOnce
  /// Every request for the current task.
  AllowTask
  /// Every request until the session ends.
  AllowSession
  /// Refuse this request.
  Deny
}

///|
pub extend PermissionDecision with Eq::{not_equal, equal}

///|
pub extend PermissionDecision with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub fn PermissionDecision::to_token(self : PermissionDecision) -> String {
  match self {
    AllowOnce => "allow_once"
    AllowTask => "allow_task"
    AllowSession => "allow_session"
    Deny => "deny"
  }
}

///|
/// Parse a client-supplied decision token. Returns `None` for unknown tokens so
/// a newer client cannot silently approve something.
pub fn PermissionDecision::from_token(token : String) -> PermissionDecision? {
  match token {
    "allow_once" => Some(AllowOnce)
    "allow_task" => Some(AllowTask)
    "allow_session" => Some(AllowSession)
    "deny" => Some(Deny)
    _ => None
  }
}

///|
/// True when the decision approves the operation.
pub fn PermissionDecision::allows(self : PermissionDecision) -> Bool {
  match self {
    Deny => false
    _ => true
  }
}

///|
/// A task backend behind the gateway.
///
/// Lifecycle: one instance per gateway session. Several tasks may run
/// concurrently on one instance: every `submit` runs its own task to
/// completion independently of the others. Events are tagged with the task id
/// and delivered through per-task queues, so each task has one consumer.
///
/// `submit` returns when its task finishes. `next_event` blocks until the next
/// event of that task and returns `None` only after `close`.
pub(open) trait BackendPort {
  /// Prepare the backend before the first task, so the user does not pay the
  /// connection cost while waiting for an answer. Idempotent; safe to call
  /// concurrently with `submit`. Failures are reported when a task runs.
  async fn warmup(Self) -> Unit

  /// Keep the backend's internal loops alive until `close` or until its
  /// transport dies. The gateway spawns this once per session alongside its own
  /// pumps and never awaits the result: it returns on its own when the backend
  /// is closed or cannot continue. Backends without internal loops return
  /// immediately.
  async fn run(Self) -> Unit

  /// Run one task to completion, emitting tagged events as they occur.
  /// Safe to call concurrently; each task runs independently.
  async fn submit(Self, task_id : String, instruction : String) -> Unit

  /// Ask the named task to stop. Idempotent; unknown task ids are ignored.
  async fn cancel(Self, task_id : String) -> Unit

  /// Answer a `ToolCall`.
  async fn respond_tool(Self, call_id : String, output : String) -> Unit

  /// Answer a `PermissionRequest`. Idempotent; unknown IDs are ignored.
  async fn respond_permission(
    Self,
    request_id : String,
    decision : PermissionDecision,
  ) -> Unit

  /// Answer a `PermissionRequest` belonging to a specific task.
  ///
  /// A single-backend implementation forwards to `respond_permission`. A
  /// facade that multiplexes several backend processes overrides this so a
  /// request id that collides across processes (ACP ids are per process) can
  /// be routed back to the one that produced it.
  async fn respond_permission_for(
    Self,
    task_id : String,
    request_id : String,
    decision : PermissionDecision,
  ) -> Unit = _

  /// Block until the next event of `task_id`. `None` means the backend is
  /// closed.
  async fn next_event(Self, task_id : String) -> BackendEvent?

  /// Release per-task state once the task reaches a terminal state. The
  /// default is a no-op for backends without routing tables.
  fn finish_task(Self, task_id : String) -> Unit = _

  /// Release resources. Idempotent.
  async fn close(Self) -> Unit
}

///|
/// Default: a single backend needs no task id to find its own request.
impl BackendPort with fn respond_permission_for(
  self,
  task_id,
  request_id,
  decision,
) {
  self.respond_permission(request_id, decision)
  let _ = task_id
}

///|
/// Default: nothing to release on a single backend.
impl BackendPort with fn finish_task(self, task_id) {
  let _ = (self, task_id)
}
