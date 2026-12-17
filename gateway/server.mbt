///|
pub using @session {
  type ProviderFactory,
  type BackendFactory,
  type PlanFactory,
  type ReplanFactory,
  type PlanNormalizer,
  type Planner,
  type Workspaces,
  type BackendEntry,
  type AgentEntry,
  type AgentCatalog,
  type BackendCatalog,
  type SessionMetrics,
  type SessionLimiter,
  type SelectionCatalog,
  type RealtimeModelEntry,
  type RoutingBackend,
  outbound_capacity,
  tool_parameters,
  tool_json,
  session_tools,
  negotiate_capabilities,
  health_payload,
  health_json,
  default_max_sessions,
  default_max_tasks_per_session,
  default_max_running_tasks,
  default_progress_flush_ms,
  default_progress_announce_ms,
  default_max_backends,
  is_absolute_path,
  resolve_directory,
}

///|
/// How long one background planning call may take before the goal degrades to
/// a single task. The planner itself also bounds its model call; this is the
/// outer guard so a custom planner cannot hold a goal in `planning` forever.
let default_plan_timeout_ms : Int32 = 20000

///|
/// Default bound on how long a running task may stay silent. Re-exported for
/// shells that wire their own configuration.
pub let default_task_silence_ms : Int32 = @session.default_task_silence_ms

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
  task_silence_ms~ : Int32 = @session.default_task_silence_ms,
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
        task_silence_ms~,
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
        task_silence_ms~,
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
        task_silence_ms~,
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
        task_silence_ms~,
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
  task_silence_ms~ : Int32 = @session.default_task_silence_ms,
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
                task_silence_ms,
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
                task_silence_ms,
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
/// WebSocket transport implementation of the northbound endpoint seam. The
/// gateway keeps the socket, upgrade, and HTTP framing; the session core sees
/// only `NorthboundChannel` text frames.
struct WebSocketNorthbound {
  conn : @websocket.Conn
  closed : Ref[Bool]
}

///|
fn WebSocketNorthbound::new(conn : @websocket.Conn) -> WebSocketNorthbound {
  { conn, closed: Ref(false), }
}

///|
pub impl @ports.NorthboundChannel for WebSocketNorthbound with fn recv_text(
  self,
) {
  Some(self.conn.recv().text.read_all() catch { _ => return None })
}

///|
pub impl @ports.NorthboundChannel for WebSocketNorthbound with fn send_text(
  self,
  text,
) {
  self.conn.send_text(text)
}

///|
pub impl @ports.NorthboundChannel for WebSocketNorthbound with fn close(self) {
  if !self.closed.val {
    self.closed.val = true
    self.conn.send_close() catch {
      _ => ()
    }
  }
}

///|
/// One client connection: accept the WebSocket upgrade, then hand the
/// transport-free session core a `NorthboundChannel` to run the handshake and
/// session pumps over.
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
  task_silence_ms : Int32,
  workspaces : Workspaces,
  backends : BackendCatalog,
  selections : SelectionCatalog,
  max_backends~ : Int32,
  open_backend? : BackendFactory,
  planner? : Planner,
) -> Unit {
  let ws = @websocket.from_http_server(request, conn) catch {
    _ => {
      handle_not_found(conn)
      return
    }
  }
  defer ws.close()
  let channel = WebSocketNorthbound::new(ws)
  let config = @session.SessionConfig::new(
    max_tasks_per_session~,
    max_running_tasks~,
    progress_flush_ms~,
    progress_announce_ms~,
    plan_timeout_ms~,
    task_silence_ms~,
    workspaces~,
    backends~,
    selections~,
    max_backends~,
  )
  @session.run_session(
    channel as &@ports.NorthboundChannel,
    open_provider,
    profile,
    limiter,
    config,
    open_backend?,
    planner?,
  )
}
