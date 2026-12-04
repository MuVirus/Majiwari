///|
/// Opens one upstream session for a client session.
///
/// The second argument is the tool list the gateway wants registered, or `None`
/// when no backend is configured. The last two are the per-session realtime
/// model and voice overrides (`""` means the process default). `cmd/` supplies
/// this so `gateway/` never imports a provider package.
pub type ProviderFactory = async (String, Json?, String, String) -> Result[
  &@ports.RealtimeProvider,
  @ports.ProviderFailure,
]

///|
/// Opens one agent backend for a client session. The arguments are the session
/// id, the resolved backend id, the resolved working directory (`""` when the
/// backend does not use one), the resolved ACP agent profile id (`""` when the
/// backend is not `acp` or the deployment has no agent catalog), and the
/// per-session ACP model override (`""` means the process default). `None`
/// means the deployment has no backend and `delegate_task` is not offered to
/// the model.
pub type BackendFactory = async (String, String, String, String, String) -> Result[
  &@ports.BackendPort,
  @ports.ProviderFailure,
]

///|
/// How many northbound events may queue before the provider reader blocks.
/// This is the backpressure bound from `docs/architecture.md`.
pub let outbound_capacity : Int32 = 256

///|
/// Start the gateway and serve until the process is stopped.
///
/// `static_root` is the directory holding the browser client. When omitted,
/// only the API routes are served.
pub async fn run_gateway(
  bind : String,
  open_provider : ProviderFactory,
  open_backend? : BackendFactory,
  static_root? : String,
  max_sessions~ : Int32 = default_max_sessions,
  max_tasks_per_session~ : Int32 = default_max_tasks_per_session,
  max_running_tasks~ : Int32 = default_max_running_tasks,
  progress_flush_ms~ : Int32 = default_progress_flush_ms,
  progress_announce_ms~ : Int32 = default_progress_announce_ms,
  auth_token~ : String = "",
  workspaces~ : Workspaces = Workspaces::disabled(),
  backends~ : BackendCatalog = BackendCatalog::disabled(),
  selections~ : SelectionCatalog = SelectionCatalog::disabled(),
) -> Unit {
  let addr = @socket.Addr::parse(bind)
  let server = @http.Server(addr)
  println("[gateway] listening on " + bind)
  match (open_backend, static_root) {
    (Some(backend), Some(root)) =>
      serve(
        server,
        open_provider,
        open_backend=backend,
        static_root=root,
        max_sessions~,
        max_tasks_per_session~,
        max_running_tasks~,
        progress_flush_ms~,
        progress_announce_ms~,
        auth_token~,
        workspaces~,
        backends~,
        selections~,
      )
    (Some(backend), None) =>
      serve(
        server,
        open_provider,
        open_backend=backend,
        max_sessions~,
        max_tasks_per_session~,
        max_running_tasks~,
        progress_flush_ms~,
        progress_announce_ms~,
        auth_token~,
        workspaces~,
        backends~,
        selections~,
      )
    (None, Some(root)) =>
      serve(
        server,
        open_provider,
        static_root=root,
        max_sessions~,
        max_tasks_per_session~,
        max_running_tasks~,
        progress_flush_ms~,
        progress_announce_ms~,
        auth_token~,
        workspaces~,
        backends~,
        selections~,
      )
    (None, None) =>
      serve(
        server,
        open_provider,
        max_sessions~,
        max_tasks_per_session~,
        max_running_tasks~,
        progress_flush_ms~,
        progress_announce_ms~,
        auth_token~,
        workspaces~,
        backends~,
        selections~,
      )
  }
}

///|
/// Serve on an already-bound server. Tests use this with port 0 so they can
/// read the assigned port before connecting.
pub async fn serve(
  server : @http.Server,
  open_provider : ProviderFactory,
  open_backend? : BackendFactory,
  static_root? : String,
  max_sessions~ : Int32 = default_max_sessions,
  max_tasks_per_session~ : Int32 = default_max_tasks_per_session,
  max_running_tasks~ : Int32 = default_max_running_tasks,
  progress_flush_ms~ : Int32 = default_progress_flush_ms,
  progress_announce_ms~ : Int32 = default_progress_announce_ms,
  auth_token~ : String = "",
  workspaces~ : Workspaces = Workspaces::disabled(),
  backends~ : BackendCatalog = BackendCatalog::disabled(),
  selections~ : SelectionCatalog = SelectionCatalog::disabled(),
) -> Unit {
  let limiter = SessionLimiter::new(max_sessions)
  server.run_forever((request, conn) => {
    let path = route_path(request.path)
    match (request.meth, path) {
      (Get, "/api/health") => handle_health(conn, limiter, selections)
      (Get, "/api/backends") =>
        if !request_authorized(request.path, request.headers, auth_token) {
          respond(
            conn, 401, "Unauthorized", "application/json", "{\"error\":\"unauthorized\"}",
          )
        } else {
          respond(conn, 200, "OK", "application/json", backends.json())
        }
      (Get, "/api/fs/roots") =>
        if !request_authorized(request.path, request.headers, auth_token) {
          respond(
            conn, 401, "Unauthorized", "application/json", "{\"error\":\"unauthorized\"}",
          )
        } else {
          let payload = roots_payload(
            workspaces.default_root(),
            backends.any_requires_workspace(),
          )
          respond(conn, 200, "OK", "application/json", payload.stringify())
        }
      (Get, "/api/fs/list") =>
        if !request_authorized(request.path, request.headers, auth_token) {
          respond(
            conn, 401, "Unauthorized", "application/json", "{\"error\":\"unauthorized\"}",
          )
        } else {
          handle_fs_list(request, conn)
        }
      (Get, "/api/realtime") =>
        if !request_authorized(request.path, request.headers, auth_token) {
          respond(
            conn, 401, "Unauthorized", "application/json", "{\"error\":\"unauthorized\"}",
          )
        } else {
          match open_backend {
            Some(backend) =>
              handle_realtime(
                request,
                conn,
                open_provider,
                limiter,
                max_tasks_per_session,
                max_running_tasks,
                progress_flush_ms,
                progress_announce_ms,
                workspaces,
                backends,
                selections,
                open_backend=backend,
              )
            None =>
              handle_realtime(
                request, conn, open_provider, limiter, max_tasks_per_session, max_running_tasks,
                progress_flush_ms, progress_announce_ms, workspaces, backends, selections,
              )
          }
        }
      (Get, path) =>
        match static_root {
          Some(root) => handle_static(conn, root, path)
          None => handle_not_found(conn)
        }
      _ => handle_not_found(conn)
    }
  })
}

///|
/// The request target without its query string. Routing must not treat
/// `?token=...` as part of the endpoint path.
fn route_path(path : String) -> String {
  match path.find("?") {
    Some(index) => path[:index].to_owned()
    None => path
  }
}

///|
/// Read the bearer token from `Authorization` or the `token` query parameter.
/// Browsers cannot set an Authorization header on a WebSocket, so the query
/// form is the one the bundled client uses.
fn request_token(path : String, headers : @http.Headers) -> String? {
  match headers.get(@http.CaseInsensitiveString("Authorization")) {
    Some(value) if value.has_prefix("Bearer ") => {
      let token = value[7:].trim().to_owned()
      if token != "" {
        Some(token)
      } else {
        query_token(path)
      }
    }
    _ => query_token(path)
  }
}

///|
fn query_param(path : String, key : String) -> String? {
  match path.find("?") {
    Some(index) => {
      for pair in path[index + 1:].split("&") {
        match pair.find("=") {
          Some(equals) =>
            if pair[:equals] == key {
              return Some(pair[equals + 1:].to_owned())
            }
          None => ()
        }
      }
      None
    }
    None => None
  }
}

///|
fn query_token(path : String) -> String? {
  query_param(path, "token")
}

///|
/// An empty configured token disables authentication. Otherwise the client
/// must present the same token; a mismatch is rejected before the WebSocket
/// upgrade so the process never allocates a session for it.
fn request_authorized(
  path : String,
  headers : @http.Headers,
  expected : String,
) -> Bool {
  if expected == "" {
    true
  } else {
    match request_token(path, headers) {
      Some(token) => token == expected
      None => false
    }
  }
}

///|
/// `GET /api/fs/list?path=...`. The query value is percent-decoded because
/// browsers encode `D:\work` as `D%3A%5Cwork`.
async fn handle_fs_list(
  request : @http.RequestHeader,
  conn : @http.ServerConnection,
) -> Unit {
  let raw = match query_param(request.path, "path") {
    Some(value) => percent_decode(value)
    None => {
      respond(
        conn, 400, "Bad Request", "application/json", "{\"error\":\"path is required\"}",
      )
      return
    }
  }
  match list_directory(raw) {
    Ok(listing) =>
      respond(
        conn,
        200,
        "OK",
        "application/json",
        listing.payload().stringify(),
      )
    Err(message) => {
      let (code, reason) = if message.has_prefix("workspace does not exist") ||
        message.has_prefix("workspace is not a directory") {
        (404, "Not Found")
      } else if message.has_prefix("cannot read directory") {
        (403, "Forbidden")
      } else {
        (400, "Bad Request")
      }
      respond(
        conn,
        code,
        reason,
        "application/json",
        Json::object({ "error": Json::string(message) }).stringify(),
      )
    }
  }
}

///|
/// Byte length, not UTF-16 code units: `Content-Length` counts bytes.
fn byte_length(text : String) -> Int32 {
  @utf8.encode(text).length()
}

///|
async fn respond(
  conn : @http.ServerConnection,
  code : Int32,
  reason : String,
  content_type : String,
  body : String,
) -> Unit {
  conn.send_response(
    code,
    reason,
    extra_headers=Map([
      (@http.CaseInsensitiveString("Content-Type"), content_type),
      (
        @http.CaseInsensitiveString("Content-Length"),
        byte_length(body).to_string(),
      ),
    ]),
  )
  conn.text.write(body)
}

///|
async fn handle_health(
  conn : @http.ServerConnection,
  limiter : SessionLimiter,
  selections : SelectionCatalog,
) -> Unit {
  respond(
    conn,
    200,
    "OK",
    "application/json",
    health_json(limiter~, selections~),
  )
}

///|
async fn handle_not_found(conn : @http.ServerConnection) -> Unit {
  respond(
    conn, 404, "NotFound", "application/json", "{\"error\":\"not_found\"}",
  )
}

///|
/// Map a generated file name to its content type. Unknown extensions are
/// served as opaque bytes rather than being guessed.
fn static_mime(name : String) -> String {
  let extension = match name.rev_find(".") {
    Some(index) => name[index + 1:].to_owned()
    None => ""
  }
  match extension {
    "html" => "text/html; charset=utf-8"
    "js" => "text/javascript; charset=utf-8"
    "css" => "text/css; charset=utf-8"
    "json" | "map" => "application/json; charset=utf-8"
    "svg" => "image/svg+xml"
    "png" => "image/png"
    "ico" => "image/x-icon"
    _ => "application/octet-stream"
  }
}

///|
/// Resolve a request path to a single file name inside `static_root`.
/// Separators, `..`, and absolute paths are rejected, so the result can never
/// name a directory or escape the generated directory.
fn static_file(path : String) -> (String, String)? {
  let relative = if path.has_prefix("/") { path[1:].to_owned() } else { path }
  let name = if relative == "" { "index.html" } else { relative }
  guard !name.contains("..") else { return None }
  guard !name.contains("/") && !name.contains("\\") else { return None }
  guard !is_absolute_path(name) else { return None }
  Some((name, static_mime(name)))
}

///|
async fn handle_static(
  conn : @http.ServerConnection,
  root : String,
  path : String,
) -> Unit {
  let (name, content_type) = match static_file(path) {
    Some(entry) => entry
    None => {
      handle_not_found(conn)
      return
    }
  }
  let resolved = @fs.realpath(root + "/" + name) catch {
    _ => {
      handle_not_found(conn)
      return
    }
  }
  let root_real = @fs.realpath(root) catch {
    _ => {
      handle_not_found(conn)
      return
    }
  }
  let prefix = root_real.replace_all(old="\\", new="/") + "/"
  let candidate = resolved.replace_all(old="\\", new="/")
  if !candidate.has_prefix(prefix) {
    handle_not_found(conn)
    return
  }
  let body = @fs.read_text(candidate) catch {
    _ => {
      handle_not_found(conn)
      return
    }
  }
  respond(conn, 200, "OK", content_type, body)
}

///|
async fn send_event(
  ws : @websocket.Conn,
  event : @protocol.ServerEvent,
) -> Unit {
  ws.send_text(@protocol.encode_server_event_string(event))
}

///|
async fn send_error(
  ws : @websocket.Conn,
  code : @protocol.ErrorCode,
  message : String,
  retryable : Bool,
) -> Unit {
  send_event(ws, @protocol.ServerEvent::Error(code~, message~, retryable~))
}

///|
/// One client connection: handshake, then bridge client and provider.
async fn handle_realtime(
  request : @http.RequestHeader,
  conn : @http.ServerConnection,
  open_provider : ProviderFactory,
  limiter : SessionLimiter,
  max_tasks_per_session : Int32,
  max_running_tasks : Int32,
  progress_flush_ms : Int32,
  progress_announce_ms : Int32,
  workspaces : Workspaces,
  backends : BackendCatalog,
  selections : SelectionCatalog,
  open_backend? : BackendFactory,
) -> Unit {
  let ws = @websocket.from_http_server(request, conn) catch {
    _ => {
      handle_not_found(conn)
      return
    }
  }
  defer ws.close()
  // 1. Handshake. The first frame must be `session.hello`.
  let hello = match read_client_event(ws) {
    None => return
    Some(Err(error)) => {
      send_error(ws, protocol_error_code(error), error.to_string(), false)
      return
    }
    Some(
      Ok(
        Some(
          @protocol.ClientEvent::Hello(
            request_id~,
            protocol_version~,
            capabilities~,
            backend~,
            workspace~,
            agent~,
            realtime_model~,
            realtime_voice~,
            acp_model~,
          ),
        ),
      ),
    ) =>
      (
        request_id, protocol_version, capabilities, backend, workspace, agent, realtime_model,
        realtime_voice, acp_model,
      )
    Some(Ok(_)) => {
      send_error(
        ws,
        @protocol.ErrorCode::HandshakeRequired,
        "first event must be session.hello",
        false,
      )
      return
    }
  }
  let (
    request_id,
    protocol_version,
    client_capabilities,
    requested_backend,
    requested_workspace,
    requested_agent,
    requested_model,
    requested_voice,
    requested_acp_model,
  ) = hello
  if !@protocol.is_compatible_version(protocol_version) {
    send_error(
      ws,
      @protocol.ErrorCode::UnsupportedVersion,
      "unsupported protocol version " + protocol_version,
      false,
    )
    return
  }
  // Per-session selections are honored only when the client declares the
  // capability. Old clients keep the process defaults exactly as before.
  let (realtime_model, realtime_voice) = if client_capabilities.contains(
      @protocol.capability_model_select,
    ) {
    match
      selections.resolve(
        requested_model.unwrap_or(""),
        requested_voice.unwrap_or(""),
      ) {
      Ok(pair) => pair
      Err(message) => {
        send_error(ws, @protocol.ErrorCode::InvalidEvent, message, false)
        return
      }
    }
  } else {
    ("", "")
  }
  let acp_model = if client_capabilities.contains(
      @protocol.capability_model_select,
    ) {
    requested_acp_model.unwrap_or("")
  } else {
    ""
  }
  let backend_entry = match backends.resolve(requested_backend) {
    Ok(entry) => entry
    Err(message) => {
      send_error(ws, @protocol.ErrorCode::BackendUnavailable, message, false)
      return
    }
  }
  // A workspace is only meaningful for backends that touch the filesystem. For
  // `none` the requested value is ignored so a stale client setting
  // never blocks a session.
  let workspace = if backend_entry.requires_workspace {
    match workspaces.resolve(requested_workspace) {
      Ok(path) => path
      Err(message) => {
        send_error(ws, @protocol.ErrorCode::WorkspaceDenied, message, false)
        return
      }
    }
  } else {
    ""
  }
  // Agent selection is acp-only. Deployments without an advertised catalog
  // keep their old behavior: a client that omits `agent` still connects.
  let agent_id = if backend_entry.id == "acp" && !backends.agents.is_empty() {
    match backends.agents.resolve(requested_agent) {
      Ok(id) => id
      Err(message) => {
        send_error(ws, @protocol.ErrorCode::InvalidEvent, message, false)
        return
      }
    }
  } else {
    ""
  }
  if !limiter.try_acquire() {
    send_error(
      ws,
      @protocol.ErrorCode::SessionLimit,
      "session limit reached (max " +
      limiter.max().to_string() +
      "); retry after another session closes",
      true,
    )
    return
  }
  defer limiter.release()
  let session_id = next_session_id()
  let backend = if backend_entry.id == "none" {
    None
  } else {
    match open_backend {
      Some(factory) =>
        match
          factory(session_id, backend_entry.id, workspace, agent_id, acp_model) {
          Ok(backend) => Some(backend)
          Err(failure) => {
            println(
              "[gateway] backend unavailable, continuing without tools: " +
              failure.message,
            )
            None
          }
        }
      None => None
    }
  }
  let tools = match backend {
    Some(_) => Some(Json::array(task_tools()))
    None => None
  }
  let provider = match
    open_provider(session_id, tools, realtime_model, realtime_voice) {
    Ok(provider) => provider
    Err(failure) => {
      match backend {
        Some(backend) => backend.close() catch { _ => () }
        None => ()
      }
      send_error(ws, failure.code, failure.message, failure.retryable)
      return
    }
  }
  let capabilities = negotiate_capabilities(client_capabilities)
  send_event(
    ws,
    @protocol.ServerEvent::Ready(
      request_id~,
      session_id~,
      protocol_version=@protocol.protocol_version,
      capabilities~,
      backend=backend_entry.id,
      workspace~,
    ),
  )
  bridge(
    ws, provider, session_id, capabilities, max_tasks_per_session, max_running_tasks,
    progress_flush_ms, progress_announce_ms, backend,
  )
  provider.close()
  match backend {
    Some(backend) => backend.close() catch { _ => () }
    None => ()
  }
}

///|
/// The single tool the gateway offers the realtime coordinator.
///
/// The model is told to hand real work to the backend instead of pretending to
/// do it. Small talk stays in the realtime model so latency stays low.
pub fn delegate_task_tool() -> Json {
  Json::object({
    "type": Json::string("function"),
    "function": Json::object({
      "name": Json::string("delegate_task"),
      "description": Json::string(
        "Hand a multi-step task to the background agent. Use this when the user asks you to actually do something that needs tools, files, code, or current information. Do not use it for small talk or questions you can answer yourself.",
      ),
      "parameters": Json::object({
        "type": Json::string("object"),
        "properties": Json::object({
          "instruction": Json::object({
            "type": Json::string("string"),
            "description": Json::string(
              "A self-contained instruction for the agent. Include all context it needs, because it cannot hear the conversation.",
            ),
          }),
        }),
        "required": Json::array([Json::string("instruction")]),
        "additionalProperties": Json::boolean(false),
      }),
    }),
  })
}

///|
/// Ask the coordinator to report the latest state of a delegated task.
pub fn get_agent_task_status_tool() -> Json {
  Json::object({
    "type": Json::string("function"),
    "function": Json::object({
      "name": Json::string("get_agent_task_status"),
      "description": Json::string(
        "Look up the latest state of work previously accepted by delegate_task. Use this when the user asks how it is going or what the result was. Do not guess a task id; omit it to read the most recent task.",
      ),
      "parameters": Json::object({
        "type": Json::string("object"),
        "properties": Json::object({
          "task_id": Json::object({
            "type": Json::string("string"),
            "description": Json::string(
              "A task id returned by delegate_task or an earlier status result. Omit to use the most recent task.",
            ),
          }),
          "list_all": Json::object({
            "type": Json::string("boolean"),
            "description": Json::string(
              "Set true to list the recent tasks in this session instead of one task.",
            ),
          }),
        }),
        "required": Json::array([]),
        "additionalProperties": Json::boolean(false),
      }),
    }),
  })
}

///|
/// Ask the coordinator to cancel one task or all work in this session.
pub fn cancel_agent_task_tool() -> Json {
  Json::object({
    "type": Json::string("function"),
    "function": Json::object({
      "name": Json::string("cancel_agent_task"),
      "description": Json::string(
        "Cancel work previously accepted by delegate_task. Use this when the user explicitly asks to stop or abandon it. Omit task_id to cancel the most recent unfinished task; set all=true to cancel every queued and running task in this session.",
      ),
      "parameters": Json::object({
        "type": Json::string("object"),
        "properties": Json::object({
          "task_id": Json::object({
            "type": Json::string("string"),
            "description": Json::string(
              "The task to cancel. Omit to cancel the most recent unfinished task.",
            ),
          }),
          "all": Json::object({
            "type": Json::string("boolean"),
            "description": Json::string(
              "Set true to cancel every running and queued task in this session.",
            ),
          }),
        }),
        "required": Json::array([]),
        "additionalProperties": Json::boolean(false),
      }),
    }),
  })
}

///|
/// Every tool offered when an agent backend is configured. Order is stable so
/// provider request snapshots are easy to compare.
pub fn task_tools() -> Array[Json] {
  [delegate_task_tool(), get_agent_task_status_tool(), cancel_agent_task_tool()]
}

///|
/// Intersect the client's capabilities with ours, preserving our order.
pub fn negotiate_capabilities(client : Array[String]) -> Array[String] {
  let result : Array[String] = []
  for capability in @protocol.all_capabilities() {
    if client.contains(capability) {
      result.push(capability)
    }
  }
  result
}

///|
/// Map a decode failure to a contract error code.
fn protocol_error_code(error : @protocol.ProtocolError) -> @protocol.ErrorCode {
  match error {
    UnsupportedVersion(_) => @protocol.ErrorCode::UnsupportedVersion
    InvalidJson(_) | MissingField(_) | InvalidField(_, _) =>
      @protocol.ErrorCode::InvalidEvent
  }
}

///|
/// Read one client frame.
///
/// `None` means the transport closed. `Some(Err(_))` means the frame was
/// readable but not a valid event, which the caller must report to the client
/// instead of closing silently.
async fn read_client_event(
  ws : @websocket.Conn,
) -> Result[@protocol.ClientEvent?, @protocol.ProtocolError]? {
  let raw = ws.recv().text.read_all() catch { _ => return None }
  Some(Ok(@protocol.decode_client_event(raw)) catch { error => Err(error) })
}

///|
/// The gateway asks the client and waits this long before treating a permission
/// request as denied.
pub let permission_timeout_ms : Int32 = 60000

///|
/// A client answer to one `permission.request`.
priv struct PermissionAnswer {
  request_id : String
  decision : @ports.PermissionDecision
  /// `client`, `timeout`, `policy`, or `cancelled`.
  source : String
}

///|
/// The latest state of one delegated task. Kept for status queries and for
/// making cancellation idempotent. Mutated in place so the flusher and the
/// progress ticker observe the same record.
priv struct TaskRecord {
  task_id : String
  mut status : String
  mut text : String
  mut step : String
  /// `step` and `text` at the last progress announcement, so the ticker only
  /// speaks when something changed.
  mut announced : String
}

///|
/// State shared by the pumps of one client session.
priv struct SessionFlow {
  outbound : @aqueue.Queue[@protocol.ServerEvent?]
  session_id : String
  answers : @aqueue.Queue[PermissionAnswer]
  /// The request id the gateway is waiting on, or "" when none.
  pending_permission : Ref[String]
  /// Serializes permission prompts: one dialog at a time, a second task that
  /// needs approval waits here while the first prompt is on screen.
  permission_lock : @async.Mutex
  /// Set once the client allows everything for the rest of the session.
  session_allow : Ref[Bool]
  /// True when the client advertised `realtime.permission`, so the gateway may
  /// ask. A client that did not is denied by policy instead of waiting.
  can_ask : Bool
  /// Latest state by task id. Updated in place so a status tool call sees the
  /// same facts the client last saw.
  tasks : Ref[Map[String, TaskRecord]]
  /// Task ids in acceptance order, used to find the most recent task.
  task_order : Ref[Array[String]]
  /// Running tasks whose `text` or `step` changed since the last flush.
  dirty : Ref[Map[String, Bool]]
  /// Texts waiting to be injected into the voice conversation: task results
  /// and periodic progress notes, serialized and merged by the announcer.
  announcements : @aqueue.Queue[String?]
}

///|
/// One accepted `delegate_task`, waiting for a free task runner.
priv struct TaskJob {
  task_id : String
  instruction : String
}

///|
/// How one delegated task ended. The runner turns this into either a spoken
/// background result or silence.
priv enum TaskOutcome {
  Completed(text~ : String)
  Failed(message~ : String)
  Cancelled
}

///|
/// Record a task state change and emit it to the client immediately. Used for
/// lifecycle transitions; progress during a run marks `dirty` instead, so the
/// flusher can coalesce it. An update that the store rejects (the task is
/// already cancelled) emits nothing.
async fn SessionFlow::task_updated(
  self : SessionFlow,
  task_id : String,
  status : String,
  text : String,
  step : String,
) -> Unit {
  match self.task_store(task_id, status, text, step) {
    Some(record) =>
      self.outbound.put(
        Some(
          @protocol.ServerEvent::TaskUpdated(
            session_id=self.session_id,
            task_id=record.task_id,
            status=record.status,
            text=record.text,
            step=record.step,
          ),
        ),
      )
    None => ()
  }
}

///|
/// Update the stored record, creating it on first sight. Once cancelled, the
/// record is final: late running/completed updates must not resurrect the
/// task, and the terminal event must not be announced twice. Returns `None`
/// when the update was rejected.
fn SessionFlow::task_store(
  self : SessionFlow,
  task_id : String,
  status : String,
  text : String,
  step : String,
) -> TaskRecord? {
  let existing = self.tasks.val.get(task_id)
  match existing {
    Some(record) if record.status == "cancelled" => return None
    _ => ()
  }
  match existing {
    Some(record) => {
      record.status = status
      record.text = text
      record.step = step
      Some(record)
    }
    None => {
      let record : TaskRecord = { task_id, status, text, step, announced: "", }
      self.tasks.val.set(task_id, record)
      self.task_order.val.push(task_id)
      Some(record)
    }
  }
}

///|
/// Record progress of a running task without emitting; the flusher coalesces
/// dirty tasks into one `task.updated` per tick.
fn SessionFlow::task_progress(
  self : SessionFlow,
  task_id : String,
  text : String,
  step : String,
) -> Unit {
  match self.task_store(task_id, "running", text, step) {
    Some(_) => self.dirty.val.set(task_id, true)
    None => ()
  }
}

///|
fn SessionFlow::task_status(self : SessionFlow, task_id : String) -> String? {
  match self.tasks.val.get(task_id) {
    Some(record) => Some(record.status)
    None => None
  }
}

///|
fn SessionFlow::is_cancelled(self : SessionFlow, task_id : String) -> Bool {
  match self.task_status(task_id) {
    Some(status) => status == "cancelled"
    None => false
  }
}

///|
fn SessionFlow::latest_task_id(self : SessionFlow) -> String? {
  let order = self.task_order.val
  let mut index = order.length() - 1
  while index >= 0 {
    let task_id = order[index]
    if self.tasks.val.contains(task_id) {
      return Some(task_id)
    }
    index = index - 1
  }
  None
}

///|
/// The most recently accepted task that has not reached a terminal state,
/// preferring running over queued.
fn SessionFlow::latest_active_task_id(self : SessionFlow) -> String? {
  let order = self.task_order.val
  let mut index = order.length() - 1
  let mut queued : String? = None
  while index >= 0 {
    let task_id = order[index]
    match self.tasks.val.get(task_id) {
      Some(record) =>
        if record.status == "running" {
          return Some(task_id)
        } else if record.status == "queued" && queued is None {
          queued = Some(task_id)
        }
      None => ()
    }
    index = index - 1
  }
  queued
}

///|
/// Run the pumps until the session ends.
///
/// - client reader: decodes client events and drives the provider
/// - provider reader: normalizes upstream events into the outbound queue
/// - writer: drains the queue to the client
/// - announcer: injects task results and progress into the voice conversation
/// - flusher: coalesces running-task progress into one `task.updated` per tick
/// - task runners: up to `max_running_tasks` accepted tasks run at once
///
/// The queue is bounded, so a slow client blocks the provider reader instead
/// of growing memory without limit.
async fn bridge(
  ws : @websocket.Conn,
  provider : &@ports.RealtimeProvider,
  session_id : String,
  capabilities : Array[String],
  max_tasks_per_session : Int32,
  max_running_tasks : Int32,
  progress_flush_ms : Int32,
  progress_announce_ms : Int32,
  backend : &@ports.BackendPort?,
) -> Unit {
  let outbound : @aqueue.Queue[@protocol.ServerEvent?] = @aqueue.Queue(
    kind=Blocking(outbound_capacity),
  )
  let done : @aqueue.Queue[Unit] = @aqueue.Queue(kind=Blocking(1))
  // Set when the client closed on purpose, so an upstream shutdown is not
  // reported back as a retryable error.
  let client_closing : Ref[Bool] = Ref(false)
  // Accepted tasks wait here so the provider reader never blocks on one.
  let task_capacity = if max_tasks_per_session > 0 {
    max_tasks_per_session
  } else {
    default_max_tasks_per_session
  }
  let tool_jobs : @aqueue.Queue[TaskJob?] = @aqueue.Queue(
    kind=Blocking(task_capacity),
  )
  let flow : SessionFlow = {
    outbound,
    session_id,
    answers: @aqueue.Queue(kind=Blocking(4)),
    pending_permission: Ref(""),
    permission_lock: @async.Mutex(),
    session_allow: Ref(false),
    can_ask: capabilities.contains(@protocol.capability_permission),
    tasks: Ref(Map([])),
    task_order: Ref([]),
    dirty: Ref(Map([])),
    announcements: @aqueue.Queue(kind=Blocking(64)),
  }
  @async.with_task_group() <| group => {
    // Prepare the backend while the user is still talking, so the first
    // delegated task does not pay the process and handshake cost. `run` hosts
    // the backend's internal loops until the session ends.
    match backend {
      Some(backend) => {
        group.spawn_bg(no_wait=true) <| () => { backend.warmup() }
        group.spawn_bg(no_wait=true) <| () => { backend.run() }
      }
      None => ()
    }
    group.spawn_bg(no_wait=true) <| () => {
      client_pump(ws, provider, flow, client_closing)
      done.put(())
    }
    group.spawn_bg(no_wait=true) <| () => {
      provider_pump(provider, flow, client_closing, backend, tool_jobs)
    }
    group.spawn_bg(no_wait=true) <| () => {
      announcer(provider, flow.announcements)
    }
    group.spawn_bg(no_wait=true) <| () => {
      progress_flusher(flow, progress_flush_ms)
    }
    if progress_announce_ms > 0 {
      group.spawn_bg(no_wait=true) <| () => {
        progress_ticker(flow, progress_announce_ms)
      }
    }
    match backend {
      Some(backend) => {
        // One runner per concurrently executing task; extra accepted tasks
        // wait in the queue.
        let runners = if max_running_tasks > 0 {
          max_running_tasks
        } else {
          default_max_running_tasks
        }
        for _ in 0..<runners {
          group.spawn_bg(no_wait=true) <| () => {
            tool_runner(backend, flow, tool_jobs)
          }
        }
      }
      None => ()
    }
    group.spawn_bg(no_wait=true) <| () => {
      writer_pump(ws, outbound)
      done.put(())
    }
    done.get()
  }
}

///|
/// Drop queued events that belong to the response the user just cancelled.
///
/// The sentinel is put back so the writer still learns the session ended.
async fn drain_outbound(
  outbound : @aqueue.Queue[@protocol.ServerEvent?],
) -> Unit {
  let mut sentinel = false
  for ;; {
    let item = outbound.try_get() catch { _ => break }
    match item {
      Some(Some(_)) => ()
      Some(None) => {
        sentinel = true
        break
      }
      None => break
    }
  }
  if sentinel {
    outbound.put(None)
  }
}

///|
async fn client_pump(
  ws : @websocket.Conn,
  provider : &@ports.RealtimeProvider,
  flow : SessionFlow,
  client_closing : Ref[Bool],
) -> Unit {
  let input_rate = provider.input_sample_rate()
  for ;; {
    let raw = ws.recv().text.read_all() catch {
      _ => {
        client_closing.val = true
        return
      }
    }
    let event = @protocol.decode_client_event(raw) catch {
      error => {
        flow.outbound.put(
          Some(
            @protocol.ServerEvent::Error(
              code=@protocol.ErrorCode::InvalidEvent,
              message=error.to_string(),
              retryable=false,
            ),
          ),
        )
        continue
      }
    }
    match event {
      None => ()
      Some(@protocol.ClientEvent::Hello(..)) =>
        flow.outbound.put(
          Some(
            @protocol.ServerEvent::Error(
              code=@protocol.ErrorCode::InvalidEvent,
              message="session.hello is only valid once",
              retryable=false,
            ),
          ),
        )
      Some(
        @protocol.ClientEvent::AudioAppend(
          data~,
          format~,
          sample_rate~,
          channels~,
        ),
      ) =>
        if format != "pcm16" || sample_rate != input_rate || channels != 1 {
          flow.outbound.put(
            Some(
              @protocol.ServerEvent::Error(
                code=@protocol.ErrorCode::AudioFormatUnsupported,
                message="expected pcm16 mono " +
                  input_rate.to_string() +
                  " Hz, got " +
                  format +
                  " " +
                  channels.to_string() +
                  "ch " +
                  sample_rate.to_string() +
                  " Hz",
                retryable=false,
              ),
            ),
          )
        } else {
          provider.send_audio(data)
        }
      Some(@protocol.ClientEvent::Text(text~)) => provider.send_text(text)
      Some(@protocol.ClientEvent::PermissionRespond(request_id~, decision~)) => {
        let parsed = match @ports.PermissionDecision::from_token(decision) {
          Some(decision) => decision
          None => {
            flow.outbound.put(
              Some(
                @protocol.ServerEvent::Error(
                  code=@protocol.ErrorCode::InvalidEvent,
                  message="unknown permission decision: " + decision,
                  retryable=false,
                ),
              ),
            )
            continue
          }
        }
        if flow.pending_permission.val != request_id {
          flow.outbound.put(
            Some(
              @protocol.ServerEvent::Error(
                code=@protocol.ErrorCode::InvalidEvent,
                message="no pending permission request for " + request_id,
                retryable=false,
              ),
            ),
          )
        } else {
          flow.answers.put({ request_id, decision: parsed, source: "client", })
        }
      }
      Some(@protocol.ClientEvent::Interrupt) => {
        // Cancel upstream first, then drop audio already queued for the
        // cancelled response, then confirm to the client.
        //
        // Background tasks are deliberately left alone: interrupting speech
        // is not cancelling work. Use `cancel_agent_task` for that.
        provider.interrupt()
        drain_outbound(flow.outbound)
        flow.outbound.put(
          Some(
            @protocol.ServerEvent::PlaybackClear(
              session_id=flow.session_id,
              reason="client_interrupt",
            ),
          ),
        )
      }
      Some(@protocol.ClientEvent::Close) => {
        client_closing.val = true
        return
      }
      Some(@protocol.ClientEvent::ImageAppend(..)) =>
        flow.outbound.put(
          Some(
            @protocol.ServerEvent::Error(
              code=@protocol.ErrorCode::InvalidEvent,
              message="image input is not supported yet",
              retryable=false,
            ),
          ),
        )
    }
  }
}

///|
/// Read upstream events and accept tool calls without waiting for the work.
///
/// A `delegate_task` is answered immediately with an acceptance receipt so the
/// model can speak a short confirmation. The actual work runs in `tool_runner`
/// and comes back later as a background result, which is why this loop must
/// keep reading provider events.
async fn provider_pump(
  provider : &@ports.RealtimeProvider,
  flow : SessionFlow,
  client_closing : Ref[Bool],
  backend : &@ports.BackendPort?,
  tool_jobs : @aqueue.Queue[TaskJob?],
) -> Unit {
  let mut task_seq : Int32 = 0
  for ;; {
    match provider.next_event() {
      Some(@ports.RealtimeEvent::Forward(event~)) =>
        flow.outbound.put(Some(event))
      Some(@ports.RealtimeEvent::ToolCall(call_id~, name~, arguments~)) =>
        match name {
          "delegate_task" => {
            let instruction = match tool_instruction(arguments) {
              Some(text) => text
              None => {
                provider.send_tool_result(
                  call_id,
                  tool_error("delegate_task requires a non-empty instruction"),
                  true,
                )
                continue
              }
            }
            match backend {
              None =>
                provider.send_tool_result(
                  call_id,
                  tool_error(
                    "no backend is configured, so the task cannot be delegated",
                  ),
                  true,
                )
              Some(_) => {
                task_seq = task_seq + 1
                let task_id = "t-" + task_seq.to_string()
                let job : TaskJob = { task_id, instruction, }
                let queued = tool_jobs.try_put(Some(job)) catch { _ => false }
                if queued {
                  // Queued, not running: the runner announces the start.
                  flow.task_updated(task_id, "queued", "", "")
                  provider.send_tool_result(
                    call_id,
                    tool_accepted(task_id),
                    true,
                  )
                } else {
                  provider.send_tool_result(
                    call_id,
                    tool_error(
                      "too many queued tasks; wait for one to finish or cancel one first",
                    ),
                    true,
                  )
                }
              }
            }
          }
          "get_agent_task_status" =>
            provider.send_tool_result(
              call_id,
              task_status_output(flow, arguments),
              true,
            )
          "cancel_agent_task" =>
            provider.send_tool_result(
              call_id,
              cancel_task_output(flow, backend, arguments),
              true,
            )
          _ =>
            provider.send_tool_result(
              call_id,
              tool_error("unknown tool: " + name),
              true,
            )
        }
      None => {
        if !client_closing.val {
          flow.outbound.put(
            Some(
              @protocol.ServerEvent::Error(
                code=@protocol.ErrorCode::ProviderUnavailable,
                message="upstream closed the realtime session",
                retryable=true,
              ),
            ),
          )
        }
        tool_jobs.put(None)
        flow.announcements.put(None)
        flow.outbound.put(None)
        return
      }
    }
  }
}

///|
/// Build a JSON tool result for the model.
fn tool_error(message : String) -> String {
  "{\"status\":\"error\",\"message\":" + Json::string(message).stringify() + "}"
}

///|
/// Acceptance receipt for `delegate_task`.
///
/// The model gets this before any backend work starts, so its next response is
/// a short natural confirmation rather than a claim that the task finished.
fn tool_accepted(task_id : String) -> String {
  Json::object({
    "status": Json::string("accepted"),
    "task_id": Json::string(task_id),
    "message": Json::string(
      "任务已受理并在后台执行。请用一句简短自然的口语告诉用户你正在处理，不要声称已经完成，也不要为同一请求再次调用 delegate_task。",
    ),
  }).stringify()
}

///|
/// Parse tool arguments into an object. Malformed input yields an empty map so
/// every tool has one predictable error path.
fn tool_arguments(arguments : String) -> Map[String, Json] {
  let parsed = @json.parse(arguments) catch { _ => return Map([]) }
  match parsed {
    Json::Object(map) => map
    _ => Map([])
  }
}

///|
fn tool_string_arg(args : Map[String, Json], key : String) -> String? {
  match args.get(key) {
    Some(Json::String(value)) if value.trim() != "" => Some(value)
    _ => None
  }
}

///|
fn tool_bool_arg(args : Map[String, Json], key : String) -> Bool {
  match args.get(key) {
    Some(Json::True) => true
    _ => false
  }
}

///|
fn truncate_text(text : String, limit : Int32) -> String {
  if text.length() <= limit {
    text
  } else {
    text[:limit].to_owned() + "…"
  }
}

///|
fn task_record_json(record : TaskRecord) -> Json {
  Json::object({
    "taskId": Json::string(record.task_id),
    "state": Json::string(record.status),
    "text": Json::string(record.text),
    "step": Json::string(record.step),
  })
}

///|
fn task_spoken_message(record : TaskRecord) -> String {
  match record.status {
    "queued" =>
      "任务 " + record.task_id + " 正在排队，稍后开始执行。"
    "running" =>
      "任务 " +
      record.task_id +
      " 正在执行" +
      (if record.step == "" {
        "。"
      } else {
        "，当前步骤：" + record.step + "。"
      })
    "completed" =>
      "任务 " +
      record.task_id +
      " 已完成。结果：" +
      truncate_text(record.text, 500)
    "failed" =>
      "任务 " +
      record.task_id +
      " 失败：" +
      truncate_text(record.text, 500)
    "cancelled" => "任务 " + record.task_id + " 已取消。"
    _ => "任务 " + record.task_id + " 的状态是 " + record.status + "。"
  }
}

///|
/// Tool result for `get_agent_task_status`.
fn task_status_output(flow : SessionFlow, arguments : String) -> String {
  let args = tool_arguments(arguments)
  let result : Map[String, Json] = Map([])
  if tool_bool_arg(args, "list_all") {
    let items : Array[Json] = []
    let order = flow.task_order.val
    let start = if order.length() > 20 { order.length() - 20 } else { 0 }
    for index in start..<order.length() {
      match flow.tasks.val.get(order[index]) {
        Some(record) => items.push(task_record_json(record))
        None => ()
      }
    }
    result.set("status", Json::string("ok"))
    result.set("tasks", Json::array(items))
    result.set(
      "message",
      Json::string(
        "已返回最近 " + items.length().to_string() + " 项任务。",
      ),
    )
    return Json::object(result).stringify()
  }
  let target = match tool_string_arg(args, "task_id") {
    Some(task_id) => Some(task_id)
    None => flow.latest_task_id()
  }
  match target {
    Some(task_id) =>
      match flow.tasks.val.get(task_id) {
        Some(record) => {
          result.set("status", Json::string("ok"))
          result.set("task", task_record_json(record))
          result.set("message", Json::string(task_spoken_message(record)))
          Json::object(result).stringify()
        }
        None => {
          result.set("status", Json::string("not_found"))
          result.set(
            "message",
            Json::string(
              "没有找到任务 " + task_id + "，不要猜测任务状态。",
            ),
          )
          Json::object(result).stringify()
        }
      }
    None => {
      result.set("status", Json::string("none"))
      result.set(
        "message",
        Json::string("当前会话还没有创建过任务。"),
      )
      Json::object(result).stringify()
    }
  }
}

///|
/// Tool result for `cancel_agent_task`. Marks tasks cancelled before asking
/// the backend, so a racing completion cannot turn into a late announcement.
async fn cancel_task_output(
  flow : SessionFlow,
  backend : &@ports.BackendPort?,
  arguments : String,
) -> String {
  let args = tool_arguments(arguments)
  if tool_bool_arg(args, "all") {
    let cancelled : Array[Json] = []
    let running : Array[String] = []
    for task_id in flow.task_order.val {
      match flow.tasks.val.get(task_id) {
        Some(record) => {
          // Capture the status first: task_updated mutates the record in
          // place, so checking after the call would always see "cancelled".
          let status = record.status
          if status == "running" || status == "queued" {
            flow.task_updated(task_id, "cancelled", "", "")
            cancelled.push(Json::string(task_id))
            // Only a running task has a backend turn to stop; a queued one
            // is skipped by the runner when it reaches the queue head.
            if status == "running" {
              running.push(task_id)
            }
          }
        }
        _ => ()
      }
    }
    match backend {
      Some(backend) =>
        for task_id in running {
          backend.cancel(task_id)
        }
      None => ()
    }
    return Json::object({
      "status": Json::string("ok"),
      "cancelled": Json::array(cancelled),
      "message": Json::string(
        "已取消 " + cancelled.length().to_string() + " 项任务。",
      ),
    }).stringify()
  }
  let target = match tool_string_arg(args, "task_id") {
    Some(task_id) => Some(task_id)
    None => flow.latest_active_task_id()
  }
  match target {
    None =>
      Json::object({
        "status": Json::string("none"),
        "message": Json::string(
          "没有正在执行或排队中的任务可以取消。",
        ),
      }).stringify()
    Some(task_id) =>
      match flow.tasks.val.get(task_id) {
        None =>
          Json::object({
            "status": Json::string("not_found"),
            "task_id": Json::string(task_id),
            "message": Json::string("没有找到任务 " + task_id + "。"),
          }).stringify()
        Some(record) =>
          if record.status == "running" || record.status == "queued" {
            flow.task_updated(task_id, "cancelled", "", "")
            match backend {
              Some(backend) => backend.cancel(task_id)
              None => ()
            }
            Json::object({
              "status": Json::string("ok"),
              "task_id": Json::string(task_id),
              "message": Json::string("任务 " + task_id + " 已取消。"),
            }).stringify()
          } else {
            Json::object({
              "status": Json::string("noop"),
              "task_id": Json::string(task_id),
              "message": Json::string(
                "任务 " + task_id + " 已经结束，不需要取消。",
              ),
            }).stringify()
          }
      }
  }
}

///|
/// Ask the model to narrate a completed background result.
fn background_result_text(text : String) -> String {
  "任务已完成。\n\n结果：\n" + text
}

///|
/// A periodic progress note. The realtime model should pass it on in one
/// short spoken sentence and keep waiting for the final result.
fn background_progress_text(record : TaskRecord) -> String {
  let progress = if record.step != "" {
    record.step
  } else {
    truncate_text(record.text, 200)
  }
  "任务 " +
  record.task_id +
  " 仍在后台执行。当前进展：" +
  progress +
  "\n\n请用一句简短自然的口语告诉用户当前进展；不要调用工具，不要声称任务已经完成。"
}

///|
/// Ask the model to explain a failed background task honestly.
fn background_failure_text(message : String) -> String {
  "任务失败。请如实、简短地告诉用户失败原因，不要编造成功。\n\n原因：\n" +
  message
}

///|
/// Read the `instruction` field out of the model's tool arguments.
fn tool_instruction(arguments : String) -> String? {
  let parsed = @json.parse(arguments) catch { _ => return None }
  match parsed {
    Json::Object(map) =>
      match map.get("instruction") {
        Some(Json::String(text)) =>
          if text.trim().is_empty() {
            None
          } else {
            Some(text)
          }
        _ => None
      }
    _ => None
  }
}

///|
/// Serializes audit writes. The async stdio writer is not reentrant, and one
/// process can host several sessions.
let audit_lock : @async.Mutex = @async.Mutex()

///|
/// One audit line per permission decision.
///
/// Writes to stderr unbuffered so the line survives a redirected log and a
/// later kill. Deliberately excludes the description: it is agent-authored text
/// that may echo commands or file contents.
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
async fn ask_permission(
  flow : SessionFlow,
  task_id : String,
  request_id : String,
  operation : String,
  description : String,
) -> @ports.PermissionDecision {
  if !flow.can_ask {
    // No permission capability was negotiated, so asking would hang on the
    // timeout. Deny and tell the client why.
    flow.outbound.put(
      Some(
        @protocol.ServerEvent::PermissionResolved(
          session_id=flow.session_id,
          request_id~,
          decision="deny",
          source="policy",
        ),
      ),
    )
    audit_permission(
      flow.session_id,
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
  flow.permission_lock.acquire()
  defer flow.permission_lock.release()
  flow.pending_permission.val = request_id
  flow.outbound.put(
    Some(
      @protocol.ServerEvent::PermissionRequest(
        session_id=flow.session_id,
        request_id~,
        task_id~,
        operation~,
        description~,
        timeout_ms=permission_timeout_ms,
      ),
    ),
  )
  let answer = try
    @async.with_timeout_opt(permission_timeout_ms) <| () => {
      flow.answers.get()
    }
  catch {
    _ => None
  }
  flow.pending_permission.val = ""
  let (decision, source) = match answer {
    Some(answer) =>
      if answer.request_id == request_id {
        (answer.decision, answer.source)
      } else {
        (@ports.PermissionDecision::Deny, "timeout")
      }
    None => (@ports.PermissionDecision::Deny, "timeout")
  }
  flow.outbound.put(
    Some(
      @protocol.ServerEvent::PermissionResolved(
        session_id=flow.session_id,
        request_id~,
        decision=decision.to_token(),
        source~,
      ),
    ),
  )
  audit_permission(
    flow.session_id,
    task_id,
    request_id,
    operation,
    decision,
    source,
  )
  decision
}

///|
/// Consume accepted tasks. Up to `max_running_tasks` instances of this loop
/// run at once, so tasks execute concurrently while the queue holds the rest.
///
/// Keeping this in its own task lets `provider_pump` keep reading realtime
/// events while backends work, and lets the user speak or interrupt in the
/// meantime. Interrupts do not touch tasks; only an explicit cancel does.
async fn tool_runner(
  backend : &@ports.BackendPort,
  flow : SessionFlow,
  jobs : @aqueue.Queue[TaskJob?],
) -> Unit {
  for ;; {
    match jobs.get() {
      None => return
      Some(job) => {
        if flow.is_cancelled(job.task_id) {
          // Cancelled while queued; the record is already terminal.
          continue
        }
        flow.task_updated(job.task_id, "running", "", "")
        let outcome = handle_tool_call(
          backend,
          flow,
          job.task_id,
          job.instruction,
        )
        // An explicit cancel after the task ended must not produce a late
        // announcement.
        if flow.is_cancelled(job.task_id) {
          continue
        }
        match outcome {
          Completed(text~) =>
            flow.announcements.put(Some(background_result_text(text)))
          Failed(message~) =>
            flow.announcements.put(Some(background_failure_text(message)))
          Cancelled => ()
        }
      }
    }
  }
}

///|
/// Run one accepted task and report how it ended.
///
/// `submit` blocks until the task finishes, so it runs in a child task while
/// this function drains that task's queue. That gives the client live
/// progress without blocking the realtime reader. Several instances run at
/// once; each owns exactly one task id.
async fn handle_tool_call(
  backend : &@ports.BackendPort,
  flow : SessionFlow,
  task_id : String,
  instruction : String,
) -> TaskOutcome {
  if flow.is_cancelled(task_id) {
    flow.task_updated(task_id, "cancelled", "", "")
    return Cancelled
  }
  let mut task_allow = false
  let mut step = ""
  let mut text = ""
  let mut failure = ""
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      backend.submit(task_id, instruction)
    }
    for ;; {
      match backend.next_event(task_id) {
        // The backend was closed; end the task instead of waiting forever.
        None => {
          failure = "the backend stopped before the task finished"
          break
        }
        Some(@ports.BackendEvent::TextDelta(text=delta, ..)) => {
          text = text + delta
          flow.task_progress(task_id, text, step)
        }
        Some(@ports.BackendEvent::TextDone(text=final_text, ..)) =>
          text = final_text
        Some(@ports.BackendEvent::Progress(text=line, ..)) => {
          step = line
          flow.task_progress(task_id, text, step)
        }
        Some(
          @ports.BackendEvent::PermissionRequest(
            request_id~,
            operation~,
            description~,
            ..
          ),
        ) => {
          let decision = if flow.session_allow.val || task_allow {
            let inherited = if flow.session_allow.val {
              @ports.PermissionDecision::AllowSession
            } else {
              @ports.PermissionDecision::AllowOnce
            }
            flow.outbound.put(
              Some(
                @protocol.ServerEvent::PermissionResolved(
                  session_id=flow.session_id,
                  request_id~,
                  decision=inherited.to_token(),
                  source="policy",
                ),
              ),
            )
            audit_permission(
              flow.session_id,
              task_id,
              request_id,
              operation,
              inherited,
              "policy",
            )
            inherited
          } else {
            ask_permission(flow, task_id, request_id, operation, description)
          }
          match decision {
            @ports.PermissionDecision::AllowTask => task_allow = true
            @ports.PermissionDecision::AllowSession => {
              task_allow = true
              flow.session_allow.val = true
            }
            _ => ()
          }
          backend.respond_permission(request_id, decision)
        }
        Some(@ports.BackendEvent::Failed(message~, ..)) => {
          failure = message
          break
        }
        Some(@ports.BackendEvent::Completed(..)) => break
        Some(_) => ()
      }
    }
  }
  let cancelled = flow.is_cancelled(task_id)
  if cancelled {
    flow.task_updated(task_id, "cancelled", text, step)
    Cancelled
  } else if failure != "" {
    flow.task_updated(task_id, "failed", failure, step)
    Failed(message=failure)
  } else {
    flow.task_updated(task_id, "completed", text, step)
    Completed(text~)
  }
}

///|
/// Emit coalesced progress: once per tick, every running task whose text or
/// step changed gets one `task.updated`. Lifecycle transitions are emitted
/// immediately by their owners; this loop only refreshes running state.
async fn progress_flusher(flow : SessionFlow, interval_ms : Int32) -> Unit {
  for ;; {
    @async.sleep(interval_ms)
    let dirty = flow.dirty.val
    if dirty.length() == 0 {
      continue
    }
    let ids = dirty.to_array()
    for entry in ids {
      dirty.remove(entry.0)
    }
    for entry in ids {
      match flow.tasks.val.get(entry.0) {
        Some(record) =>
          if record.status == "running" {
            flow.outbound.put(
              Some(
                @protocol.ServerEvent::TaskUpdated(
                  session_id=flow.session_id,
                  task_id=record.task_id,
                  status="running",
                  text=record.text,
                  step=record.step,
                ),
              ),
            )
          }
        None => ()
      }
    }
  }
}

///|
/// Periodically offer the latest progress of running tasks to the voice
/// conversation, so the model can speak one short sentence about long work.
/// Skipped while a permission prompt is pending.
async fn progress_ticker(flow : SessionFlow, interval_ms : Int32) -> Unit {
  for ;; {
    @async.sleep(interval_ms)
    if flow.pending_permission.val != "" {
      continue
    }
    let records = flow.tasks.val.to_array()
    for entry in records {
      let record = entry.1
      if record.status != "running" {
        continue
      }
      if record.step == "" && record.text == "" {
        continue
      }
      let current = record.step + "\u{1}" + record.text
      if current == record.announced {
        continue
      }
      record.announced = current
      flow.announcements.put(Some(background_progress_text(record)))
    }
  }
}

///|
/// Inject background texts into the voice conversation one at a time.
///
/// Task results and periodic progress notes share this queue so
/// `send_background_result` is never called concurrently, and texts that
/// arrive while an injection runs are merged into the next one instead of
/// becoming separate spoken turns.
async fn announcer(
  provider : &@ports.RealtimeProvider,
  announcements : @aqueue.Queue[String?],
) -> Unit {
  for ;; {
    match announcements.get() {
      None => return
      Some(first) => {
        let mut merged = first
        for ;; {
          let next = announcements.try_get() catch { _ => break }
          match next {
            Some(Some(text)) => merged = merged + "\n\n" + text
            _ => break
          }
        }
        provider.send_background_result(merged)
      }
    }
  }
}

///|

///|
async fn writer_pump(
  ws : @websocket.Conn,
  outbound : @aqueue.Queue[@protocol.ServerEvent?],
) -> Unit {
  for ;; {
    match outbound.get() {
      Some(event) => send_event(ws, event) catch { _ => return }
      None => {
        ws.send_close() catch {
          _ => ()
        }
        return
      }
    }
  }
}

///|
let session_counter : Ref[Int32] = Ref(0)

///|
/// Session IDs are opaque to clients; only uniqueness within a process matters.
fn next_session_id() -> String {
  session_counter.val = session_counter.val + 1
  "s-" + session_counter.val.to_string()
}
