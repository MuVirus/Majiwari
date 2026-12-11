///|
/// Opens one upstream session for a client session.
///
/// The second argument is the tool list the gateway wants registered, or `None`
/// when no backend is configured or the session model has no tool support.
/// The next two are the per-session realtime model and voice overrides (`""`
/// means the process default). The last is the system prompt for this
/// session: the gateway knows whether the model can call tools, and the
/// application layer owns the wording, so the gateway asks for the prompt and
/// hands it over. `cmd/` supplies the factory so `gateway/` never imports a
/// provider package.
pub type ProviderFactory = async (String, Json?, String, String, String) -> Result[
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
/// Builds a backend for a target. Synchronous by contract: the gateway binds
/// a task to its backend during acceptance, in the same await-free step as
/// validation, so a runner can never submit before the route exists.
pub type BackendFactory = (String, String, String, String, String) -> Result[
  &@ports.BackendPort,
  @ports.ProviderFailure,
]

///|
/// Produce the first plan of a goal in the background. `cmd/` supplies this;
/// it may call a text model, which is why it never runs inside the provider
/// read loop.
pub type PlanFactory = async (@ports.Goal) -> Result[@ports.Plan, String]

///|
/// Recompute only the unfinished part of a plan after a goal stalls.
pub type ReplanFactory = async (
  @ports.Goal,
  @ports.Plan,
  Array[@ports.StepStatus],
) -> Result[@ports.Plan?, String]

///|
/// Normalize and shape-check a plan collected from `submit_plan` arguments.
/// Present only for the model planner; its absence means `submit_plan` is not
/// registered.
pub type PlanNormalizer = (@ports.Plan) -> Result[@ports.Plan, String]

///|
/// The planner hooks injected into one gateway. The gateway never imports a
/// planner implementation: `cmd/` supplies these functions, exactly like the
/// provider and backend factories. `plan` runs from a background coroutine;
/// `replan` runs after a stall; the normalizer is synchronous and only serves
/// `submit_plan`.
pub(all) struct Planner {
  plan : PlanFactory?
  replan : ReplanFactory?
  normalize : PlanNormalizer?
}

///|
/// The degenerate planner used when a deployment supplies none: a goal degrades
/// to a single task, a stalled goal is never replanned, and `submit_plan` is not
/// registered.
pub fn Planner::single() -> Planner {
  { plan: None, replan: None, normalize: None, }
}

///|
pub fn Planner::new(
  replan~ : ReplanFactory,
  normalize? : PlanNormalizer,
  plan? : PlanFactory,
) -> Planner {
  { plan, replan: Some(replan), normalize, }
}

///|
/// How many northbound events may queue before the provider reader blocks.
/// This is the backpressure bound from `docs/architecture.md`.
pub let outbound_capacity : Int32 = 256

///|
/// How long one background planning call may take before the goal degrades to
/// a single task. The planner itself also bounds its model call; this is the
/// outer guard so a custom planner cannot hold a goal in `planning` forever.
let default_plan_timeout_ms : Int32 = 20000

///|
/// Start the gateway and serve until the process is stopped.
///
/// `static_root` is the directory holding the browser client. When omitted,
/// only the API routes are served.
pub async fn run_gateway(
  bind : String,
  open_provider : ProviderFactory,
  profile : &@ports.ApplicationProfile,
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
  max_backends~ : Int32 = default_max_backends,
  planner? : Planner,
) -> Unit {
  let planner = match planner {
    Some(planner) => planner
    None => Planner::single()
  }
  let addr = @socket.Addr::parse(bind)
  let server = @http.Server(addr)
  println("[gateway] listening on " + bind)
  match (open_backend, static_root) {
    (Some(backend), Some(root)) =>
      serve(
        server,
        open_provider,
        profile,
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
        max_backends~,
        planner~,
      )
    (Some(backend), None) =>
      serve(
        server,
        open_provider,
        profile,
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
        max_backends~,
        planner~,
      )
    (None, Some(root)) =>
      serve(
        server,
        open_provider,
        profile,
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
        max_backends~,
        planner~,
      )
    (None, None) =>
      serve(
        server,
        open_provider,
        profile,
        max_sessions~,
        max_tasks_per_session~,
        max_running_tasks~,
        progress_flush_ms~,
        progress_announce_ms~,
        auth_token~,
        workspaces~,
        backends~,
        selections~,
        max_backends~,
        planner~,
      )
  }
}

///|
/// Serve on an already-bound server. Tests use this with port 0 so they can
/// read the assigned port before connecting.
pub async fn serve(
  server : @http.Server,
  open_provider : ProviderFactory,
  profile : &@ports.ApplicationProfile,
  open_backend? : BackendFactory,
  static_root? : String,
  max_sessions~ : Int32 = default_max_sessions,
  max_tasks_per_session~ : Int32 = default_max_tasks_per_session,
  max_running_tasks~ : Int32 = default_max_running_tasks,
  progress_flush_ms~ : Int32 = default_progress_flush_ms,
  progress_announce_ms~ : Int32 = default_progress_announce_ms,
  plan_timeout_ms~ : Int32 = default_plan_timeout_ms,
  auth_token~ : String = "",
  workspaces~ : Workspaces = Workspaces::disabled(),
  backends~ : BackendCatalog = BackendCatalog::disabled(),
  selections~ : SelectionCatalog = SelectionCatalog::disabled(),
  max_backends~ : Int32 = default_max_backends,
  planner? : Planner,
) -> Unit {
  let planner = match planner {
    Some(planner) => planner
    None => Planner::single()
  }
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
                profile,
                limiter,
                max_tasks_per_session,
                max_running_tasks,
                progress_flush_ms,
                progress_announce_ms,
                plan_timeout_ms,
                workspaces,
                backends,
                selections,
                max_backends~,
                open_backend=backend,
                planner~,
              )
            None =>
              handle_realtime(
                request,
                conn,
                open_provider,
                profile,
                limiter,
                max_tasks_per_session,
                max_running_tasks,
                progress_flush_ms,
                progress_announce_ms,
                plan_timeout_ms,
                workspaces,
                backends,
                selections,
                max_backends~,
                planner~,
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
  profile : &@ports.ApplicationProfile,
  limiter : SessionLimiter,
  max_tasks_per_session : Int32,
  max_running_tasks : Int32,
  progress_flush_ms : Int32,
  progress_announce_ms : Int32,
  plan_timeout_ms : Int32,
  workspaces : Workspaces,
  backends : BackendCatalog,
  selections : SelectionCatalog,
  max_backends~ : Int32,
  open_backend? : BackendFactory,
  planner? : Planner,
) -> Unit {
  let planner = match planner {
    Some(planner) => planner
    None => Planner::single()
  }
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
  // The facade owns the session's original backend and lazily creates one per
  // routed target. Only advertised agent profiles may be targets, so a model
  // cannot make the gateway spawn an arbitrary command.
  let router = if backend_entry.id == "none" {
    None
  } else {
    match open_backend {
      Some(factory) =>
        match
          factory(session_id, backend_entry.id, workspace, agent_id, acp_model) {
          Ok(backend) => {
            let allowed : Array[String] = []
            for entry in backends.agents.entries() {
              allowed.push(entry.id)
            }
            Some(
              RoutingBackend::new(
                backend,
                factory,
                session_id,
                backend_entry.id,
                workspace,
                acp_model,
                allowed,
                max_backends~,
              ),
            )
          }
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
  // Gate on the model this session will actually use, not on the process
  // default and not on the backend: a tool-less realtime model must stay a
  // pure voice session even when an agent backend is configured.
  let model_supports_tools = selections.supports_tools(realtime_model)
  let offers_submit_plan = match planner.normalize {
    Some(_) => true
    None => false
  }
  let has_backend = match router {
    Some(_) => true
    None => false
  }
  let tools = if has_backend && model_supports_tools {
    Some(Json::array(session_tools(profile, has_backend, offers_submit_plan)))
  } else {
    None
  }
  let provider = match
    open_provider(
      session_id,
      tools,
      realtime_model,
      realtime_voice,
      profile.instructions(model_supports_tools),
    ) {
    Ok(provider) => provider
    Err(failure) => {
      match router {
        Some(router) => router.close() catch { _ => () }
        None => ()
      }
      send_error(ws, failure.code, failure.message, failure.retryable)
      return
    }
  }
  // Only a tool-capable session may advertise task, plan and permission
  // capabilities: with no registered tool the model never produces a goal,
  // so those views would stay empty forever on the client.
  let capabilities = negotiate_capabilities(
    client_capabilities,
    tools=model_supports_tools,
  )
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
    progress_flush_ms, progress_announce_ms, plan_timeout_ms, router, planner, profile,
  )
  provider.close()
  match router {
    Some(router) => router.close() catch { _ => () }
    None => ()
  }
}

///|
/// The argument schema of one capability.
///
/// The schema belongs to the framework: it parses these arguments and rejects
/// malformed ones. Only the name and the description are product surface, and
/// both come from the application layer.
pub fn tool_parameters(tool : @ports.TaskTool) -> Json {
  match tool {
    @ports.TaskTool::DelegateGoal => delegate_goal_parameters()
    @ports.TaskTool::DelegateTask => delegate_task_parameters()
    @ports.TaskTool::SubmitPlan => submit_plan_parameters()
    @ports.TaskTool::QueryTaskStatus => task_status_parameters()
    @ports.TaskTool::CancelTask => cancel_task_parameters()
  }
}

///|
/// One tool as the provider receives it: the framework-owned argument schema
/// plus the application-owned name and description.
pub fn tool_json(spec : @ports.ToolSpec) -> Json {
  Json::object({
    "type": Json::string("function"),
    "function": Json::object({
      "name": Json::string(spec.name),
      "description": Json::string(spec.description),
      "parameters": tool_parameters(spec.tool),
    }),
  })
}

///|
/// The tools registered for one session.
///
/// The application layer decides which capabilities exist and what the model
/// calls them. The framework registers only what it can serve in this session:
/// a capability without a backend cannot run, and `submit_plan` additionally
/// needs a planner that accepts a whole graph.
///
/// Order is stable so provider request snapshots are easy to compare.
pub fn session_tools(
  profile : &@ports.ApplicationProfile,
  backend : Bool,
  planner : Bool,
) -> Array[Json] {
  let tools : Array[Json] = []
  for spec in profile.tools() {
    if spec.advertised && servable(spec.tool, backend, planner) {
      tools.push(tool_json(spec))
    }
  }
  tools
}

///|
/// Whether the framework can serve one capability in this session.
fn servable(tool : @ports.TaskTool, backend : Bool, planner : Bool) -> Bool {
  match tool {
    @ports.TaskTool::DelegateGoal
    | @ports.TaskTool::DelegateTask
    | @ports.TaskTool::QueryTaskStatus
    | @ports.TaskTool::CancelTask => backend
    @ports.TaskTool::SubmitPlan => backend && planner
  }
}

///|
/// The argument schema of the single-task delegation.
///
/// The model hands real work to the backend instead of pretending to do it.
/// Small talk stays in the realtime model so latency stays low.
fn delegate_task_parameters() -> Json {
  Json::object({
    "type": Json::string("object"),
    "properties": Json::object({
      "instruction": Json::object({
        "type": Json::string("string"),
        "description": Json::string(
          "A self-contained instruction for the agent. Include all context it needs, because it cannot hear the conversation.",
        ),
      }),
      "goal_id": Json::object({
        "type": Json::string("string"),
        "description": Json::string(
          "Optional goal this task belongs to. Tasks that serve the same user request share one goal id. Omit for a standalone task; required when depends_on is set.",
        ),
      }),
      "depends_on": Json::object({
        "type": Json::string("array"),
        "items": Json::object({ "type": Json::string("string") }),
        "description": Json::string(
          "Optional task ids this task waits for, all in the same goal. Requires goal_id; a standalone task cannot declare dependencies.",
        ),
      }),
    }),
    "required": Json::array([Json::string("instruction")]),
    "additionalProperties": Json::boolean(false),
  })
}

///|
/// The argument schema of the goal delegation.
///
/// The model decides *what* the user wants, never *how* to split it: there is
/// no step count, step list or dependency field. The gateway assigns the goal
/// id and a background planner produces the graph.
fn delegate_goal_parameters() -> Json {
  Json::object({
    "type": Json::string("object"),
    "properties": Json::object({
      "instruction": Json::object({
        "type": Json::string("string"),
        "description": Json::string(
          "The user's goal, in one self-contained instruction. Include all context it needs, because the agent cannot hear the conversation. Planning happens automatically after acceptance.",
        ),
      }),
    }),
    "required": Json::array([Json::string("instruction")]),
    "additionalProperties": Json::boolean(false),
  })
}

///|
/// The argument schema of the status lookup.
fn task_status_parameters() -> Json {
  Json::object({
    "type": Json::string("object"),
    "properties": Json::object({
      "goal_id": Json::object({
        "type": Json::string("string"),
        "description": Json::string(
          "A goal id returned by the goal delegation or an earlier status result. Reads the goal, its plan version, and its steps.",
        ),
      }),
      "task_id": Json::object({
        "type": Json::string("string"),
        "description": Json::string(
          "A task id returned by the goal delegation or an earlier status result. Omit to read the most recent active goal or task.",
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
  })
}

///|
/// The argument schema of the cancellation.
fn cancel_task_parameters() -> Json {
  Json::object({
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
      "force": Json::object({
        "type": Json::string("boolean"),
        "description": Json::string(
          "Set true to seal the scene immediately while still asking the agent to stop. The session backend is not destroyed and the process is not killed; later tasks in this session remain executable. No wrap-up is awaited and any leftover artifacts are reported as unknown.",
        ),
      }),
    }),
    "required": Json::array([]),
    "additionalProperties": Json::boolean(false),
  })
}

///|
/// The argument schema of a whole dependency graph.
///
/// `target` is a model-tool parameter, not a northbound capability: it is
/// optional in the schema and the tool reader keeps it for the gateway to
/// validate against the agent catalog.
fn submit_plan_parameters() -> Json {
  Json::object({
    "type": Json::string("object"),
    "properties": Json::object({
      "instruction": Json::object({
        "type": Json::string("string"),
        "description": Json::string(
          "The user's goal, in one self-contained sentence. The plan is a decomposition of this goal.",
        ),
      }),
      "steps": Json::object({
        "type": Json::string("array"),
        "description": Json::string(
          "The steps of the plan. At least one step is required. Two steps with no shared dependency run concurrently; a step that lists dependencies waits for all of them.",
        ),
        "items": Json::object({
          "type": Json::string("object"),
          "properties": Json::object({
            "step_id": Json::object({
              "type": Json::string("string"),
              "description": Json::string(
                "A stable id for this step inside this plan. Task results point back to it; ids must be unique.",
              ),
            }),
            "instruction": Json::object({
              "type": Json::string("string"),
              "description": Json::string(
                "A self-contained instruction for this step. Include all context it needs, because the agent cannot hear the conversation.",
              ),
            }),
            "depends_on": Json::object({
              "type": Json::string("array"),
              "items": Json::object({ "type": Json::string("string") }),
              "description": Json::string(
                "Step ids of this plan that must finish before this step starts. Empty or omitted means the step can start immediately.",
              ),
            }),
            "target": Json::object({
              "type": Json::string("string"),
              "description": Json::string(
                "Optional agent profile id to run this step on, for example opencode or codebuddy. Omit for the session's default agent. Unknown ids fall back to the default agent.",
              ),
            }),
          }),
          "required": Json::array([
            Json::string("step_id"),
            Json::string("instruction"),
          ]),
          "additionalProperties": Json::boolean(false),
        }),
      }),
    }),
    "required": Json::array([Json::string("instruction"), Json::string("steps")]),
    "additionalProperties": Json::boolean(false),
  })
}

///|
/// Intersect the client's capabilities with ours, preserving our order.
///
/// `tools = false` (a tool-less realtime model) removes the task, plan and
/// permission capabilities from the handshake. Unknown capabilities are still
/// ignored, not fatal, so an old or newer client connects and degrades.
pub fn negotiate_capabilities(
  client : Array[String],
  tools~ : Bool = true,
) -> Array[String] {
  let result : Array[String] = []
  for capability in @protocol.all_capabilities() {
    let usable = tools ||
      ![
        @protocol.capability_task, @protocol.capability_task_graph, @protocol.capability_plan_graph,
        @protocol.capability_permission,
      ].contains(capability)
    if usable && client.contains(capability) {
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
/// State shared by the pumps of one client session. The gateway owns only the
/// transport: all task state, queues and permission state live in livesched.
priv struct SessionFlow {
  outbound : @aqueue.Queue[@protocol.ServerEvent?]
  session_id : String
  sched : @livesched.Scheduler
  /// Whether the client negotiated `realtime.task-graph`. A client without it
  /// must never see the `blocked` status or a non-empty `blockedBy`.
  task_graph : Bool
  /// Whether the client negotiated `realtime.plan-graph`. A client without it
  /// never receives `goal.updated`, so planning stays invisible as in 0.8.0.
  plan_graph : Bool
  /// Injected planner pair. The gateway never imports an implementation.
  planner : Planner
  /// The injected application layer: which tools exist, what they are called,
  /// and how their results read. The gateway never imports an implementation.
  profile : &@ports.ApplicationProfile
  /// Concrete routing facade. The scheduler only sees its `BackendPort`
  /// side; the gateway uses this handle to register task targets at
  /// acceptance, before a runner can dequeue the job.
  router : RoutingBackend?
  /// Goals waiting for a background plan. Unbounded so the provider reader
  /// never blocks on enqueueing one; `None` ends the pump at shutdown.
  plan_jobs : @aqueue.Queue[@ports.Goal?]
  /// Last task sequence number. Shared by tool acceptance and replan
  /// acceptance so a revised plan never reuses a `task_id`.
  task_seq : Ref[Int32]
  /// How long one background plan may run before the goal degrades.
  plan_timeout_ms : Int32
  /// Goal snapshots that could not enter a full outbound queue. The writer
  /// retries them once it frees a slot, so the last snapshot of a goal is never
  /// lost and the provider reader never blocks on one. Keyed by goal id: a
  /// newer snapshot replaces an older one instead of queueing both.
  pending_goals : Ref[Map[String, @protocol.ServerEvent]]
}

///|
/// Counts what this session sends into the upstream model without recording
/// any payload. Wrapping at the session boundary makes every injection and
/// tool output count once, whichever pump issued it.
pub(all) struct CountingProvider {
  inner : &@ports.RealtimeProvider
  metrics : Ref[SessionMetrics]
}

///|
pub impl @ports.RealtimeProvider for CountingProvider with fn send_audio(
  self,
  data,
) {
  // Audio is media, not injected text: never counted or stored.
  self.inner.send_audio(data)
}

///|
pub impl @ports.RealtimeProvider for CountingProvider with fn send_text(
  self,
  text,
) {
  // User-originated text is deliberately not a gateway injection.
  self.inner.send_text(text)
}

///|
pub impl @ports.RealtimeProvider for CountingProvider with fn interrupt(self) {
  self.inner.interrupt()
}

///|
pub impl @ports.RealtimeProvider for CountingProvider with fn close(self) {
  self.inner.close()
}

///|
pub impl @ports.RealtimeProvider for CountingProvider with fn next_event(self) {
  self.inner.next_event()
}

///|
pub impl @ports.RealtimeProvider for CountingProvider with fn send_tool_result(
  self,
  call_id,
  output,
  continue_turn,
) {
  self.metrics.val.tool_outputs = self.metrics.val.tool_outputs + 1
  self.metrics.val.injected_chars = self.metrics.val.injected_chars +
    output.length()
  self.inner.send_tool_result(call_id, output, continue_turn)
}

///|
pub impl @ports.RealtimeProvider for CountingProvider with fn send_background_result(
  self,
  text,
) {
  self.metrics.val.spoken_announcements = self.metrics.val.spoken_announcements +
    1
  self.metrics.val.injected_chars = self.metrics.val.injected_chars +
    text.length()
  self.inner.send_background_result(text)
}

///|
pub impl @ports.RealtimeProvider for CountingProvider with fn inject_context(
  self,
  text,
) {
  self.metrics.val.context_injections = self.metrics.val.context_injections + 1
  self.metrics.val.injected_chars = self.metrics.val.injected_chars +
    text.length()
  self.inner.inject_context(text)
}

///|
pub impl @ports.RealtimeProvider for CountingProvider with fn input_sample_rate(
  self,
) {
  self.inner.input_sample_rate()
}

///|
pub impl @ports.RealtimeProvider for CountingProvider with fn output_sample_rate(
  self,
) {
  self.inner.output_sample_rate()
}

///|
/// Serializes the short metric line so concurrent sessions cannot interleave.
let metrics_lock : @async.Mutex = @async.Mutex()

///|
/// Emit one session-level proxy-counter line at teardown. Counts only: no
/// user input, keys, audio, or injected text ever reaches the log.
async fn log_session_metrics(
  session_id : String,
  metrics : SessionMetrics,
) -> Unit {
  let line = "[metrics] session=" +
    session_id +
    " contextInjections=" +
    metrics.context_injections.to_string() +
    " spokenAnnouncements=" +
    metrics.spoken_announcements.to_string() +
    " toolOutputs=" +
    metrics.tool_outputs.to_string() +
    " injectedChars=" +
    metrics.injected_chars.to_string() +
    " (proxy counters, not tokens)\n"
  metrics_lock.acquire()
  defer metrics_lock.release()
  @stdio.stderr.write(@utf8.encode(line)) catch {
    _ => ()
  }
}

///|
/// The scheduler emits northbound events into the gateway's outbound queue.
///
/// A client that did not negotiate `realtime.task-graph` gets `queued` in
/// place of `blocked`: the extra status value is the only part an exhaustive
/// older client cannot ignore, so the gateway degrades it instead of relying
/// on the client to guess.
impl @livesched.EventSink for SessionFlow with fn emit(self, event) {
  let outbound_event = match event {
    @protocol.ServerEvent::TaskUpdated(
      session_id~,
      task_id~,
      status~,
      text~,
      step~,
      goal_id~,
      depends_on~,
      result_ref~,
      plan_step_id~,
      ..
    ) =>
      if status == "blocked" && !self.task_graph {
        @protocol.ServerEvent::TaskUpdated(
          session_id~,
          task_id~,
          status="queued",
          text~,
          step~,
          goal_id~,
          depends_on~,
          blocked_by=[],
          result_ref~,
          plan_step_id~,
        )
      } else {
        event
      }
    @protocol.ServerEvent::GoalUpdated(..) =>
      if !self.plan_graph {
        return
      } else {
        event
      }
    _ => event
  }
  // Goal snapshots are replaceable state, so a full queue never blocks the
  // realtime loop: the snapshot is parked in `pending_goals` under its goal id,
  // replacing any older snapshot for the same goal. The writer re-sends the
  // slot once it has consumed an item and freed room.
  match outbound_event {
    @protocol.ServerEvent::GoalUpdated(goal_id~, ..) => {
      let queued = self.outbound.try_put(Some(outbound_event)) catch {
        _ => false
      }
      if queued {
        self.pending_goals.val.remove(goal_id)
      } else {
        self.pending_goals.val.set(goal_id, outbound_event)
      }
    }
    _ => self.outbound.put(Some(outbound_event))
  }
}

///|
/// Retry goal snapshots that were dropped on a full outbound queue.
///
/// Called by the writer right after it frees a slot. Iterating a copy of the
/// keys lets a successful enqueue remove its own entry. A snapshot that still
/// cannot enter stays parked for the next slot.
fn flush_pending_goals(
  pending : Ref[Map[String, @protocol.ServerEvent]],
  outbound : @aqueue.Queue[@protocol.ServerEvent?],
) -> Unit {
  if pending.val.is_empty() {
    return
  }
  let goal_ids : Array[String] = []
  for entry in pending.val {
    goal_ids.push(entry.0)
  }
  for goal_id in goal_ids {
    match pending.val.get(goal_id) {
      Some(event) => {
        let queued = outbound.try_put(Some(event)) catch { _ => false }
        if queued {
          pending.val.remove(goal_id)
        }
      }
      None => ()
    }
  }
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
  plan_timeout_ms : Int32,
  router : RoutingBackend?,
  planner : Planner,
  profile : &@ports.ApplicationProfile,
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
  // One counter set per session. The wrapper counts every write to the model
  // at this boundary and logs it at teardown; it never stores payloads.
  let metrics : Ref[SessionMetrics] = Ref(SessionMetrics::new())
  let counted = CountingProvider::{ inner: provider, metrics, }
  // Everything downstream keeps talking to `BackendPort`; only the gateway
  // holds the concrete facade so it can register task targets at acceptance.
  let backend : &@ports.BackendPort? = match router {
    Some(router) => Some(router as &@ports.BackendPort)
    None => None
  }
  let flow : SessionFlow = {
    outbound,
    session_id,
    sched: @livesched.Scheduler::new(
      session_id,
      task_capacity,
      capabilities.contains(@protocol.capability_permission),
      expose_goals=capabilities.contains(@protocol.capability_plan_graph),
    ),
    task_graph: capabilities.contains(@protocol.capability_task_graph),
    plan_graph: capabilities.contains(@protocol.capability_plan_graph),
    planner,
    profile,
    router,
    plan_jobs: @aqueue.Queue(kind=Unbounded),
    task_seq: Ref(0),
    plan_timeout_ms,
    pending_goals: Ref(Map([])),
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
      client_pump(ws, counted as &@ports.RealtimeProvider, flow, client_closing)
      done.put(())
    }
    group.spawn_bg(no_wait=true) <| () => {
      provider_pump(
        counted as &@ports.RealtimeProvider,
        flow,
        client_closing,
        backend,
      )
    }
    group.spawn_bg(no_wait=true) <| () => {
      flow.sched.announcer(counted as &@ports.RealtimeProvider)
    }
    group.spawn_bg(no_wait=true) <| () => { goal_stall_pump(flow) }
    group.spawn_bg(no_wait=true) <| () => { plan_pump(flow) }
    group.spawn_bg(no_wait=true) <| () => {
      flow.sched.progress_flusher(
        flow as &@livesched.EventSink,
        progress_flush_ms,
      )
    }
    if progress_announce_ms > 0 {
      group.spawn_bg(no_wait=true) <| () => {
        flow.sched.progress_ticker(progress_announce_ms)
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
            flow.sched.tool_runner(flow as &@livesched.EventSink, backend)
          }
        }
      }
      None => ()
    }
    group.spawn_bg(no_wait=true) <| () => {
      writer_pump(ws, outbound, flow.pending_goals)
      done.put(())
    }
    done.get()
  }
  log_session_metrics(session_id, metrics.val)
}

///|
/// Consume stalled-goal signals from livesched and ask the planner for a
/// revised plan. The first version's planners return `None`, so the goal ends
/// exactly as it does today; the interface and trigger stay in place.
async fn goal_stall_pump(flow : SessionFlow) -> Unit {
  for ;; {
    match flow.sched.next_goal_stall() {
      None => return
      Some(goal_id) => {
        let plan = match flow.sched.store.current_plan(goal_id) {
          Some(plan) => plan
          None => continue
        }
        let instruction = flow.sched.store.goal_instruction(goal_id)
        let statuses = flow.sched.store.goal_step_statuses(goal_id)
        let goal : @ports.Goal = { goal_id, instruction, }
        let revised = match flow.planner.replan {
          Some(replan) =>
            match replan(goal, plan, statuses) {
              Ok(Some(plan)) => plan
              _ => continue
            }
          None => continue
        }
        let start = flow.task_seq.val
        let task_ids : Array[String] = []
        let mut next = start
        let mut problem = ""
        for step in revised.steps {
          match flow.sched.store.plan_step_task(goal_id, step.step_id) {
            Some(task_id) =>
              match flow.sched.store.task_status(task_id) {
                Some("completed") | Some("failed") | Some("cancelled") =>
                  task_ids.push("")
                _ => {
                  problem = "replan reused active step " + step.step_id
                  break
                }
              }
            None => {
              next = next + 1
              task_ids.push("t-" + next.to_string())
            }
          }
        }
        if problem != "" {
          continue
        }
        match flow.sched.validate_plan(goal_id, revised, task_ids) {
          Err(_) => ()
          Ok(projected) => {
            register_routes(flow, projected)
            // No await between validation and the bump; a rejected revision
            // never consumes a task id.
            flow.task_seq.val = next
            match
              flow.sched.commit_plan(
                flow as &@livesched.EventSink,
                goal_id,
                instruction,
                revised,
                projected,
              ) {
              Ok(_) => {
                // A revised plan is a new outline; inject it like a first
                // commit. The v1 `model` planner always returns `None`, so this
                // path is not reached in the current deployment.
                let notice = flow.sched.store.plan_ready_text(goal_id)
                if notice != "" {
                  flow.sched.announce_plan(notice)
                }
              }
              // The revision guard ran in `validate_plan`; a rejection here
              // would mean the store changed in between, which cannot happen.
              Err(_) => ()
            }
          }
        }
      }
    }
  }
}

///|
/// Consume goals accepted by `delegate_goal` and ask the planner for a plan in
/// the background.
///
/// One pump serves the whole session, so planning is serial: a later goal waits
/// in `plan_jobs` and stays `planning` until the earlier one finishes or times
/// out. v1 accepts this; a receipt never claims more than one plan started.
///
/// The provider read loop only enqueues, so a model call never adds latency to
/// the conversation. A successful plan goes through the same validation and
/// commit path as `submit_plan`; a failure, timeout, or a deployment without a
/// planner degrades the goal to a single task. The goal state is rechecked
/// after the planner returns, so a goal cancelled while planning never
/// produces tasks.
async fn plan_pump(flow : SessionFlow) -> Unit {
  for ;; {
    match flow.plan_jobs.get() {
      None => return
      Some(goal) => {
        if flow.sched.store.goal_status(goal.goal_id) != Some("planning") {
          continue
        }
        let planned = match flow.planner.plan {
          Some(plan) => {
            let outcome = try
              @async.with_timeout_opt(flow.plan_timeout_ms) <| () => {
                plan(goal)
              }
            catch {
              _ => None
            }
            match outcome {
              Some(Ok(plan)) => Some(plan)
              _ => None
            }
          }
          None => None
        }
        // A cancel may have arrived while the model was working.
        if flow.sched.store.goal_status(goal.goal_id) != Some("planning") {
          continue
        }
        match planned {
          Some(plan) =>
            if !commit_goal_plan(flow, goal, plan) {
              degrade_goal(flow, goal)
            }
          None => degrade_goal(flow, goal)
        }
      }
    }
  }
}

///|
/// Register each accepted step's target before its job can reach a runner.
/// Livesched never imports the router; the gateway does this in the same
/// await-free stretch as validation and commit.
fn register_routes(
  flow : SessionFlow,
  projected : Array[@livesched.ProjectedTask],
) -> Unit {
  match flow.router {
    None => ()
    Some(router) =>
      for task in projected {
        router.register(task.task_id, task.target)
      }
  }
}

///|
/// Validate and commit a background plan. The task ids are allocated from the
/// shared sequence only after validation, so a rejected plan never consumes an
/// id. There is no await between the goal-state check in the pump and this
/// call's registration, so a cancel cannot interleave with a half-accepted
/// graph.
async fn commit_goal_plan(
  flow : SessionFlow,
  goal : @ports.Goal,
  plan : @ports.Plan,
) -> Bool {
  let start = flow.task_seq.val
  let count = plan.steps.length()
  let task_ids : Array[String] = []
  for offset in 0..<count {
    task_ids.push("t-" + (start + offset + 1).to_string())
  }
  // The accepted goal id is the gateway's, not whatever the planner echoed.
  let accepted : @ports.Plan = {
    goal_id: goal.goal_id,
    revision: plan.revision,
    steps: plan.steps,
  }
  match flow.sched.validate_plan(goal.goal_id, accepted, task_ids) {
    Err(_) => false
    Ok(projected) => {
      register_routes(flow, projected)
      flow.task_seq.val = start + count
      match
        flow.sched.commit_plan(
          flow as &@livesched.EventSink,
          goal.goal_id,
          goal.instruction,
          accepted,
          projected,
        ) {
        Ok(_) => {
          flow.sched.store.mark_goal_planned(goal.goal_id)
          // A runner may already have started a root step while the commit
          // emitted its first events; derive the goal state from the tasks.
          flow.sched.store.refresh_goal_status(goal.goal_id)
          if flow.plan_graph {
            flow.sched.emit_goal_updated(
              flow as &@livesched.EventSink,
              goal.goal_id,
            )
          }
          // Tell the realtime model the outline is ready. This goes through a
          // `plan` announcement, which `announcer` injects as context without
          // starting a spoken response.
          let notice = flow.sched.store.plan_ready_text(goal.goal_id)
          if notice != "" {
            flow.sched.announce_plan(notice)
          }
          true
        }
        Err(_) => false
      }
    }
  }
}

///|
/// Register the goal as one task when planning is unavailable or failed. The
/// task carries no explicit revision, so the goal projects a one-step outline
/// with `planVersion` 0 and the client needs no special case.
async fn degrade_goal(flow : SessionFlow, goal : @ports.Goal) -> Unit {
  if flow.sched.store.goal_status(goal.goal_id) != Some("planning") {
    return
  }
  let task_id = "t-" + (flow.task_seq.val + 1).to_string()
  match flow.router {
    Some(router) => router.register(task_id, "")
    None => ()
  }
  if flow.sched.try_submit({
      task_id,
      instruction: goal.instruction,
      target: "",
    }) {
    flow.task_seq.val = flow.task_seq.val + 1
    flow.sched.store.register_task(
      task_id,
      goal.goal_id,
      [],
      "",
      status="queued",
      plan_step_id=task_id,
      instruction=goal.instruction,
    )
    flow.sched.store.mark_goal_planned(goal.goal_id)
    flow.sched.task_updated(
      flow as &@livesched.EventSink,
      task_id,
      "queued",
      "",
      "",
    )
    // A degraded goal is a one-step plan too, with `planVersion` 0; inject the
    // same plan-ready context so the model can answer "how many steps".
    let notice = flow.sched.store.plan_ready_text(goal.goal_id)
    if notice != "" {
      flow.sched.announce_plan(notice)
    }
  } else {
    // No admission slot: the goal cannot be executed as one step either. It is
    // reported as failed internally instead of staying in `planning`, and the
    // same failure announcement a failed task uses tells the user why, so the
    // goal does not disappear silently.
    flow.sched.store.mark_goal_failed(goal.goal_id)
    if flow.plan_graph {
      flow.sched.emit_goal_updated(flow as &@livesched.EventSink, goal.goal_id)
    }
    flow.sched.announcements.put(
      Some({
        kind: "result",
        text: @livesched.background_failure_text(
          "目标 " +
          goal.goal_id +
          " 无法开始执行：没有可用的执行名额。",
        ),
      }),
    )
  }
}

///|
/// Drop queued events that belong to the response the user just cancelled.
///
/// Audio and transcripts of that response are dropped, but terminal
/// `task.updated` events are state rather than speech: keeping them stops the
/// client UI from staying on `running`. The sentinel is put back so the writer
/// still learns the session ended.
async fn drain_outbound(
  outbound : @aqueue.Queue[@protocol.ServerEvent?],
  pending_goals : Ref[Map[String, @protocol.ServerEvent]],
) -> Unit {
  let kept : Array[@protocol.ServerEvent] = []
  let mut sentinel = false
  for ;; {
    let item = outbound.try_get() catch { _ => break }
    match item {
      Some(Some(event)) =>
        if @livesched.keep_on_drain(event) {
          kept.push(event)
        }
      Some(None) => {
        sentinel = true
        break
      }
      None => break
    }
  }
  for event in kept {
    outbound.put(Some(event))
  }
  if sentinel {
    outbound.put(None)
  } else {
    // The drain freed slots without the writer's help, so retry parked goal
    // snapshots here too; otherwise a quiet session could leave one waiting.
    flush_pending_goals(pending_goals, outbound)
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
        if !flow.sched.answer(request_id, parsed, "client") {
          flow.outbound.put(
            Some(
              @protocol.ServerEvent::Error(
                code=@protocol.ErrorCode::InvalidEvent,
                message="no pending permission request for " + request_id,
                retryable=false,
              ),
            ),
          )
        }
      }
      Some(@protocol.ClientEvent::Interrupt) => {
        // Cancel upstream first, then drop audio already queued for the
        // cancelled response, then confirm to the client.
        //
        // Background tasks are deliberately left alone: interrupting speech
        // is not cancelling work. Use `cancel_agent_task` for that.
        provider.interrupt()
        drain_outbound(flow.outbound, flow.pending_goals)
        flow.sched.clear_progress_announcements()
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
) -> Unit {
  for ;; {
    match provider.next_event() {
      Some(@ports.RealtimeEvent::Forward(event~)) => {
        // Both interrupt paths cancel the response being spoken: client
        // interrupt drains the outbound queue, server VAD only forwards the
        // clear. Either way a queued progress note belongs to the interrupted
        // response and must not be spoken as fresh content.
        match event {
          @protocol.ServerEvent::PlaybackClear(..) =>
            flow.sched.clear_progress_announcements()
          _ => ()
        }
        flow.outbound.put(Some(event))
      }
      Some(@ports.RealtimeEvent::ToolCall(call_id~, name~, arguments~)) => {
        // The application layer owns the tool names; the framework routes by
        // capability. A name the application does not offer stays unknown.
        let tool = match flow.profile.tool_of(name) {
          Some(tool) => tool
          None => {
            provider.send_tool_result(
              call_id,
              tool_error("unknown tool: " + name),
              true,
            )
            continue
          }
        }
        match tool {
          @ports.TaskTool::DelegateGoal => {
            let instruction = match tool_instruction(arguments) {
              Some(text) => text
              None => {
                provider.send_tool_result(
                  call_id,
                  tool_error(
                    flow.profile.name_of(@ports.TaskTool::DelegateGoal) +
                    " requires a non-empty goal",
                  ),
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
                    "no backend is configured, so the goal cannot be delegated",
                  ),
                  true,
                )
              Some(_) => {
                // The goal id is server-assigned; the model only supplies the
                // goal text. Planning runs in `plan_pump`, never here, so the
                // receipt is immediate whether or not a text model is
                // configured.
                let goal_id = next_delegate_goal_id(
                  flow.sched.store,
                  flow.task_seq.val,
                )
                flow.sched.store.begin_planning(goal_id, instruction)
                // The goal becomes visible before any planner work starts, so
                // a declared `realtime.plan-graph` client can show "planning"
                // immediately. No await happens before the receipt is sent.
                if flow.plan_graph {
                  flow.sched.emit_goal_updated(
                    flow as &@livesched.EventSink,
                    goal_id,
                  )
                }
                flow.plan_jobs.put(Some(@ports.Goal::{ goal_id, instruction, }))
                provider.send_tool_result(
                  call_id,
                  tool_goal_accepted(
                    flow.profile,
                    goal_id,
                    flow.planner.plan is Some(_),
                  ),
                  true,
                )
              }
            }
          }
          @ports.TaskTool::DelegateTask => {
            let instruction = match tool_instruction(arguments) {
              Some(text) => text
              None => {
                provider.send_tool_result(
                  call_id,
                  tool_error(
                    flow.profile.name_of(@ports.TaskTool::DelegateTask) +
                    " requires a non-empty instruction",
                  ),
                  true,
                )
                continue
              }
            }
            let goal_id = match tool_optional_string(arguments, "goal_id") {
              Ok(value) => value
              Err(message) => {
                provider.send_tool_result(
                  call_id,
                  tool_error(
                    flow.profile.name_of(@ports.TaskTool::DelegateTask) +
                    " rejected: " +
                    message,
                  ),
                  true,
                )
                continue
              }
            }
            let depends_on = match tool_depends_on(arguments) {
              Ok(ids) => ids
              Err(message) => {
                provider.send_tool_result(
                  call_id,
                  tool_error(
                    flow.profile.name_of(@ports.TaskTool::DelegateTask) +
                    " rejected: " +
                    message,
                  ),
                  true,
                )
                continue
              }
            }
            // An explicit plan is the goal's single source of truth:
            // `current_plan` is the latest revision, so a task added
            // afterwards would appear in `goal_step_statuses` but not in the
            // plan handed to `replan`. Reject the mixed path instead.
            if flow.sched.store.explicit_revision(goal_id) > 0 {
              provider.send_tool_result(
                call_id,
                tool_error(
                  "goal " +
                  goal_id +
                  " already has a submitted plan; use " +
                  flow.profile.name_of(@ports.TaskTool::SubmitPlan) +
                  " to add steps",
                ),
                true,
              )
              continue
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
                // No planning runs here: this loop also reads upstream voice
                // events, so it must never await a model. The task is
                // registered directly and `current_plan` projects its implicit
                // one-step view on demand.
                let task_id = "t-" + (flow.task_seq.val + 1).to_string()
                match
                  flow.sched.store.validate_dependency(
                    task_id, goal_id, depends_on,
                  ) {
                  Err(message) =>
                    provider.send_tool_result(
                      call_id,
                      tool_error(
                        flow.profile.name_of(@ports.TaskTool::DelegateTask) +
                        " rejected: " +
                        message,
                      ),
                      true,
                    )
                  Ok(_) => {
                    // A prerequisite that already failed or was cancelled can
                    // never make this task runnable. Reject the acceptance
                    // instead of parking it in `blocked` and then cancelling
                    // it, which would return an `accepted` receipt for work
                    // that is already dead.
                    let mut prerequisite_error = ""
                    for dep in depends_on {
                      if prerequisite_error == "" {
                        match flow.sched.store.task_status(dep) {
                          Some("failed") =>
                            prerequisite_error = flow.profile.name_of(
                                @ports.TaskTool::DelegateTask,
                              ) +
                              " rejected: prerequisite " +
                              dep +
                              " failed"
                          Some("cancelled") =>
                            prerequisite_error = flow.profile.name_of(
                                @ports.TaskTool::DelegateTask,
                              ) +
                              " rejected: prerequisite " +
                              dep +
                              " cancelled"
                          _ => ()
                        }
                      }
                    }
                    if prerequisite_error != "" {
                      provider.send_tool_result(
                        call_id,
                        tool_error(prerequisite_error),
                        true,
                      )
                    } else {
                      flow.task_seq.val = flow.task_seq.val + 1
                      match flow.router {
                        Some(router) => router.register(task_id, "")
                        None => ()
                      }
                      let blocked = depends_on.length() > 0
                      let admitted = if blocked {
                        flow.sched.try_block({
                          task_id,
                          instruction,
                          target: "",
                        })
                      } else {
                        flow.sched.try_submit({
                          task_id,
                          instruction,
                          target: "",
                        })
                      }
                      if admitted {
                        let status = if blocked { "blocked" } else { "queued" }
                        flow.sched.store.ensure_goal(
                          goal_id, instruction, task_id,
                        )
                        flow.sched.store.register_task(
                          task_id,
                          goal_id,
                          depends_on,
                          "",
                          status~,
                          plan_step_id=task_id,
                          instruction~,
                        )
                        flow.sched.task_updated(
                          flow as &@livesched.EventSink,
                          task_id,
                          status,
                          "",
                          "",
                        )
                        provider.send_tool_result(
                          call_id,
                          tool_accepted(flow.profile, task_id, blocked),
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
              }
            }
          }
          @ports.TaskTool::SubmitPlan =>
            match backend {
              None =>
                provider.send_tool_result(
                  call_id,
                  tool_error(
                    "no backend is configured, so the plan cannot be delegated",
                  ),
                  true,
                )
              Some(_) =>
                match flow.planner.normalize {
                  None =>
                    provider.send_tool_result(
                      call_id,
                      tool_error(
                        flow.profile.name_of(@ports.TaskTool::SubmitPlan) +
                        " is not available in this deployment; use " +
                        flow.profile.name_of(@ports.TaskTool::DelegateTask) +
                        " for a single step",
                      ),
                      true,
                    )
                  Some(normalize) => {
                    let start = flow.task_seq.val
                    let goal_id = next_plan_goal_id(flow.sched.store, start)
                    match tool_submit_plan(arguments, goal_id) {
                      Err(message) =>
                        provider.send_tool_result(
                          call_id,
                          tool_error(
                            flow.profile.name_of(@ports.TaskTool::SubmitPlan) +
                            " rejected: " +
                            message,
                          ),
                          true,
                        )
                      Ok((instruction, raw)) =>
                        match normalize(raw) {
                          Err(message) =>
                            provider.send_tool_result(
                              call_id,
                              tool_error(
                                flow.profile.name_of(
                                  @ports.TaskTool::SubmitPlan,
                                ) +
                                " rejected: " +
                                message,
                              ),
                              true,
                            )
                          Ok(plan) => {
                            let task_ids : Array[String] = []
                            let count = plan.steps.length()
                            for offset in 0..<count {
                              task_ids.push(
                                "t-" + (start + offset + 1).to_string(),
                              )
                            }
                            match
                              flow.sched.validate_plan(goal_id, plan, task_ids) {
                              Err(message) =>
                                provider.send_tool_result(
                                  call_id,
                                  tool_error(
                                    flow.profile.name_of(
                                      @ports.TaskTool::SubmitPlan,
                                    ) +
                                    " rejected: " +
                                    message,
                                  ),
                                  true,
                                )
                              Ok(projected) => {
                                register_routes(flow, projected)
                                // No await happened between validation and
                                // this bump, so a rejected graph never
                                // consumes a task sequence number.
                                flow.task_seq.val = start + count
                                match
                                  flow.sched.commit_plan(
                                    flow as &@livesched.EventSink,
                                    goal_id,
                                    instruction,
                                    plan,
                                    projected,
                                  ) {
                                  Ok(_) => {
                                    provider.send_tool_result(
                                      call_id,
                                      tool_plan_accepted(
                                        flow.profile,
                                        goal_id,
                                        projected,
                                      ),
                                      true,
                                    )
                                    // Same plan-ready note the background
                                    // planner and degrade path emit, so a
                                    // model-submitted plan is also visible to
                                    // the next turn. The receipt response is
                                    // already active; `inject_context` waits
                                    // for it to end.
                                    let notice = flow.sched.store.plan_ready_text(
                                      goal_id,
                                    )
                                    if notice != "" {
                                      flow.sched.announce_plan(notice)
                                    }
                                  }
                                  Err(message) =>
                                    provider.send_tool_result(
                                      call_id,
                                      tool_error(
                                        flow.profile.name_of(
                                          @ports.TaskTool::SubmitPlan,
                                        ) +
                                        " rejected: " +
                                        message,
                                      ),
                                      true,
                                    )
                                }
                              }
                            }
                          }
                        }
                    }
                  }
                }
            }
          @ports.TaskTool::QueryTaskStatus =>
            provider.send_tool_result(
              call_id,
              flow.sched.store.status_json(arguments),
              true,
            )
          @ports.TaskTool::CancelTask =>
            provider.send_tool_result(
              call_id,
              flow.sched.cancel_json(
                flow as &@livesched.EventSink,
                backend,
                arguments,
              ),
              true,
            )
        }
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
        flow.sched.close_jobs()
        flow.sched.announcements.put(None)
        flow.sched.close_goal_stalls()
        flow.plan_jobs.put(None)
        flow.outbound.put(None)
        return
      }
    }
  }
}

///|
/// Allocate the goal id for a `submit_plan` call. It uses its own `plan-`
/// prefix and skips any id already recorded in the session, so it can never
/// merge with a model-chosen `delegate_task` goal (which keeps the `g-` space).
fn next_plan_goal_id(store : @livesched.TaskStore, start : Int32) -> String {
  let mut sequence = start + 1
  let mut goal_id = "plan-" + sequence.to_string()
  while store.goal_exists(goal_id) {
    sequence = sequence + 1
    goal_id = "plan-" + sequence.to_string()
  }
  goal_id
}

///|
/// Allocate the goal id for a `delegate_goal` call. It uses the `g-` space and
/// skips any id already recorded, so it cannot merge with a goal a test or the
/// internal `delegate_task` path chose.
fn next_delegate_goal_id(store : @livesched.TaskStore, start : Int32) -> String {
  let mut sequence = start + 1
  let mut goal_id = "g-" + sequence.to_string()
  while store.goal_exists(goal_id) {
    sequence = sequence + 1
    goal_id = "g-" + sequence.to_string()
  }
  goal_id
}

///|
/// Read `submit_plan` arguments into a raw plan. Only the JSON shape is
/// checked here; `normalize_plan` and `livesched` do the graph checks.
fn tool_submit_plan(
  arguments : String,
  goal_id : String,
) -> Result[(String, @ports.Plan), String] {
  let parsed = @json.parse(arguments) catch {
    _ => return Err("arguments must be a JSON object")
  }
  let map = match parsed {
    Json::Object(map) => map
    _ => return Err("arguments must be a JSON object")
  }
  let instruction = match map.get("instruction") {
    Some(Json::String(text)) if text.trim() != "" => text
    _ => return Err("instruction must be a non-empty string")
  }
  let items = match map.get("steps") {
    Some(Json::Array(items)) if !items.is_empty() => items
    _ => return Err("steps must be a non-empty array")
  }
  let steps : Array[@ports.PlanStep] = []
  for item in items {
    let fields = match item {
      Json::Object(fields) => fields
      _ => return Err("each step must be an object")
    }
    let step_id = match fields.get("step_id") {
      Some(Json::String(value)) if value.trim() != "" => value
      _ => return Err("step_id must be a non-empty string")
    }
    let step_instruction = match fields.get("instruction") {
      Some(Json::String(value)) if value.trim() != "" => value
      _ => return Err("step " + step_id + " has no instruction")
    }
    let depends_on : Array[String] = []
    match fields.get("depends_on") {
      None => ()
      Some(Json::Array(deps)) =>
        for dep in deps {
          match dep {
            Json::String(value) if value.trim() != "" =>
              if !depends_on.contains(value) {
                depends_on.push(value)
              }
            _ => return Err("step " + step_id + " has a malformed depends_on")
          }
        }
      Some(_) => return Err("step " + step_id + " has a malformed depends_on")
    }
    let target = match fields.get("target") {
      None => ""
      Some(Json::String(value)) => value.trim().to_owned()
      Some(_) => return Err("step " + step_id + " has a malformed target")
    }
    steps.push(@ports.PlanStep::{
      step_id,
      instruction: step_instruction,
      depends_on,
      target,
    })
  }
  Ok((instruction, @ports.Plan::{ goal_id, revision: 1, steps, }))
}

///|
/// Acceptance receipt for a whole plan: the model learns which task id each
/// step id became.
///
/// A step with prerequisites is parked in `blocked`, so the receipt must not
/// tell the model that every step is already running; only a plan whose
/// non-skipped steps all lack dependencies starts at once. The sentence itself
/// belongs to the application layer.
fn tool_plan_accepted(
  profile : &@ports.ApplicationProfile,
  goal_id : String,
  projected : Array[@livesched.ProjectedTask],
) -> String {
  let tasks : Array[Json] = []
  let mut waiting = false
  for task in projected {
    if !task.skip && task.depends_on.length() > 0 {
      waiting = true
    }
    tasks.push(
      Json::object({
        "step_id": Json::string(task.step_id),
        "task_id": Json::string(task.task_id),
      }),
    )
  }
  let message = profile.receipt(
    @ports.ToolReceipt::PlanAccepted(goal_id~, waiting~),
  )
  Json::object({
    "status": Json::string("accepted"),
    "goal_id": Json::string(goal_id),
    "tasks": Json::array(tasks),
    "message": Json::string(message),
  }).stringify()
}

///|
/// Build a JSON tool result for the model.
fn tool_error(message : String) -> String {
  "{\"status\":\"error\",\"message\":" + Json::string(message).stringify() + "}"
}

///|
/// Acceptance receipt for `delegate_goal`.
///
/// Only the goal was accepted: no task exists yet. The receipt is honest about
/// what happens next. With a planner the goal waits for a background plan,
/// which the session's single pump runs one goal at a time; without one it is
/// degraded to a single task as soon as the pump sees it. Neither case lets
/// the model claim work has already started.
fn tool_goal_accepted(
  profile : &@ports.ApplicationProfile,
  goal_id : String,
  planning : Bool,
) -> String {
  let message = profile.receipt(
    @ports.ToolReceipt::GoalAccepted(goal_id~, planning~),
  )
  Json::object({
    "status": Json::string("accepted"),
    "goal_id": Json::string(goal_id),
    "message": Json::string(message),
  }).stringify()
}

///|
/// Acceptance receipt for `delegate_task`.
///
/// The model gets this before any backend work starts, so its next response is
/// a short natural confirmation rather than a claim that the task finished. A
/// task with prerequisites is not running yet: the receipt says it waits for
/// them instead of telling the model to claim it is processing.
fn tool_accepted(
  profile : &@ports.ApplicationProfile,
  task_id : String,
  blocked : Bool,
) -> String {
  let message = profile.receipt(
    @ports.ToolReceipt::TaskAccepted(task_id~, blocked~),
  )
  Json::object({
    "status": Json::string("accepted"),
    "task_id": Json::string(task_id),
    "message": Json::string(message),
  }).stringify()
}

///|
/// Read an optional string tool field. Absent or blank means "", a present
/// value must be a string so a malformed declaration is rejected instead of
/// silently dropped.
fn tool_optional_string(
  arguments : String,
  key : String,
) -> Result[String, String] {
  let parsed = @json.parse(arguments) catch { _ => return Ok("") }
  match parsed {
    Json::Object(map) =>
      match map.get(key) {
        None => Ok("")
        Some(Json::String(value)) =>
          if value.trim() == "" {
            Ok("")
          } else {
            Ok(value)
          }
        Some(_) => Err(key + " must be a string")
      }
    _ => Ok("")
  }
}

///|
/// Read the optional `depends_on` field. Absent means no dependency; a present
/// value must be an array of non-empty task ids.
fn tool_depends_on(arguments : String) -> Result[Array[String], String] {
  let parsed = @json.parse(arguments) catch { _ => return Ok([]) }
  match parsed {
    Json::Object(map) =>
      match map.get("depends_on") {
        None => Ok([])
        Some(Json::Array(items)) => {
          let ids : Array[String] = []
          for item in items {
            match item {
              Json::String(value) if value.trim() != "" =>
                if !ids.contains(value) {
                  ids.push(value)
                }
              _ =>
                return Err("depends_on must be an array of non-empty task ids")
            }
          }
          Ok(ids)
        }
        Some(_) => Err("depends_on must be an array of non-empty task ids")
      }
    _ => Ok([])
  }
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
async fn writer_pump(
  ws : @websocket.Conn,
  outbound : @aqueue.Queue[@protocol.ServerEvent?],
  pending_goals : Ref[Map[String, @protocol.ServerEvent]],
) -> Unit {
  for ;; {
    match outbound.get() {
      Some(event) => {
        // A slot is free now, so a goal snapshot parked by a full queue can be
        // retried before this event is written.
        flush_pending_goals(pending_goals, outbound)
        send_event(ws, event) catch {
          _ => return
        }
      }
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
