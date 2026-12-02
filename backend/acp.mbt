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
/// On Windows, `command` is resolved through `PATH` and `PATHEXT` the way a
/// shell would, because `CreateProcess` cannot: it appends `.exe` only and
/// cannot start batch files, so npm's `.cmd`/`.bat` shims run under `cmd /c`.
/// Elsewhere `command` is used as-is.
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
}

///|
pub extend AcpConfig with Eq::{not_equal, equal}

///|
pub extend AcpConfig with @moonbitlang/core/debug.Debug::{to_repr}

// ---------------------------------------------------------------------------
// Windows command resolution
// ---------------------------------------------------------------------------

///|
/// True for extensions `CreateProcess` can start directly.
fn is_direct_extension(ext : String) -> Bool {
  ext == ".exe" || ext == ".com"
}

///|
/// True for extensions that are batch scripts and must go through `cmd /c`.
fn is_batch_extension(ext : String) -> Bool {
  ext == ".bat" || ext == ".cmd"
}

///|
/// ASCII-lowercase `text`. Extensions and `PATHEXT` entries are ASCII in
/// practice; other characters pass through unchanged.
fn lower_ascii(text : String) -> String {
  let builder = StringBuilder()
  for ch in text {
    if ch >= 'A' && ch <= 'Z' {
      match (ch.to_int() + 32).to_char() {
        Some(lowered) => builder.write_char(lowered)
        None => builder.write_char(ch)
      }
    } else {
      builder.write_char(ch)
    }
  }
  builder.to_string()
}

///|
/// The extension of `file`, including the dot, or "" when it has none. Only
/// the final component counts: a dot inside a directory name is not an
/// extension.
fn path_extension(file : String) -> String {
  let mut dot = -1
  for index, ch in file.iter2() {
    if ch == '.' {
      dot = index
    } else if ch == '/' || ch == '\\' {
      dot = -1
    }
  }
  if dot < 0 {
    ""
  } else {
    file[dot:].to_owned()
  }
}

///|
/// Join a `PATH` entry and a file name.
fn join_windows_dir(dir : String, file : String) -> String {
  if dir.has_suffix("\\") || dir.has_suffix("/") {
    dir + file
  } else {
    dir + "\\" + file
  }
}

///|
/// One concrete way to start the agent: the program to spawn plus arguments
/// that come before the configured ones (a `cmd /c` prefix for batch shims).
priv struct WindowsSpawn {
  program : String
  arg_prefix : Array[String]
}

///|
/// How to start `candidate`, given its lowercased extension.
fn spawn_for_extension(ext : String, candidate : String) -> WindowsSpawn {
  if is_batch_extension(ext) {
    // Batch files must run under cmd.exe, and cmd reads forward slashes as
    // switches, so normalize them first.
    return {
      program: "cmd",
      arg_prefix: ["/c", candidate.replace_all(old="/", new="\\")],
    }
  }
  { program: candidate, arg_prefix: [], }
}

///|
/// The spawnable extensions in `PATHEXT` order, lowercased. An empty
/// `pathext` falls back to the Windows default. Other entries (`.ps1`,
/// `.py`, ...) can never be started as a child process and are dropped.
fn pathext_extensions(pathext : String) -> Array[String] {
  let raw = if pathext == "" { ".COM;.EXE;.BAT;.CMD" } else { pathext }
  let extensions : Array[String] = []
  for entry in raw.split(";") {
    let ext = lower_ascii(entry.trim().to_owned())
    if is_direct_extension(ext) || is_batch_extension(ext) {
      extensions.push(ext)
    }
  }
  extensions
}

///|
/// Work out how to start `command` on Windows.
///
/// `CreateProcess` — what `@process.spawn_orphan` ends up calling — is not a
/// shell: it appends `.exe` to a bare name and cannot start batch files at
/// all, so the default `opencode` fails with "The system cannot find the file
/// specified" whenever only the npm `opencode.cmd` shim exists. This resolves
/// `command` the way `cmd.exe` would: `path` entries in order, each tried
/// with every spawnable `pathext` extension. `exists` decides which candidate
/// is really on disk, so tests can supply a fake filesystem.
///
/// Returns None when nothing spawnable matches; the caller then uses the
/// command as-is and the operating system's own error surfaces.
async fn resolve_windows_spawn(
  command : String,
  path : String,
  pathext : String,
  exists~ : async (String) -> Bool,
) -> WindowsSpawn? {
  if command == "" {
    return None
  }
  let extensions = pathext_extensions(pathext)
  if command.contains("/") || command.contains("\\") {
    // An explicit path. The extension alone decides how to run it; without a
    // usable one, try the PATHEXT extensions next to the file, the way
    // CreateProcess would for `.exe`.
    let ext = lower_ascii(path_extension(command))
    if is_direct_extension(ext) {
      return Some({ program: command, arg_prefix: [], })
    }
    if is_batch_extension(ext) {
      return Some(spawn_for_extension(ext, command))
    }
    for candidate_ext in extensions {
      let candidate = command + candidate_ext
      if exists(candidate) {
        return Some(spawn_for_extension(candidate_ext, candidate))
      }
    }
    return None
  }
  // A bare name: walk PATH directory by directory and try every spawnable
  // PATHEXT extension in each, like cmd.exe does.
  for entry in path.split(";") {
    let dir = entry.trim().to_owned()
    if dir == "" {
      continue
    }
    for candidate_ext in extensions {
      let candidate = join_windows_dir(dir, command + candidate_ext)
      if exists(candidate) {
        return Some(spawn_for_extension(candidate_ext, candidate))
      }
    }
  }
  None
}

///|
/// One permission option offered by the agent.
priv struct AcpOption {
  option_id : String
  kind : String
}

///|
/// A permission request waiting for an answer from the gateway.
priv struct AcpPermission {
  /// The JSON-RPC id to answer, echoed back unchanged.
  rpc_id : Json
  options : Array[AcpOption]
  /// The gateway task this request belongs to.
  task_id : String
}

///|
/// One delegated task's state inside the agent process.
///
/// Each task gets its own ACP session, so tasks run concurrently inside one
/// child process. The struct is shared between `submit` (which drives the
/// prompt) and the reader (which routes notifications by session id), so its
/// fields are mutable.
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
/// The adapter advertises no file-system, terminal, or elicitation capability,
/// so the agent performs tool calls in its own process and asks for approval
/// through `session/request_permission`. That keeps the gateway out of the
/// tool-execution business.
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
  /// In-flight client requests: id -> the queue that receives the response.
  priv pending : Map[Int64, @aqueue.Queue[Json]]
  write_lock : @async.Mutex
  /// Serializes process spawn and the one-time handshake. Session creation
  /// and prompts of different tasks may then interleave.
  priv setup_lock : @async.Mutex
  /// Wakes the `run` host so it starts reading the child's stdout.
  priv demand : @aqueue.Queue[Unit]
  /// Signalled when the child exited and by `close`.
  priv child_gone : @aqueue.Queue[Unit]
  /// True while the `run` host is reading the current child's stdout. Only
  /// the host writes it, and the host is a single task.
  priv mut reading : Bool
  mut child : @process.OrphanProcess?
  mut next_id : Int64
  /// True once the current child answered `initialize`. Reset when it dies.
  mut initialized : Bool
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
    pending: Map([]),
    write_lock: @async.Mutex(),
    setup_lock: @async.Mutex(),
    demand: @aqueue.Queue(kind=Blocking(1)),
    child_gone: @aqueue.Queue(kind=Blocking(1)),
    reading: false,
    child: None,
    next_id: 1,
    initialized: false,
    last_stderr: "",
    closed: false,
  }
}

///|
pub fn AcpBackend::config(self : AcpBackend) -> AcpConfig {
  self.config
}

///|
/// True when the agent process is running and the handshake is done.
pub fn AcpBackend::is_ready(self : AcpBackend) -> Bool {
  self.child is Some(_) && self.initialized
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

///|
fn response_result(response : Map[String, Json]) -> Map[String, Json]? {
  match response.get("result") {
    Some(Json::Object(result)) => Some(result)
    _ => None
  }
}

///|
fn response_result_string(
  response : Map[String, Json],
  key : String,
) -> String? {
  match response_result(response) {
    Some(result) => string_field(result, key)
    None => None
  }
}

///|
fn response_error(response : Map[String, Json]) -> String? {
  match response.get("error") {
    Some(Json::Object(error)) =>
      match string_field(error, "message") {
        Some(message) => Some(message)
        None =>
          match error.get("code") {
            Some(Json::Number(code, ..)) => Some(code.to_string())
            _ => Some("unknown agent error")
          }
      }
    _ => None
  }
}

// ---------------------------------------------------------------------------
// Framing
// ---------------------------------------------------------------------------

///|
fn frame_request(id : Int64, method_name : String, params : Json) -> String {
  Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": Json::number(id.to_double()),
    "method": Json::string(method_name),
    "params": params,
  }).stringify() +
  "\n"
}

///|
fn frame_notification(method_name : String, params : Json) -> String {
  Json::object({
    "jsonrpc": Json::string("2.0"),
    "method": Json::string(method_name),
    "params": params,
  }).stringify() +
  "\n"
}

///|
fn frame_result(id : Json, result : Json) -> String {
  Json::object({ "jsonrpc": Json::string("2.0"), "id": id, "result": result }).stringify() +
  "\n"
}

///|
fn frame_error(id : Json, code : Int32, message : String) -> String {
  Json::object({
    "jsonrpc": Json::string("2.0"),
    "id": id,
    "error": Json::object({
      "code": Json::number(code.to_double()),
      "message": Json::string(message),
    }),
  }).stringify() +
  "\n"
}

///|
fn selected_outcome(option_id : String) -> Json {
  Json::object({
    "outcome": Json::object({
      "outcome": Json::string("selected"),
      "optionId": Json::string(option_id),
    }),
  })
}

///|
fn cancelled_outcome() -> Json {
  Json::object({
    "outcome": Json::object({ "outcome": Json::string("cancelled") }),
  })
}

///|
/// Render a JSON-RPC id for use inside a gateway request id.
fn id_token(id : Json) -> String {
  match id {
    Json::Number(value, ..) => value.to_int64().to_string()
    Json::String(value) => value
    _ => "0"
  }
}

// ---------------------------------------------------------------------------
// Transport
// ---------------------------------------------------------------------------

///|
async fn AcpBackend::send_line(self : AcpBackend, line : String) -> Unit {
  self.write_lock.acquire()
  defer self.write_lock.release()
  match self.child {
    Some(child) => child.stdin.text.write(line) catch { _ => () }
    None => ()
  }
}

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
/// The program and argument list to hand to `@process.spawn_orphan`.
///
/// On Windows the configured command is resolved through PATH and PATHEXT
/// first; see `resolve_windows_spawn`. Elsewhere the command is used as-is.
async fn AcpBackend::spawn_plan(self : AcpBackend) -> (String, Array[String]) {
  if !(@async.platform is Windows) {
    return (self.config.command, self.config.args)
  }
  let path = match @env.get_env_var("PATH") {
    Some(value) => value
    None => ""
  }
  let pathext = match @env.get_env_var("PATHEXT") {
    Some(value) => value
    None => ""
  }
  match
    resolve_windows_spawn(self.config.command, path, pathext, exists=async fn(
      file,
    ) {
      @fs.exists(file) catch {
        _ => false
      }
    }) {
    Some(plan) => {
      let args : Array[String] = []
      for arg in plan.arg_prefix {
        args.push(arg)
      }
      for arg in self.config.args {
        args.push(arg)
      }
      (plan.program, args)
    }
    None => (self.config.command, self.config.args)
  }
}

///|
/// Start the agent process if it is not running. Returns false when the
/// process could not be started; the failure is reported on `task_id` (empty
/// during warmup, where the first task reports it instead).
async fn AcpBackend::ensure_started(
  self : AcpBackend,
  task_id : String,
) -> Bool {
  match self.child {
    Some(_) => return true
    None => ()
  }
  let (program, args) = self.spawn_plan()
  try {
    let child = @process.spawn_orphan(
      program,
      args,
      inherit_env=self.config.inherit_env,
      stdin=@process.FeedFromParent,
      stdout=@process.Collect,
      stderr=@process.Collect,
      cwd=self.config.cwd,
      no_console_window=true,
    )
    self.child = Some(child)
    true
  } catch {
    error => {
      self.fail_task(
        task_id,
        @protocol.ErrorCode::ProviderUnavailable,
        "cannot start the ACP agent `" +
        self.config.command +
        "`: " +
        error.to_string(),
      )
      false
    }
  }
}

///|
/// Send one request and wait for its response. `timeout_ms = 0` waits forever.
/// Failures are reported on `task_id`.
async fn AcpBackend::request_with_id(
  self : AcpBackend,
  task_id : String,
  id : Int64,
  method_name : String,
  params : Json,
  timeout_ms : Int32,
) -> Map[String, Json]? {
  let slot : @aqueue.Queue[Json] = @aqueue.Queue(kind=Blocking(1))
  self.pending.set(id, slot)
  self.send_line(frame_request(id, method_name, params))
  let response : Json? = if timeout_ms > 0 {
    try @async.with_timeout_opt(timeout_ms) <| () => { slot.get() } catch {
      _ => None
    }
  } else {
    Some(slot.get())
  }
  match response {
    None => {
      self.pending.remove(id)
      self.fail_task(
        task_id,
        @protocol.ErrorCode::ProviderUnavailable,
        "ACP " + method_name + " timed out",
      )
      None
    }
    Some(frame) => {
      let map = match frame {
        Json::Object(map) => map
        _ => Map([])
      }
      match response_error(map) {
        Some(message) => {
          self.fail_task(
            task_id,
            @protocol.ErrorCode::InvalidEvent,
            "ACP " + method_name + " failed: " + message,
          )
          None
        }
        None => Some(map)
      }
    }
  }
}

///|
async fn AcpBackend::request(
  self : AcpBackend,
  task_id : String,
  method_name : String,
  params : Json,
  timeout_ms : Int32,
) -> Map[String, Json]? {
  let id = self.next_id
  self.next_id = id + 1
  self.request_with_id(task_id, id, method_name, params, timeout_ms)
}

///|
/// Read agent frames until the process exits.
///
/// The loop is hosted by `run`, one generation per child process. It never
/// exits on a frame: responses and notifications are routed to their waiters
/// and task queues, so prompts of several tasks can be in flight at once.
async fn AcpBackend::read_loop(self : AcpBackend) -> Unit {
  let reader = match self.child {
    Some(child) => child.stdout.text
    None => return
  }
  let mut eof = false
  for ;; {
    let line = reader.read_until("\n") catch {
      _ => {
        eof = true
        break
      }
    }
    match line {
      None => {
        eof = true
        break
      }
      Some(raw) => {
        let text = raw.trim_end().to_owned()
        if text != "" {
          self.handle_frame(text)
        }
      }
    }
  }
  if eof {
    self.resolve_on_exit()
  }
}

///|
/// Drain stderr so a chatty agent cannot block on a full pipe. The last line is
/// kept for error messages.
async fn AcpBackend::stderr_loop(self : AcpBackend) -> Unit {
  let reader = match self.child {
    Some(child) => child.stderr.text
    None => return
  }
  for ;; {
    let line = reader.read_until("\n") catch { _ => break }
    match line {
      None => break
      Some(raw) => {
        let text = raw.trim_end().to_owned()
        if text != "" {
          self.last_stderr = text
        }
      }
    }
  }
}

///|
/// Forget the child after it exited: fail every in-flight request, drop the
/// session routing, and wake the `run` host so the next task can start a
/// fresh agent.
async fn AcpBackend::resolve_on_exit(self : AcpBackend) -> Unit {
  match self.child {
    Some(child) => {
      child.stdin.close()
      child.stdout.close()
      child.stderr.close()
      child.close()
    }
    None => ()
  }
  self.child = None
  self.initialized = false
  self.turns.clear()
  self.sessions.clear()
  let waiting = self.pending.to_array()
  for entry in waiting {
    self.pending.remove(entry.0)
    entry.1.put(
      Json::object({
        "error": Json::object({
          "message": Json::string(
            "ACP agent exited" +
            (if self.last_stderr == "" { "" } else { ": " + self.last_stderr }),
          ),
        }),
      }),
    )
  }
  self.permissions.clear()
  let _ = self.child_gone.try_put(()) catch { _ => false }
}

// ---------------------------------------------------------------------------
// Inbound frames
// ---------------------------------------------------------------------------

///|
/// Handle one frame. A frame never ends the reader: prompts of several tasks
/// may be in flight, and each response is routed to its own waiter.
async fn AcpBackend::handle_frame(self : AcpBackend, raw : String) -> Unit {
  let parsed = @json.parse(raw) catch { _ => return }
  let map = match parsed {
    Json::Object(map) => map
    _ => return
  }
  match map.get("method") {
    Some(Json::String(method_name)) =>
      match map.get("id") {
        Some(id) => self.handle_agent_request(method_name, id, map)
        None => self.handle_notification(method_name, map)
      }
    _ => self.handle_response(map)
  }
}

///|
async fn AcpBackend::handle_response(
  self : AcpBackend,
  map : Map[String, Json],
) -> Unit {
  let id = match map.get("id") {
    Some(Json::Number(value, ..)) => value.to_int64()
    _ => return
  }
  match self.pending.remove_and_get(id) {
    Some(slot) => slot.put(Json::object(map))
    None => ()
  }
}

///|
/// The gateway task a session update belongs to, or None for a session that
/// is not live (already finished, or created by someone else).
fn AcpBackend::task_of_session(
  self : AcpBackend,
  params : Map[String, Json],
) -> String? {
  let session_id = match string_field(params, "sessionId") {
    Some(session_id) => session_id
    None => return None
  }
  self.sessions.get(session_id)
}

///|
async fn AcpBackend::handle_notification(
  self : AcpBackend,
  method_name : String,
  map : Map[String, Json],
) -> Unit {
  if method_name != "session/update" {
    return
  }
  let params = object_field(map, "params")
  let task_id = match self.task_of_session(params) {
    Some(task_id) => task_id
    None => return
  }
  let update = object_field(params, "update")
  let kind = match string_field(update, "sessionUpdate") {
    Some(value) => value
    None => return
  }
  if kind == "agent_message_chunk" {
    let content = object_field(update, "content")
    match string_field(content, "type") {
      Some("text") =>
        match string_field(content, "text") {
          Some(text) =>
            if text != "" {
              match self.turns.get(task_id) {
                Some(turn) => turn.text = turn.text + text
                None => ()
              }
              self
              .queue(task_id)
              .put(Some(@ports.BackendEvent::TextDelta(task_id~, text~)))
            }
          None => ()
        }
      _ => ()
    }
  } else if kind == "tool_call" || kind == "tool_call_update" {
    match string_field(update, "title") {
      Some(title) =>
        if title != "" {
          self
          .queue(task_id)
          .put(Some(@ports.BackendEvent::Progress(task_id~, text=title)))
        }
      None => ()
    }
  } else if kind == "session_info_update" {
    // OpenCode hides model-call retries inside a prompt that never times out.
    // Surface them as progress so a stalled provider is visible in the client
    // instead of looking like an agent that is still thinking.
    match object_field(update, "_meta").get("opencode/retry") {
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
  // Unknown update kinds are ignored on purpose: ACP adds new ones and an
  // older client must keep working.
}

///|
/// Answer a request initiated by the agent.
async fn AcpBackend::handle_agent_request(
  self : AcpBackend,
  method_name : String,
  id : Json,
  map : Map[String, Json],
) -> Unit {
  if method_name == "session/request_permission" {
    self.handle_permission_request(id, object_field(map, "params"))
  } else {
    // No fs, terminal, or elicitation capability was advertised, so the agent
    // must not call these. Answer anyway so it never waits forever.
    self.send_line(
      frame_error(id, -32601, "Majiwari does not implement " + method_name),
    )
  }
}

///|
async fn AcpBackend::handle_permission_request(
  self : AcpBackend,
  id : Json,
  params : Map[String, Json],
) -> Unit {
  let task_id = match self.task_of_session(params) {
    Some(task_id) => task_id
    None => {
      // The session is already gone; never leave the agent waiting.
      self.send_line(frame_result(id, cancelled_outcome()))
      return
    }
  }
  let tool_call = object_field(params, "toolCall")
  let operation = match string_field(tool_call, "kind") {
    Some(kind) => kind
    None => "other"
  }
  let description = match string_field(tool_call, "title") {
    Some(title) => title
    None => ""
  }
  let options : Array[AcpOption] = []
  match params.get("options") {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::Object(option) =>
            match
              (string_field(option, "optionId"), string_field(option, "kind")) {
              (Some(option_id), Some(kind)) =>
                options.push({ option_id, kind, })
              _ => ()
            }
          _ => ()
        }
      }
    _ => ()
  }
  let request_id = "p-" + id_token(id)
  self.permissions.set(request_id, { rpc_id: id, options, task_id, })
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
}

// ---------------------------------------------------------------------------
// Outbound requests
// ---------------------------------------------------------------------------

///|
fn initialize_params() -> Json {
  Json::object({
    "protocolVersion": Json::number(acp_protocol_version.to_double()),
    "clientCapabilities": Json::object({
      "fs": Json::object({
        "readTextFile": Json::boolean(false),
        "writeTextFile": Json::boolean(false),
      }),
      "terminal": Json::boolean(false),
    }),
    "clientInfo": Json::object({
      "name": Json::string("majiwari"),
      "title": Json::string("Majiwari"),
      "version": Json::string(@protocol.protocol_version),
    }),
  })
}

///|
fn new_session_params(cwd : String) -> Json {
  Json::object({ "cwd": Json::string(cwd), "mcpServers": Json::array([]) })
}

///|
fn prompt_params(session_id : String, instruction : String) -> Json {
  Json::object({
    "sessionId": Json::string(session_id),
    "prompt": Json::array([
      Json::object({
        "type": Json::string("text"),
        "text": Json::string(instruction),
      }),
    ]),
  })
}

///|
fn cancel_params(session_id : String) -> Json {
  Json::object({ "sessionId": Json::string(session_id) })
}

// ---------------------------------------------------------------------------
// BackendPort
// ---------------------------------------------------------------------------

///|
/// Host the child's stdout and stderr readers until the child exits or the
/// backend closes.
///
/// The gateway spawns `run` once per session and never awaits it. `warmup` and
/// `submit` start the child and signal `demand`; this loop then hosts one
/// reader generation per child process. When the child dies, the loop waits
/// for the next demand and starts a fresh agent, so a crashed agent is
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
    if self.reading || self.child is None {
      // A stale signal, or nothing to read yet: the spawner signals again
      // once the child exists.
      continue
    }
    self.reading = true
    @async.with_task_group() <| group => {
      group.spawn_bg(no_wait=true) <| () => { self.stderr_loop() }
      group.spawn_bg(no_wait=true) <| () => { self.read_loop() }
      // Park until the child exits or the backend closes; the group then
      // cancels both readers.
      let _ = self.child_gone.get()
    }
    self.reading = false
  }
}

///|
/// Start the agent and finish the handshake before the first task, so the
/// first real task does not pay the process and handshake cost.
pub async fn AcpBackend::warmup(self : AcpBackend) -> Unit {
  if self.closed {
    return
  }
  self.setup_lock.acquire()
  defer self.setup_lock.release()
  // The child must exist before the reader starts, otherwise the reader sees
  // `child = None` and exits instead of consuming the initialize response.
  if !self.ensure_started("") {
    return
  }
  // Wake the reader host. The initialize response is buffered in the pipe
  // until the reader is up, so ordering does not matter.
  let _ = self.demand.try_put(()) catch { _ => false }
  let _ = self.ensure_initialized("")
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
  let responded = match
    self.request(task_id, "initialize", initialize_params(), 20000) {
    Some(response) => response
    None => return false
  }
  if response_result(responded) is None {
    self.fail_task(
      task_id,
      @protocol.ErrorCode::InvalidEvent,
      "ACP initialize returned no result",
    )
    return false
  }
  self.initialized = true
  true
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

///|
/// Run one task in its own ACP session.
///
/// Several submits may interleave: the spawn and the handshake are serialized
/// by `setup_lock`, while `session/new` and `session/prompt` run per task.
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
  // The child must exist before the reader starts, otherwise the reader sees
  // `child = None` and exits instead of consuming the responses.
  if !self.ensure_started(task_id) {
    self.setup_lock.release()
    self.forget_turn(task_id, turn)
    return
  }
  // Wake the reader host. Responses are buffered in the pipe until the reader
  // is up, so ordering does not matter.
  let _ = self.demand.try_put(()) catch { _ => false }
  if !self.ensure_initialized(task_id) {
    self.setup_lock.release()
    self.forget_turn(task_id, turn)
    return
  }
  self.setup_lock.release()
  // From here the task runs independently of the other tasks.
  let created = self.request(
    task_id,
    "session/new",
    new_session_params(self.config.cwd),
    30000,
  )
  let session_id = match created {
    Some(response) => response_result_string(response, "sessionId")
    None => None
  }
  let session_id = match session_id {
    Some(session_id) => session_id
    None => {
      // `request` reports timeouts and agent errors; a missing field still
      // needs its own failure.
      self.fail_task(
        task_id,
        @protocol.ErrorCode::InvalidEvent,
        "ACP session/new returned no sessionId",
      )
      self.forget_turn(task_id, turn)
      return
    }
  }
  turn.session_id = session_id
  self.sessions.set(session_id, task_id)
  if self.config.model != "" {
    let selected = self.request(
      task_id,
      "session/set_config_option",
      Json::object({
        "sessionId": Json::string(session_id),
        "configId": Json::string("model"),
        "value": Json::string(self.config.model),
      }),
      15000,
    )
    if selected is None {
      self.forget_turn(task_id, turn)
      return
    }
  }
  if turn.cancelled {
    // Cancelled while the session was being created. End the submission and
    // stop the unused session.
    self.send_line(
      frame_notification("session/cancel", cancel_params(session_id)),
    )
    queue.put(Some(@ports.BackendEvent::TextDone(task_id~, text="")))
    queue.put(Some(@ports.BackendEvent::Completed(task_id~)))
    self.forget_turn(task_id, turn)
    return
  }
  // The prompt runs without a timeout: the agent may work for minutes. It
  // ends when its response arrives, when the task is cancelled (the agent
  // answers `session/cancel`), or when the child dies (the pending request
  // fails).
  let prompt_id = self.next_id
  self.next_id = prompt_id + 1
  let response = self.request_with_id(
    task_id,
    prompt_id,
    "session/prompt",
    prompt_params(session_id, instruction),
    0,
  )
  self.forget_turn(task_id, turn)
  match response {
    None => return
    Some(_) => ()
  }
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
      self.send_line(frame_result(entry.1.rpc_id, cancelled_outcome()))
    }
  }
  if turn.session_id != "" {
    self.send_line(
      frame_notification("session/cancel", cancel_params(turn.session_id)),
    )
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
/// Pick the agent option that matches the gateway decision.
///
/// Returns "" when the agent offered nothing compatible, which the caller turns
/// into a `cancelled` outcome so the agent never treats silence as approval.
fn choose_option(
  options : Array[AcpOption],
  decision : @ports.PermissionDecision,
) -> String {
  let preferred : Array[String] = match decision {
    @ports.PermissionDecision::AllowOnce => ["allow_once"]
    @ports.PermissionDecision::AllowTask => ["allow_always", "allow_once"]
    @ports.PermissionDecision::AllowSession => ["allow_always", "allow_once"]
    @ports.PermissionDecision::Deny => ["reject_once", "reject_always"]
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
    self.send_line(frame_result(slot.rpc_id, cancelled_outcome()))
  } else {
    self.send_line(frame_result(slot.rpc_id, selected_outcome(chosen)))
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
/// Stop the child process and release its pipes.
///
/// Closing stdin asks the agent to exit. If it does not within the grace
/// period, kill it: a gateway session must not leak an agent process.
async fn AcpBackend::terminate(self : AcpBackend) -> Unit {
  let child = match self.child {
    Some(child) => child
    None => return
  }
  child.stdin.close()
  child.stdout.close()
  child.stderr.close()
  let pid = child.pid
  let exited = try
    @async.with_timeout_opt(1500) <| () => { @process.wait_pid(pid) }
  catch {
    _ => None
  }
  if exited is None {
    kill_pid(pid)
  }
  child.close()
  self.child = None
}

///|
async fn kill_pid(pid : Int32) -> Unit {
  let (command, args) = if @async.platform is Windows {
    ("taskkill", ["/PID", pid.to_string(), "/T", "/F"])
  } else {
    ("kill", ["-9", pid.to_string()])
  }
  try {
    let _ = @process.run(
      command,
      args,
      stdout=@process.Discard,
      stderr=@process.Discard,
    )
  } catch {
    _ => ()
  }
}

///|
/// Stop everything: cancel every live session and pending permission, wake
/// the reader host, kill the child, and close every task queue so no consumer
/// waits on a dead backend.
pub async fn AcpBackend::close(self : AcpBackend) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  let permissions = self.permissions.to_array()
  for entry in permissions {
    self.permissions.remove(entry.0)
    self.send_line(frame_result(entry.1.rpc_id, cancelled_outcome()))
  }
  let turns = self.turns.to_array()
  for entry in turns {
    if entry.1.session_id != "" {
      self.send_line(
        frame_notification("session/cancel", cancel_params(entry.1.session_id)),
      )
    }
  }
  // Wake the reader host; the group cancellation ends the readers.
  let _ = self.child_gone.try_put(()) catch { _ => false }
  self.terminate()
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
