///|
/// Per-session fan-out of `BackendPort` to one agent process per target.
///
/// The facade is the only backend the rest of the gateway and livesched see,
/// so every downstream signature stays the same as the single-backend path.
/// `target=""` is the session's original backend: all existing behavior is
/// unchanged and no extra process is started. A non-empty target is an agent
/// profile id: the injected factory builds a fresh backend (its own cwd,
/// model and child process) the first time a task is routed to it.
///
/// Routing is keyed by task id, never by event payload: acceptance binds each
/// task to the exact backend handle it will use, before the job is queued.
/// `submit` and `next_event` both read that binding, so a runner that is
/// scheduled after the event drain cannot park an event on the wrong queue.
/// Permission answers carry only a request id at the wire, but ACP ids are
/// per process (`p-1` in two children is normal), so answers are keyed by
/// (task id, request id) and carry the producing backend.
pub(all) struct RoutingBackend {
  /// The session's original backend, used for every empty/default target.
  default : &@ports.BackendPort
  /// Builds a backend for a non-empty target. The same factory the session
  /// used for its default backend; called with the target in the agent slot
  /// so the deployment's profile/cwd/model rules apply unchanged.
  factory : BackendFactory
  session_id : String
  backend_id : String
  workspace : String
  acp_model : String
  /// Agent profile ids the deployment advertised at handshake. A target
  /// outside this list is not a process we are allowed to start.
  allowed_targets : Array[String]
  /// Cap on lazily created backends per session. 0 means no extra backends.
  max_backends : Int32
  /// Non-empty targets already created, by target id.
  backends : Ref[Map[String, &@ports.BackendPort]]
  /// Raw target recorded at acceptance, before validation of the profile.
  routes : Ref[Map[String, String]]
  /// The exact backend bound to each task at acceptance. Both `submit` and
  /// `next_event` use this handle; no late resolution or default fallback.
  task_backends : Ref[Map[String, &@ports.BackendPort]]
  /// Answer routes keyed by task then request id, valued by the backend that
  /// produced the request. Nested so one terminal task drops all its pending
  /// answers at once.
  permission_routes : Ref[Map[String, Map[String, &@ports.BackendPort]]]
  /// Degradation lines, newest last. A test seam so a long session can assert
  /// why a route degraded; `flush_logs` also writes them to stderr.
  degradations : Ref[Array[String]]
  /// How many degradation lines have already reached stderr.
  logged_count : Ref[Int32]
  /// Newly created backends waiting for their `run` host.
  run_demand : @aqueue.Queue[&@ports.BackendPort?]
  closed : Ref[Bool]
}

///|
/// Default cap on extra agent processes per session. A session with no routed
/// tasks still runs exactly one backend, so this is not a general process cap.
pub let default_max_backends : Int32 = 4

///|
/// Serializes degradation lines so concurrent sessions cannot interleave.
let routing_log_lock : @async.Mutex = @async.Mutex()

///|
pub fn RoutingBackend::new(
  default : &@ports.BackendPort,
  factory : BackendFactory,
  session_id : String,
  backend_id : String,
  workspace : String,
  acp_model : String,
  allowed_targets : Array[String],
  max_backends~ : Int32 = default_max_backends,
) -> RoutingBackend {
  {
    default,
    factory,
    session_id,
    backend_id,
    workspace,
    acp_model,
    allowed_targets,
    max_backends,
    backends: Ref(Map([])),
    routes: Ref(Map([])),
    task_backends: Ref(Map([])),
    permission_routes: Ref(Map([])),
    degradations: Ref([]),
    logged_count: Ref(0),
    run_demand: @aqueue.Queue(kind=Unbounded),
    closed: Ref(false),
  }
}

///|
/// Accept a task's target and bind it to a backend before the job is queued.
///
/// This is synchronous by construction: `BackendFactory` is a sync function,
/// so validation, binding and commit stay in one await-free step. A task that
/// arrives after `close` is bound to the default and logged; no new process is
/// created for a closed session.
pub fn RoutingBackend::register(
  self : RoutingBackend,
  task_id : String,
  target : String,
) -> Unit {
  let raw = target.trim().to_owned()
  self.routes.val.set(task_id, raw)
  if self.closed.val {
    self.log_degrade(task_id, raw, "closed")
    self.task_backends.val.set(task_id, self.default)
    return
  }
  let resolved = self.effective_target(task_id)
  if raw != "" && resolved == "" {
    self.log_degrade(task_id, raw, self.degrade_reason(raw))
  }
  let backend = if resolved == "" {
    self.default
  } else {
    match self.ensure_backend(resolved) {
      Some(backend) => backend
      None => {
        self.log_degrade(task_id, resolved, "factory-failed")
        self.default
      }
    }
  }
  self.task_backends.val.set(task_id, backend)
}

///|
/// How many non-default backends this session currently owns. Test seam.
pub fn RoutingBackend::backend_count(self : RoutingBackend) -> Int32 {
  self.backends.val.length().to_int()
}

///|
/// Count of tasks still holding a route. Test seam for leak assertions.
pub fn RoutingBackend::route_count(self : RoutingBackend) -> Int32 {
  self.routes.val.length()
}

///|
/// Count of tasks still holding permission answers. Test seam for leak
/// assertions.
pub fn RoutingBackend::permission_route_count(self : RoutingBackend) -> Int32 {
  self.permission_routes.val.length()
}

///|
/// Count of tasks still holding a bound backend handle. Test seam.
pub fn RoutingBackend::bound_task_count(self : RoutingBackend) -> Int32 {
  self.task_backends.val.length()
}

///|
/// Resolve a task to the target its backend actually uses. Called only at
/// registration; dispatch never re-resolves a target.
///
/// Unknown profiles and targets beyond the cap degrade to `""` (the session's
/// default backend) instead of failing the task or spawning an unbounded
/// number of processes. Once a backend exists its tasks keep using it even if
/// the cap was reached by later targets.
fn RoutingBackend::effective_target(
  self : RoutingBackend,
  task_id : String,
) -> String {
  let raw = match self.routes.val.get(task_id) {
    Some(target) => target
    None => return ""
  }
  if raw == "" {
    return ""
  }
  if !self.allowed_targets.contains(raw) {
    return ""
  }
  if self.backends.val.contains(raw) {
    return raw
  }
  if self.max_backends <= 0 || self.backends.val.length() >= self.max_backends {
    return ""
  }
  raw
}

///|
/// Why a non-empty raw target degraded to the default.
fn RoutingBackend::degrade_reason(
  self : RoutingBackend,
  raw : String,
) -> String {
  if !self.allowed_targets.contains(raw) {
    "unknown-target"
  } else if self.max_backends <= 0 ||
    self.backends.val.length() >= self.max_backends {
    "over-cap"
  } else {
    "unresolved"
  }
}

///|
/// Record a degradation. No secrets, no user input and no payload: only task
/// id, target and a stable reason token. Recording stays sync so acceptance
/// never awaits; `flush_logs` writes the buffered lines to stderr.
fn RoutingBackend::log_degrade(
  self : RoutingBackend,
  task_id : String,
  target : String,
  reason : String,
) -> Unit {
  self.degradations.val.push(
    "task=" + task_id + " target=" + target + " reason=" + reason,
  )
}

///|
/// Flush degradation lines to the server log. Called from async entry points,
/// so a line recorded at acceptance reaches stderr on the same task's submit.
async fn RoutingBackend::flush_logs(self : RoutingBackend) -> Unit {
  let from = self.logged_count.val
  let all = self.degradations.val
  if from >= all.length() {
    return
  }
  let mut line = ""
  for index in from..<all.length() {
    line = line + "[routing] degraded " + all[index] + "\n"
  }
  self.logged_count.val = all.length()
  routing_log_lock.acquire()
  defer routing_log_lock.release()
  @stdio.stderr.write(@utf8.encode(line)) catch {
    _ => ()
  }
}

///|
/// Lazily create the backend for a target. A closed session never creates a
/// new process; `None` makes the caller bind the task to the default backend.
fn RoutingBackend::ensure_backend(
  self : RoutingBackend,
  target : String,
) -> &@ports.BackendPort? {
  if self.closed.val {
    return None
  }
  match self.backends.val.get(target) {
    Some(backend) => return Some(backend)
    None => ()
  }
  match
    (self.factory)(
      self.session_id,
      self.backend_id,
      self.workspace,
      target,
      self.acp_model,
    ) {
    Err(_) => None
    Ok(backend) => {
      self.backends.val.set(target, backend)
      // The host loop starts this generation's `run` without blocking submit.
      let _ = self.run_demand.try_put(Some(backend)) catch { _ => false }
      Some(backend)
    }
  }
}

///|
/// Host the default backend's internal loop plus one loop per lazily created
/// target. This is the session-level pump the bridge already spawns for the
/// single backend; new targets join it through `run_demand`.
pub async fn RoutingBackend::run(self : RoutingBackend) -> Unit {
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => { self.default.run() }
    for ;; {
      match self.run_demand.get() {
        None => return
        Some(backend) => group.spawn_bg(no_wait=true) <| () => { backend.run() }
      }
    }
  }
}

///|
/// Prepare only the default backend. Target-specific backends are lazy and
/// their `submit` performs its own connection setup, so warming every profile
/// would start processes no task ever uses.
pub async fn RoutingBackend::warmup(self : RoutingBackend) -> Unit {
  self.default.warmup()
}

///|
/// Submit on the backend bound at acceptance. A missing binding is a bug in
/// the caller, not a reason to strand the task: log it and use the default.
pub async fn RoutingBackend::submit(
  self : RoutingBackend,
  task_id : String,
  instruction : String,
) -> Unit {
  self.flush_logs()
  match self.task_backends.val.get(task_id) {
    Some(backend) => backend.submit(task_id, instruction)
    None => {
      self.log_degrade(task_id, "", "no-route-at-submit")
      self.default.submit(task_id, instruction)
    }
  }
}

///|
/// Drain one event from the task's bound backend. A permission request records
/// the (task id, request id) to backend mapping so its answer can be routed
/// back even when another process uses the same request id.
pub async fn RoutingBackend::next_event(
  self : RoutingBackend,
  task_id : String,
) -> @ports.BackendEvent? {
  self.flush_logs()
  let backend = match self.task_backends.val.get(task_id) {
    Some(backend) => backend
    None => {
      self.log_degrade(task_id, "", "no-route-at-event")
      self.default
    }
  }
  let event = backend.next_event(task_id)
  match event {
    Some(@ports.BackendEvent::PermissionRequest(request_id~, ..)) =>
      self.record_permission(task_id, request_id, backend)
    _ => ()
  }
  event
}

///|
/// Remember which backend produced one permission request.
fn RoutingBackend::record_permission(
  self : RoutingBackend,
  task_id : String,
  request_id : String,
  backend : &@ports.BackendPort,
) -> Unit {
  match self.permission_routes.val.get(task_id) {
    Some(inner) => inner.set(request_id, backend)
    None =>
      self.permission_routes.val.set(task_id, Map([(request_id, backend)]))
  }
}

///|
/// Cancel routes by task id; unknown ids are a no-op on every backend.
/// Pending answers are cancelled by the ACP backend, so drop their routes;
/// the task binding stays until the runner calls `finish_task` after its
/// terminal event, otherwise the drain would read the wrong queue.
pub async fn RoutingBackend::cancel(
  self : RoutingBackend,
  task_id : String,
) -> Unit {
  self.flush_logs()
  let backend = match self.task_backends.val.get(task_id) {
    Some(backend) => backend
    None => {
      self.log_degrade(task_id, "", "no-route-at-cancel")
      self.default
    }
  }
  backend.cancel(task_id)
  self.permission_routes.val.remove(task_id)
}

///|
/// ACP agents run their own tools, so the gateway never routes one here. The
/// method exists to satisfy `BackendPort` and is safe to call at any time.
pub fn RoutingBackend::respond_tool(
  self : RoutingBackend,
  _call_id : String,
  _output : String,
) -> Unit {
  let _ = self
}

///|
/// Answer a permission request on the backend that produced it. The task id
/// disambiguates request ids that collide across backend processes; the route
/// is deleted once used so a late duplicate answer cannot hit a stale process.
pub async fn RoutingBackend::respond_permission_for(
  self : RoutingBackend,
  task_id : String,
  request_id : String,
  decision : @ports.PermissionDecision,
) -> Unit {
  self.flush_logs()
  let backend = match self.permission_routes.val.get(task_id) {
    Some(inner) =>
      match inner.get(request_id) {
        Some(backend) => {
          inner.remove(request_id)
          if inner.length() == 0 {
            self.permission_routes.val.remove(task_id)
          }
          backend
        }
        None => {
          self.log_degrade(task_id, request_id, "no-permission-route")
          self.default
        }
      }
    None => {
      self.log_degrade(task_id, request_id, "no-permission-route")
      self.default
    }
  }
  backend.respond_permission(request_id, decision)
}

///|
/// Without a task id there is no safe target for a colliding request id, so
/// the answer goes to the default backend, which ignores an unknown id.
/// Production callers use `respond_permission_for`.
pub async fn RoutingBackend::respond_permission(
  self : RoutingBackend,
  request_id : String,
  decision : @ports.PermissionDecision,
) -> Unit {
  self.respond_permission_for("", request_id, decision)
}

///|
/// Release every per-task route once the task reaches a terminal state.
/// Idempotent, so a runner and a terminal event can both call it.
pub fn RoutingBackend::finish_task(
  self : RoutingBackend,
  task_id : String,
) -> Unit {
  self.routes.val.remove(task_id)
  self.task_backends.val.remove(task_id)
  self.permission_routes.val.remove(task_id)
}

///|
/// Close every backend, including the default, so no child process is left
/// orphaned and no event consumer waits on a dead queue.
pub async fn RoutingBackend::close(self : RoutingBackend) -> Unit {
  self.flush_logs()
  if self.closed.val {
    return
  }
  self.closed.val = true
  self.default.close()
  for entry in self.backends.val {
    entry.1.close()
  }
  self.backends.val.clear()
  self.routes.val.clear()
  self.task_backends.val.clear()
  self.permission_routes.val.clear()
  let _ = self.run_demand.try_put(None) catch { _ => false }
}

///|
pub impl @ports.BackendPort for RoutingBackend with fn warmup(self) {
  self.warmup()
}

///|
pub impl @ports.BackendPort for RoutingBackend with fn run(self) {
  self.run()
}

///|
pub impl @ports.BackendPort for RoutingBackend with fn submit(
  self,
  task_id,
  instruction,
) {
  self.submit(task_id, instruction)
}

///|
pub impl @ports.BackendPort for RoutingBackend with fn cancel(self, task_id) {
  self.cancel(task_id)
}

///|
pub impl @ports.BackendPort for RoutingBackend with fn respond_tool(
  self,
  call_id,
  output,
) {
  self.respond_tool(call_id, output)
}

///|
pub impl @ports.BackendPort for RoutingBackend with fn respond_permission(
  self,
  request_id,
  decision,
) {
  self.respond_permission(request_id, decision)
}

///|
pub impl @ports.BackendPort for RoutingBackend with fn respond_permission_for(
  self,
  task_id,
  request_id,
  decision,
) {
  self.respond_permission_for(task_id, request_id, decision)
}

///|
pub impl @ports.BackendPort for RoutingBackend with fn finish_task(
  self,
  task_id,
) {
  self.finish_task(task_id)
}

///|
pub impl @ports.BackendPort for RoutingBackend with fn next_event(self, task_id) {
  self.next_event(task_id)
}

///|
pub impl @ports.BackendPort for RoutingBackend with fn close(self) {
  self.close()
}
