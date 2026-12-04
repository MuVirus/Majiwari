///|
/// The ACP major version this client speaks.
///
/// ACP versions are a single integer that only changes on breaking changes.
/// See `docs/backends/acp.md`.
pub let acp_protocol_version : Int32 = 1

///|
/// How many backend events may queue per task before the reader blocks.
pub let acp_event_capacity : Int32 = 64

///|
/// How to launch an ACP agent.
///
/// `command` may be a bare name (`opencode`) or an explicit path. The ACP
/// client resolves bare names through `PATH` and `PATHEXT` on Windows, so
/// npm's `.cmd`/`.bat` shims run under `cmd /c`. Elsewhere `command` is
/// used as-is.
#derive(Eq, Debug)
pub(all) struct AcpConfig {
  command : String
  args : Array[String]
  /// Absolute working directory the agent may operate in.
  cwd : String
  inherit_env : Bool
  /// Model ID to select through `session/set_config_option`. Empty leaves the
  /// agent's own default alone.
  model : String
  /// `session_info_update._meta` keys the selected agent profile maps to
  /// progress events. Comes from the profile, never from a literal here.
  progress_meta_keys : Array[String]
}

///|
pub extend AcpConfig with Eq::{not_equal, equal}

///|
pub extend AcpConfig with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One permission request waiting for an answer from the gateway.
///
/// The agent's own request id is folded into the gateway request id, so the
/// handler parks on the same correlation token the gateway sees.
priv struct AcpPermission {
  options : Array[@acp_protocol.PermissionOption]
  /// The gateway task this request belongs to.
  task_id : String
  /// Resolved exactly once by `respond_permission`, `cancel`, or close.
  waiter : @aqueue.Queue[@acp_protocol.RequestPermissionResponse]
}

///|
/// One delegated task's state inside the agent process.
///
/// Each task gets its own ACP session, so tasks run concurrently inside one
/// child process. The struct is shared between `submit` (which drives the
/// prompt) and the session-update handler (which routes by session id), so
/// its fields are mutable.
priv struct AcpTurn {
  /// The ACP session serving this task. Empty until `session/new` returns.
  mut session_id : String
  /// Assistant text accumulated from `agent_message_chunk` updates.
  mut text : String
  /// Set by `cancel`; checked before the prompt is sent.
  mut cancelled : Bool
}

///|
/// An Agent Client Protocol backend.
///
/// The agent is a child process that speaks newline-delimited JSON-RPC 2.0 on
/// stdio. Majiwari is the client: every delegated task creates its own ACP
/// session in the shared child process, so tasks run concurrently, and the
/// agent's message chunks are forwarded as per-task progress.
///
/// Framing, request correlation, timeouts, permission replies, and the child
/// lifecycle live in the `MuVirus/acp` fork; this type keeps only the task and
/// session routing the gateway needs. The adapter advertises no file-system,
/// terminal, or elicitation capability, so the agent performs tool calls in
/// its own process and asks for approval through
/// `session/request_permission`.
pub struct AcpBackend {
  config : AcpConfig
  /// Per-task event queues, created on demand by `submit` and `next_event`.
  priv queues : Map[String, @aqueue.Queue[@ports.BackendEvent?]]
  /// Live turns by gateway task id. Each turn owns one ACP session.
  priv turns : Map[String, AcpTurn]
  /// ACP session id -> gateway task id, used to route notifications.
  priv sessions : Map[String, String]
  /// Pending permission requests: gateway request id -> agent slot.
  priv permissions : Map[String, AcpPermission]
  /// Serializes connection setup and the one-time handshake. Session creation
  /// and prompts of different tasks may then interleave.
  priv setup_lock : @async.Mutex
  /// Wakes the `run` host so it starts a child generation.
  priv demand : @aqueue.Queue[Unit]
  /// Signalled when a child generation published its connection.
  priv connection_ready : @aqueue.Queue[Unit]
  /// The typed connection of the current child, or none while it is down.
  mut connection : @acp.ClientConnection?
  /// The current child's process ports, kept for its bounded stderr tail.
  mut process_ports : @acp.RuntimeProcessPorts?
  /// True once the current child answered `initialize`. Reset when it dies.
  mut initialized : Bool
  /// Why the last generation could not start, for the waiting task.
  mut start_error : String
  /// The newest stderr text captured by the fork, reported on failure.
  mut last_stderr : String
  mut closed : Bool
}

///|
pub fn AcpBackend::new(config : AcpConfig) -> AcpBackend {
  {
    config,
    queues: Map([]),
    turns: Map([]),
    sessions: Map([]),
    permissions: Map([]),
    setup_lock: @async.Mutex(),
    demand: @aqueue.Queue(kind=Blocking(1)),
    connection_ready: @aqueue.Queue(kind=Unbounded),
    connection: None,
    process_ports: None,
    initialized: false,
    start_error: "",
    last_stderr: "",
    closed: false,
  }
}

///|
pub fn AcpBackend::config(self : AcpBackend) -> AcpConfig {
  self.config
}

///|
/// Build a launch config from an agent profile plus explicit overrides.
///
/// `None` keeps the profile default; a supplied value wins even when empty.
/// Kept here so callers never repeat the progress-key mapping or the
/// profile-to-config field mapping.
pub fn AcpConfig::from_profile(
  profile~ : @acp_profiles.AcpAgentProfile,
  cwd~ : String,
  inherit_env~ : Bool,
  command_override~ : String?,
  args_override~ : Array[String]?,
  model_override~ : String?,
) -> AcpConfig {
  let command = match command_override {
    Some(value) => value
    None => profile.command
  }
  let args = match args_override {
    Some(value) => value
    None => profile.args
  }
  let model = match model_override {
    Some(value) => value
    None => profile.model.unwrap_or("")
  }
  {
    command,
    args,
    cwd,
    inherit_env,
    model,
    progress_meta_keys: profile.progress_meta_keys,
  }
}

///|
/// Resolve a built-in agent profile by id.
///
/// Re-exported so `cmd/` selects the agent by name without depending on the
/// ACP fork directly (ADR 0007 decision 1).
pub fn acp_profile_named(name : String) -> @acp_profiles.AcpAgentProfile? {
  @acp_profiles.profile_named(name)
}

///|
/// All built-in agent profiles, as data, so `cmd/` can build the client-facing
/// catalog without duplicating ids or depending on the ACP fork directly.
pub fn acp_profiles() -> Array[@acp_profiles.AcpAgentProfile] {
  @acp_profiles.builtin_profiles()
}

///|
/// True when the agent process is running and the handshake is done.
pub fn AcpBackend::is_ready(self : AcpBackend) -> Bool {
  self.connection is Some(_) && self.initialized
}

// ---------------------------------------------------------------------------
// JSON helpers
// ---------------------------------------------------------------------------

///|
fn object_field(map : Map[String, Json], key : String) -> Map[String, Json] {
  match map.get(key) {
    Some(Json::Object(value)) => value
    _ => Map([])
  }
}

///|
fn string_field(map : Map[String, Json], key : String) -> String? {
  match map.get(key) {
    Some(Json::String(value)) => Some(value)
    _ => None
  }
}

///|
fn int_field(map : Map[String, Json], key : String) -> Int32? {
  match map.get(key) {
    Some(Json::Number(value, ..)) => Some(value.to_int())
    _ => None
  }
}

// ---------------------------------------------------------------------------
// Outbound parameters
// ---------------------------------------------------------------------------

///|
fn initialize_params() -> @acp_protocol.InitializeParams {
  {
    protocol_version: acp_protocol_version,
    client_capabilities: @acp_protocol.ProtocolNullable::Value({
      fs: @acp_protocol.ProtocolNullable::Value({
        read_text_file: @acp_protocol.ProtocolNullable::Value(false),
        write_text_file: @acp_protocol.ProtocolNullable::Value(false),
        meta: @acp_protocol.ProtocolNullable::Omitted,
      }),
      terminal: @acp_protocol.ProtocolNullable::Value(false),
      elicitation: @acp_protocol.ProtocolNullable::Omitted,
      session: @acp_protocol.ProtocolNullable::Omitted,
      plan: @acp_protocol.ProtocolNullable::Omitted,
      auth: @acp_protocol.ProtocolNullable::Omitted,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    }),
    client_info: @acp_protocol.ProtocolNullable::Value({
      name: "majiwari",
      title: @acp_protocol.ProtocolNullable::Value("Majiwari"),
      version: @protocol.protocol_version,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    }),
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
}

///|
fn new_session_params(cwd : String) -> @acp_session.NewSessionParams {
  {
    cwd,
    additional_directories: @acp_protocol.ProtocolNullable::Omitted,
    mcp_servers: [],
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
}

///|
fn config_option_params(
  session_id : String,
  model : String,
) -> @acp_session.SetSessionConfigOptionParams {
  {
    session_id,
    config_id: "model",
    value: @acp_session.SessionConfigValue::ValueId(model),
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
}

///|
fn prompt_params(
  session_id : String,
  instruction : String,
) -> @acp_session.PromptParams {
  {
    session_id,
    prompt: [
      @acp_protocol.ContentBlock::Text({
        annotations: @acp_protocol.ProtocolNullable::Omitted,
        text: instruction,
        meta: @acp_protocol.ProtocolNullable::Omitted,
      }),
    ],
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
}

///|
fn cancel_params(session_id : String) -> @acp_session.CancelParams {
  { session_id, meta: @acp_protocol.ProtocolNullable::Omitted, }
}

// ---------------------------------------------------------------------------
// Permission mapping
// ---------------------------------------------------------------------------

///|
fn cancelled_permission_response() -> @acp_protocol.RequestPermissionResponse {
  {
    outcome: @acp_protocol.RequestPermissionOutcome::Cancelled,
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
}

///|
fn selected_permission_response(
  option_id : String,
) -> @acp_protocol.RequestPermissionResponse {
  {
    outcome: @acp_protocol.RequestPermissionOutcome::Selected({
      option_id,
      meta: @acp_protocol.ProtocolNullable::Omitted,
    }),
    meta: @acp_protocol.ProtocolNullable::Omitted,
  }
}

///|
/// Pick the agent option that matches the gateway decision.
///
/// Returns "" when the agent offered nothing compatible, which the caller turns
/// into a `cancelled` outcome so the agent never treats silence as approval.
fn choose_option(
  options : Array[@acp_protocol.PermissionOption],
  decision : @ports.PermissionDecision,
) -> String {
  let preferred : Array[@acp_protocol.PermissionOptionKind] = match decision {
    @ports.PermissionDecision::AllowOnce =>
      [@acp_protocol.PermissionOptionKind::AllowOnce]
    @ports.PermissionDecision::AllowTask =>
      [
        @acp_protocol.PermissionOptionKind::AllowAlways,
        @acp_protocol.PermissionOptionKind::AllowOnce,
      ]
    @ports.PermissionDecision::AllowSession =>
      [
        @acp_protocol.PermissionOptionKind::AllowAlways,
        @acp_protocol.PermissionOptionKind::AllowOnce,
      ]
    @ports.PermissionDecision::Deny =>
      [
        @acp_protocol.PermissionOptionKind::RejectOnce,
        @acp_protocol.PermissionOptionKind::RejectAlways,
      ]
  }
  for want in preferred {
    for option in options {
      if option.kind == want {
        return option.option_id
      }
    }
  }
  ""
}

///|
/// The lowercase ACP token for a tool kind. Unknown kinds decode to `Other`.
fn tool_kind_text(kind : @acp_protocol.ToolKind) -> String {
  match kind {
    @acp_protocol.ToolKind::Read => "read"
    @acp_protocol.ToolKind::Edit => "edit"
    @acp_protocol.ToolKind::Delete => "delete"
    @acp_protocol.ToolKind::Move => "move"
    @acp_protocol.ToolKind::Search => "search"
    @acp_protocol.ToolKind::Execute => "execute"
    @acp_protocol.ToolKind::Think => "think"
    @acp_protocol.ToolKind::Fetch => "fetch"
    @acp_protocol.ToolKind::SwitchMode => "switch_mode"
    @acp_protocol.ToolKind::Other => "other"
  }
}

// ---------------------------------------------------------------------------
// Task plumbing
// ---------------------------------------------------------------------------

///|
/// Report a failed task. A task-less context (warmup) stays silent: the
/// failure is reported by the first task that needs the same step.
async fn AcpBackend::fail_task(
  self : AcpBackend,
  task_id : String,
  code : @protocol.ErrorCode,
  message : String,
) -> Unit {
  if task_id == "" {
    return
  }
  self
  .queue(task_id)
  .put(
    Some(@ports.BackendEvent::Failed(task_id~, code~, message~, retryable=true)),
  )
}

///|
/// The event queue of one task, created on demand so the consumer may start
/// reading before or after the submission registers itself.
fn AcpBackend::queue(
  self : AcpBackend,
  task_id : String,
) -> @aqueue.Queue[@ports.BackendEvent?] {
  match self.queues.get(task_id) {
    Some(queue) => queue
    None => {
      let queue = @aqueue.Queue(kind=Blocking(acp_event_capacity))
      self.queues.set(task_id, queue)
      queue
    }
  }
}

///|
/// Drop the routing entries of a turn that ended before or without a prompt.
fn AcpBackend::forget_turn(
  self : AcpBackend,
  task_id : String,
  turn : AcpTurn,
) -> Unit {
  if turn.session_id != "" {
    self.sessions.remove(turn.session_id)
  }
  self.turns.remove(task_id)
}

// ---------------------------------------------------------------------------
// Session updates and permissions from the agent
// ---------------------------------------------------------------------------

///|
/// Route one typed `session/update` to the task that owns its session.
///
/// Unknown sessions and update kinds are ignored on purpose: ACP adds new
/// kinds and an older client must keep working.
async fn AcpBackend::apply_session_update(
  self : AcpBackend,
  params : @acp_session.SessionUpdateParams,
) -> Unit {
  let task_id = match self.sessions.get(params.session_id) {
    Some(task_id) => task_id
    None => return
  }
  match params.update {
    @acp_protocol.SessionUpdate::AgentMessageChunk(chunk) =>
      match chunk.content {
        @acp_protocol.ContentBlock::Text(text) =>
          if text.text != "" {
            match self.turns.get(task_id) {
              Some(turn) => turn.text = turn.text + text.text
              None => ()
            }
            self
            .queue(task_id)
            .put(Some(@ports.BackendEvent::TextDelta(task_id~, text=text.text)))
          }
        _ => ()
      }
    @acp_protocol.SessionUpdate::ToolCall(call) =>
      if call.title != "" {
        self
        .queue(task_id)
        .put(Some(@ports.BackendEvent::Progress(task_id~, text=call.title)))
      }
    @acp_protocol.SessionUpdate::ToolCallUpdate(update) =>
      match update.title {
        @acp_protocol.ProtocolNullable::Value(title) =>
          if title != "" {
            self
            .queue(task_id)
            .put(Some(@ports.BackendEvent::Progress(task_id~, text=title)))
          }
        _ => ()
      }
    @acp_protocol.SessionUpdate::SessionInfoUpdate(info) =>
      // Some agents hide model-call retries inside a prompt that never times
      // out. Surface the meta keys declared by the active profile so a stalled
      // provider is visible in the client instead of looking like an agent
      // that is still thinking. Unknown keys are ignored.
      match info.meta {
        @acp_protocol.ProtocolNullable::Value(Json::Object(meta)) =>
          for key in self.config.progress_meta_keys {
            match meta.get(key) {
              Some(Json::Object(retry)) => {
                let attempt = match int_field(retry, "attempt") {
                  Some(value) => value
                  None => 0
                }
                if attempt > 0 {
                  let reason = match
                    string_field(object_field(retry, "error"), "type") {
                    Some(value) if value != "" => value
                    _ => "provider error"
                  }
                  self
                  .queue(task_id)
                  .put(
                    Some(
                      @ports.BackendEvent::Progress(
                        task_id~,
                        text="模型调用失败（" +
                          reason +
                          "），正在重试第 " +
                          attempt.to_string() +
                          " 次",
                      ),
                    ),
                  )
                }
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
}

///|
/// Register one permission request and park until the gateway answers it.
///
/// The request id is preserved as `p-<rpc id>`, so the gateway and the agent
/// agree on the correlation token. A request for a session that is already
/// gone is answered as cancelled so the agent never waits.
async fn AcpBackend::await_permission(
  self : AcpBackend,
  id : @acp_jsonrpc.RequestId,
  request : @acp_protocol.RequestPermissionRequest,
) -> @acp_protocol.RequestPermissionResponse {
  let task_id = match self.sessions.get(request.session_id) {
    Some(task_id) => task_id
    None => return cancelled_permission_response()
  }
  let operation = match request.tool_call.kind {
    @acp_protocol.ProtocolNullable::Value(kind) => tool_kind_text(kind)
    _ => "other"
  }
  let description = match request.tool_call.title {
    @acp_protocol.ProtocolNullable::Value(title) => title
    _ => ""
  }
  let request_id = "p-" + @acp_runtime.runtime_request_id_text(id)
  let waiter : @aqueue.Queue[@acp_protocol.RequestPermissionResponse] = @aqueue.Queue(
    kind=Unbounded,
  )
  self.permissions.set(request_id, {
    options: request.options,
    task_id,
    waiter,
  })
  self
  .queue(task_id)
  .put(
    Some(
      @ports.BackendEvent::PermissionRequest(
        task_id~,
        request_id~,
        operation~,
        description~,
      ),
    ),
  )
  waiter.get()
}

// ---------------------------------------------------------------------------
// Child lifecycle
// ---------------------------------------------------------------------------

///|
/// The raw handler port the client composition requires. Inbound requests and
/// notifications are dispatched through the typed endpoint adapter, so only
/// the response and outbound-failure seams are live here.
fn acp_handler_port() -> @acp_runtime.RuntimeHandlerPort {
  {
    request: _ => @acp_runtime.HandlerSuccess(Json::null()),
    notification: _ => (),
    response: _ => (),
    outbound_failure: Some((_id, _failure) => ()),
  }
}

///|
/// Build the typed client endpoint once per child generation.
fn AcpBackend::endpoint(self : AcpBackend) -> @acp.ClientEndpoint {
  let session = @acp.client_session_service_with_request_id(
    session_update=async fn(params) { self.apply_session_update(params) },
    request_permission=async fn(id, request) {
      self.await_permission(id, request)
    },
  )
  let spec = (Ok(
    @acp.client_spec(
      info={
        name: "majiwari",
        title: @acp_protocol.ProtocolNullable::Value("Majiwari"),
        version: @protocol.protocol_version,
        meta: @acp_protocol.ProtocolNullable::Omitted,
      },
      session~,
    ),
  ) catch {
    error => Err(error)
  }).unwrap()
  @acp.client_program_from(fn(_env) { Ok(spec) }).run(()).unwrap()
}

///|
/// The current child's captured stderr tail, if a child was ever spawned.
fn AcpBackend::stderr_tail(self : AcpBackend) -> String {
  match self.process_ports {
    Some(ports) => ports.last_stderr()
    None => self.last_stderr
  }
}

///|
/// Forget the child after it exited: fail every pending permission, drop the
/// session routing, and let the next task start a fresh agent.
async fn AcpBackend::on_child_exit(self : AcpBackend) -> Unit {
  let stderr = self.stderr_tail()
  if stderr != "" {
    self.last_stderr = stderr
  }
  self.connection = None
  self.process_ports = None
  self.initialized = false
  self.turns.clear()
  self.sessions.clear()
  let pending = self.permissions.to_array()
  for entry in pending {
    self.permissions.remove(entry.0)
    entry.1.waiter.put(cancelled_permission_response())
  }
}

///|
/// Host child generations until the backend closes.
///
/// The ACP client composition owns one child per call: it spawns, runs the
/// engine, and returns when the child's stdout reaches EOF. `warmup` and
/// `submit` signal `demand` when they need a connection; this loop then starts
/// exactly one generation and loops again after it dies, so a crashed agent is
/// restarted on the next task instead of ending the session.
pub async fn AcpBackend::run(self : AcpBackend) -> Unit {
  for ;; {
    if self.closed {
      return
    }
    let _ = self.demand.get()
    if self.closed {
      return
    }
    if self.connection is Some(_) {
      // A stale signal while a generation is already live.
      continue
    }
    self.start_error = ""
    let endpoint = self.endpoint()
    let initial_state = @acp.client_adapter_state_new(
      protocol=@acp.client_protocol_state_ready(
        capabilities=@acp_protocol.ProtocolNullable::Value(
          endpoint.capabilities(),
        ),
      ),
    )
    let ok = try {
      @acp.client_connect_process(
        endpoint_factory=fn(channel) {
          self.connection = Some(@acp.client_connection_over_channel(channel~))
          let _ = self.connection_ready.try_put(()) catch { _ => false }
          endpoint
        },
        initial_state~,
        handlers=acp_handler_port(),
        command=self.config.command,
        args=self.config.args,
        inherit_env=self.config.inherit_env,
        cwd=self.config.cwd,
        spawned=fn(ports) { self.process_ports = Some(ports) },
        trace=_ => (),
      )
      true
    } catch {
      error => {
        self.start_error = error.to_string()
        false
      }
    }
    self.on_child_exit()
    if !ok {
      // Wake a setup waiter that is still polling for this generation.
      let _ = self.connection_ready.try_put(()) catch { _ => false }
    }
  }
}

///|
/// Wait for a live connection, starting a child generation if needed.
///
/// Only callers holding `setup_lock` reach this, so at most one task waits on
/// a generation at a time. Spawn failures are reported on `task_id` (empty
/// during warmup, where the first task reports it instead).
async fn AcpBackend::ensure_connection(
  self : AcpBackend,
  task_id : String,
) -> Bool {
  if self.connection is Some(_) {
    return true
  }
  if self.closed {
    self.fail_task(
      task_id,
      @protocol.ErrorCode::ProviderUnavailable,
      "the ACP backend is closed",
    )
    return false
  }
  self.start_error = ""
  // Drop readiness signals left by a previous generation.
  for ;; {
    match self.connection_ready.try_get() {
      Some(_) => ()
      None => break
    }
  }
  let _ = self.demand.try_put(()) catch { _ => false }
  let mut waited = 0
  for ;; {
    if self.connection is Some(_) {
      return true
    }
    if self.start_error != "" {
      self.fail_task(
        task_id,
        @protocol.ErrorCode::ProviderUnavailable,
        "cannot start the ACP agent `" +
        self.config.command +
        "`: " +
        self.start_error,
      )
      return false
    }
    if self.closed {
      self.fail_task(
        task_id,
        @protocol.ErrorCode::ProviderUnavailable,
        "the ACP backend is closed",
      )
      return false
    }
    if waited >= 30000 {
      self.fail_task(
        task_id,
        @protocol.ErrorCode::ProviderUnavailable,
        "cannot start the ACP agent `" + self.config.command + "`: timed out",
      )
      return false
    }
    let signal = try
      @async.with_timeout_opt(1000) <| () => { self.connection_ready.get() }
    catch {
      _ => None
    }
    match signal {
      Some(_) => ()
      None => waited = waited + 1000
    }
  }
}

///|
/// A stable, payload-free description of a typed connection failure.
fn client_error_text(error : @acp_client.ClientConnectionError) -> String {
  match error {
    @acp_client.ClientConnectionError::ClientConnectionUnsupportedVersion(
      method_name~,
      version~,
    ) => method_name + " unsupported version " + version.to_string()
    @acp_client.ClientConnectionError::ClientConnectionUnavailable(method_name~) =>
      method_name + " unavailable"
    @acp_client.ClientConnectionError::ClientConnectionCancelled(method_name~) =>
      method_name + " cancelled"
    @acp_client.ClientConnectionError::ClientConnectionTimeout(
      method_name~,
      timeout_ms~,
    ) => method_name + " timed out after " + timeout_ms.to_string() + " ms"
    @acp_client.ClientConnectionError::ClientConnectionBrokerFailure(
      method_name~,
    ) => method_name + " broker failure"
    @acp_client.ClientConnectionError::ClientConnectionReplyMismatch(
      method_name~,
      expected~,
      actual~,
    ) =>
      method_name + " reply mismatch: expected " + expected + ", got " + actual
  }
}

///|
/// Map one typed connection error onto a backend failure.
async fn AcpBackend::fail_connection(
  self : AcpBackend,
  task_id : String,
  method_name : String,
  error : @acp_client.ClientConnectionError,
) -> Unit {
  let timed_out = error
    is @acp_client.ClientConnectionError::ClientConnectionTimeout(..)
  if timed_out {
    self.fail_task(
      task_id,
      @protocol.ErrorCode::ProviderUnavailable,
      "ACP " + method_name + " timed out",
    )
  } else {
    let stderr = self.stderr_tail()
    let detail = if stderr == "" {
      client_error_text(error)
    } else {
      client_error_text(error) + ": " + stderr
    }
    self.fail_task(
      task_id,
      @protocol.ErrorCode::InvalidEvent,
      "ACP " + method_name + " failed: " + detail,
    )
  }
}

///|
/// Run the ACP handshake once per child. `task_id` is empty during warmup, so
/// a failed handshake is reported by the first task that needs it instead.
async fn AcpBackend::ensure_initialized(
  self : AcpBackend,
  task_id : String,
) -> Bool {
  if self.initialized {
    return true
  }
  let connection = match self.connection {
    Some(connection) => connection
    None => {
      self.fail_task(
        task_id,
        @protocol.ErrorCode::ProviderUnavailable,
        "the ACP agent is not connected",
      )
      return false
    }
  }
  let _ = connection.initialize(initialize_params(), timeout_ms=20000) catch {
    error => {
      self.fail_connection(task_id, "initialize", error)
      return false
    }
  }
  self.initialized = true
  true
}

///|
/// Ensure a connection and a completed handshake. Caller holds `setup_lock`.
async fn AcpBackend::ensure_ready(self : AcpBackend, task_id : String) -> Bool {
  if !self.ensure_connection(task_id) {
    return false
  }
  self.ensure_initialized(task_id)
}

// ---------------------------------------------------------------------------
// BackendPort
// ---------------------------------------------------------------------------

///|
/// Start the agent and finish the handshake before the first task, so the
/// first real task does not pay the process and handshake cost.
pub async fn AcpBackend::warmup(self : AcpBackend) -> Unit {
  if self.closed {
    return
  }
  self.setup_lock.acquire()
  defer self.setup_lock.release()
  let _ = self.ensure_ready("")
}

///|
/// Run one task in its own ACP session.
///
/// Several submits may interleave: connection setup and the handshake are
/// serialized by `setup_lock`, while `session/new` and `session/prompt` run
/// per task.
pub async fn AcpBackend::submit(
  self : AcpBackend,
  task_id : String,
  instruction : String,
) -> Unit {
  if self.closed {
    self.fail_task(
      task_id,
      @protocol.ErrorCode::ProviderUnavailable,
      "the ACP backend is closed",
    )
    return
  }
  let turn : AcpTurn = { session_id: "", text: "", cancelled: false, }
  self.turns.set(task_id, turn)
  let queue = self.queue(task_id)
  self.setup_lock.acquire()
  if self.closed {
    self.setup_lock.release()
    self.fail_task(
      task_id,
      @protocol.ErrorCode::ProviderUnavailable,
      "the ACP backend is closed",
    )
    self.forget_turn(task_id, turn)
    return
  }
  let ready = self.ensure_ready(task_id)
  self.setup_lock.release()
  if !ready {
    self.forget_turn(task_id, turn)
    return
  }
  let connection = match self.connection {
    Some(connection) => connection
    None => {
      self.fail_task(
        task_id,
        @protocol.ErrorCode::ProviderUnavailable,
        "the ACP agent is not connected",
      )
      self.forget_turn(task_id, turn)
      return
    }
  }
  let created = connection.new_session(
    new_session_params(self.config.cwd),
    timeout_ms=30000,
  ) catch {
    error => {
      self.fail_connection(task_id, "session/new", error)
      self.forget_turn(task_id, turn)
      return
    }
  }
  let session_id = created.session_id
  if session_id == "" {
    self.fail_task(
      task_id,
      @protocol.ErrorCode::InvalidEvent,
      "ACP session/new returned no sessionId",
    )
    self.forget_turn(task_id, turn)
    return
  }
  turn.session_id = session_id
  self.sessions.set(session_id, task_id)
  if self.config.model != "" {
    let _ = connection.set_config_option(
      config_option_params(session_id, self.config.model),
      timeout_ms=15000,
    ) catch {
      error => {
        self.fail_connection(task_id, "session/set_config_option", error)
        self.forget_turn(task_id, turn)
        return
      }
    }
  }
  if turn.cancelled {
    // Cancelled while the session was being created. End the submission and
    // stop the unused session.
    let _ = connection.cancel(cancel_params(session_id)) catch { _ => () }
    queue.put(Some(@ports.BackendEvent::TextDone(task_id~, text="")))
    queue.put(Some(@ports.BackendEvent::Completed(task_id~)))
    self.forget_turn(task_id, turn)
    return
  }
  // The prompt runs without a timeout: the agent may work for minutes. It
  // ends when its response arrives, when the task is cancelled (the agent
  // answers `session/cancel`), or when the child dies (the pending request
  // fails).
  let _ = connection.prompt(prompt_params(session_id, instruction)) catch {
    error => {
      self.fail_connection(task_id, "session/prompt", error)
      self.forget_turn(task_id, turn)
      return
    }
  }
  self.forget_turn(task_id, turn)
  if self.closed {
    return
  }
  // A cancelled turn still ends the submission, so the gateway's consumer
  // loop finishes instead of waiting for an event that will never come.
  queue.put(Some(@ports.BackendEvent::TextDone(task_id~, text=turn.text)))
  queue.put(Some(@ports.BackendEvent::Completed(task_id~)))
}

///|
/// Ask one task's session to stop. The child process keeps running, so other
/// tasks are unaffected. Idempotent; unknown task ids are ignored.
pub async fn AcpBackend::cancel(self : AcpBackend, task_id : String) -> Unit {
  let turn = match self.turns.get(task_id) {
    Some(turn) => turn
    None => return
  }
  turn.cancelled = true
  // ACP requires every pending permission request of a cancelled session to
  // be answered as cancelled.
  let pending = self.permissions.to_array()
  for entry in pending {
    if entry.1.task_id == task_id {
      self.permissions.remove(entry.0)
      entry.1.waiter.put(cancelled_permission_response())
    }
  }
  if turn.session_id != "" {
    match self.connection {
      Some(connection) => {
        let _ = connection.cancel(cancel_params(turn.session_id)) catch {
          _ => ()
        }
      }
      None => ()
    }
  }
}

///|
pub async fn AcpBackend::next_event(
  self : AcpBackend,
  task_id : String,
) -> @ports.BackendEvent? {
  if self.closed {
    return None
  }
  self.queue(task_id).get()
}

///|
pub async fn AcpBackend::respond_permission(
  self : AcpBackend,
  request_id : String,
  decision : @ports.PermissionDecision,
) -> Unit {
  let slot = match self.permissions.remove_and_get(request_id) {
    Some(slot) => slot
    None => return
  }
  let chosen = choose_option(slot.options, decision)
  if chosen == "" {
    slot.waiter.put(cancelled_permission_response())
  } else {
    slot.waiter.put(selected_permission_response(chosen))
  }
}

///|
/// The agent runs its own tools, so the gateway never routes one here.
pub fn AcpBackend::respond_tool(
  self : AcpBackend,
  _call_id : String,
  _output : String,
) -> Unit {
  let _ = self
}

///|
/// Stop everything: cancel every live session and pending permission, wake
/// the reader host, close the child's stdin, and close every task queue so no
/// consumer waits on a dead backend.
pub async fn AcpBackend::close(self : AcpBackend) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  let permissions = self.permissions.to_array()
  for entry in permissions {
    self.permissions.remove(entry.0)
    entry.1.waiter.put(cancelled_permission_response())
  }
  let turns = self.turns.to_array()
  match self.connection {
    Some(connection) =>
      for entry in turns {
        if entry.1.session_id != "" {
          let _ = connection.cancel(cancel_params(entry.1.session_id)) catch {
            _ => ()
          }
        }
      }
    None => ()
  }
  match self.process_ports {
    Some(ports) => ports.child_stdin.close()
    None => ()
  }
  // Wake the generation host; it sees `closed` and returns.
  let _ = self.demand.try_put(()) catch { _ => false }
  let _ = self.connection_ready.try_put(()) catch { _ => false }
  // Wake every task consumer; `next_event` also returns `None` after close.
  let queues = self.queues.to_array()
  for entry in queues {
    entry.1.put(None)
  }
  self.turns.clear()
  self.sessions.clear()
  self.permissions.clear()
}

///|
pub impl @ports.BackendPort for AcpBackend with fn warmup(self) {
  self.warmup()
}

///|
pub impl @ports.BackendPort for AcpBackend with fn run(self) {
  self.run()
}

///|
pub impl @ports.BackendPort for AcpBackend with fn submit(
  self,
  task_id,
  instruction,
) {
  self.submit(task_id, instruction)
}

///|
pub impl @ports.BackendPort for AcpBackend with fn cancel(self, task_id) {
  self.cancel(task_id)
}

///|
pub impl @ports.BackendPort for AcpBackend with fn respond_tool(
  self,
  call_id,
  output,
) {
  self.respond_tool(call_id, output)
}

///|
pub impl @ports.BackendPort for AcpBackend with fn respond_permission(
  self,
  request_id,
  decision,
) {
  self.respond_permission(request_id, decision)
}

///|
pub impl @ports.BackendPort for AcpBackend with fn next_event(self, task_id) {
  self.next_event(task_id)
}

///|
pub impl @ports.BackendPort for AcpBackend with fn close(self) {
  self.close()
}
