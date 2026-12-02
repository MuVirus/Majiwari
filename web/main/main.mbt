// Majiwari browser client, compiled from MoonBit with Rabbita.
// Wire events and capability IDs are unchanged from the reference client.

///|
using @cmd {type Cmd, type Emit}

///|
using @html {type Html, text}

///|
const INPUT_RATE = 16000

///|
const OUTPUT_RATE = 24000

///|
const MAX_BACKOFF_MS = 8000

///|
const MAX_RECONNECT_ATTEMPTS = 8

///|
let capture_ref : Ref[Capture?] = Ref(None)

///|
let playback_ref : Ref[Playback?] = Ref(None)

///|
struct Capture {
  ctx : AudioContext
  playback_ctx : AudioContext
  node : AudioWorkletNode
  source : MediaStreamAudioSourceNode
  stream : MediaStream
}

///|
struct PlayingSource {
  source : AudioBufferSourceNode
  ended : Ref[Bool]
}

///|
struct Playback {
  ctx : AudioContext
  sources : Ref[Array[PlayingSource]]
  next_at : Ref[Double]
}

///|
enum Msg {
  Start
  Stop
  Interrupt
  AgentTick
  Reconnect
  SocketEvent(@websocket.Event)
  SocketFailed(String)
  CaptureResult(Result[Capture, String])
  MicFrame(Bytes)
  Log(String)
  BackendsLoaded(Result[Json, String])
  RootsLoaded(Result[Json, String])
  DirLoaded(Result[Json, String])
  BackendChanged(String)
  BrowseWorkspace
  ResetWorkspace
  DirChoose
  DirCancel
  DirUp
  DirRootChanged(String)
  DirEntryChosen(String)
  PermissionAnswer(String)
  PermissionTimeout(String)
}

///|
extern "js" fn location_search() -> String =
  #| () => location.search

///|
extern "js" fn location_protocol() -> String =
  #| () => location.protocol

///|
extern "js" fn location_host() -> String =
  #| () => location.host

///|
extern "js" fn encode_uri_component(value : String) -> String =
  #| (value) => encodeURIComponent(value)

///|
extern "js" fn decode_uri_component(value : String) -> String =
  #| (value) => decodeURIComponent(value)

///|
extern "js" fn show_dialog(id : String) =
  #| (id) => { const element = document.getElementById(id); if (element) element.showModal(); }

///|
extern "js" fn close_dialog(id : String) =
  #| (id) => { const element = document.getElementById(id); if (element && element.open) element.close(); }

///|
fn auth_token() -> String {
  let search = location_search()
  let raw = if search.has_prefix("?") { search[1:] } else { search }
  for pair in raw.split("&") {
    match pair.find("=") {
      Some(equals) if pair[:equals] == "token" =>
        return decode_uri_component(pair[equals + 1:].to_owned())
      _ => ()
    }
  }
  ""
}

///|
fn api_url(path : String) -> String {
  let token = auth_token()
  if token == "" {
    path
  } else {
    "\{path}?token=\{encode_uri_component(token)}"
  }
}

///|
fn socket_url() -> String {
  let scheme = if location_protocol() == "https:" { "wss" } else { "ws" }
  let token = auth_token()
  let query = if token == "" {
    ""
  } else {
    "?token=\{encode_uri_component(token)}"
  }
  "\{scheme}://\{location_host()}/api/realtime\{query}"
}

///|
fn set_running(model : Model, value : Bool) -> Unit {
  model.running = value
  apply_settings(model)
}

///|
fn send_json(emit : Emit[Msg], json : Json) -> Cmd {
  @websocket.send("realtime", @websocket.Json(json), failed=fn(message) {
    emit(Msg::Log("send failed: \{message}"))
  })
}

///|
fn send_simple(emit : Emit[Msg], event_type : String) -> Cmd {
  send_json(emit, Json::object({ "type": Json::string(event_type) }))
}

///|
fn stop_playback() -> Unit {
  match playback_ref.val {
    None => ()
    Some(player) => {
      for entry in player.sources.val {
        if !entry.ended.val {
          stop_source(entry.source)
        }
      }
      player.sources.val = []
      player.next_at.val = 0.0
    }
  }
}

///|
fn play_bytes(bytes : Bytes) -> Unit {
  match playback_ref.val {
    None => ()
    Some(player) => {
      let frames = bytes.length() / 2
      if frames == 0 {
        return
      }
      let buffer = create_audio_buffer(player.ctx, frames, OUTPUT_RATE)
      let channel = channel_data(buffer, 0)
      for index = 0; index < frames; index = index + 1 {
        let low = bytes[2 * index].to_int()
        let high = bytes[2 * index + 1].to_int()
        let raw = if high >= 128 {
          ((high << 8) | low) - 65536
        } else {
          (high << 8) | low
        }
        set_channel_sample(channel, index, raw.to_double() / 32768.0)
      }
      let source = create_buffer_source(player.ctx)
      set_source_buffer(source, buffer)
      connect(
        @js.Value::cast_from(source),
        @js.Value::cast_from(audio_context_destination(player.ctx)),
      )
      let now = audio_current_time(player.ctx)
      let at = if now > player.next_at.val { now } else { player.next_at.val }
      start_source(source, at)
      player.next_at.val = at + buffer_duration(buffer)
      let ended = Ref(false)
      set_on_ended(source, fn() { ended.val = true })
      player.sources.val.push({ source, ended, })
    }
  }
}

///|
fn teardown() -> Unit {
  match capture_ref.val {
    None => ()
    Some(capture) => {
      clear_worklet_handler(capture.node)
      disconnect(@js.Value::cast_from(capture.node))
      disconnect(@js.Value::cast_from(capture.source))
      for track in stream_tracks(capture.stream) {
        stop_track(track)
      }
      ignore(close_context(capture.ctx))
      ignore(close_context(capture.playback_ctx))
      capture_ref.val = None
    }
  }
  stop_playback()
  playback_ref.val = None
}

///|
fn hide_agent(model : Model) -> Unit {
  model.agent_active = false
  model.agent_started_ms = 0.0
  model.agent_state = ""
  model.agent_step = ""
  model.agent_text = ""
}

///|
fn show_agent(model : Model) -> Unit {
  if model.agent_active {
    return
  }
  model.agent_active = true
  model.agent_started_ms = now_ms()
  model.agent_state = "处理中 0.0s"
}

///|
fn finish_agent(model : Model, label : String) -> Unit {
  model.agent_active = false
  model.agent_state = label
}

///|
fn hide_permission(model : Model) -> Unit {
  model.permission_id = ""
}

///|
fn handle_message(model : Model, emit : Emit[Msg], text : String) -> Cmd {
  let event = match parse_json(text) {
    Some(value) => value
    None => {
      add_log(model, "ignored non-JSON frame")
      return @cmd.none
    }
  }
  match jstr(event, "type") {
    "session.ready" => {
      model.session_id = jstr(event, "sessionId")
      model.reconnect_attempt = 0
      model.received_audio_seconds = 0.0
      model.task_line = ""
      hide_agent(model)
      let backend = jstr(event, "backend")
      let workspace = jstr(event, "workspace")
      let backend_label = if backend == "" { "(default)" } else { backend }
      let workspace_label = if workspace == "" { "(none)" } else { workspace }
      add_log(
        model,
        "ready session=\{model.session_id} backend=\{backend_label} workspace=\{workspace_label}",
      )
      refresh_status(model)
      @cmd.none
    }
    "transcript.partial" | "transcript.final" => {
      let role = jstr(event, "role")
      let index = line_for(model, role)
      model.transcript[index] = { role, text: jstr(event, "text"), }
      if jstr(event, "type") == "transcript.final" && role == "assistant" {
        model.assistant_line = -1
      }
      @cmd.none
    }
    "audio.delta" => {
      let audio = base64_decode(jstr(event, "data"))
      model.received_audio_seconds = model.received_audio_seconds +
        audio.length().to_double() / 2.0 / OUTPUT_RATE.to_double()
      play_bytes(audio)
      refresh_status(model)
      @cmd.none
    }
    "playback.clear" => {
      add_log(model, "playback.clear reason=\{jstr(event, "reason")}")
      stop_playback()
      reset_lines(model)
      if jstr(event, "reason") == "user_interruption" {
        hide_agent(model)
      }
      @cmd.none
    }
    "task.updated" => {
      show_agent(model)
      let step = jstr(event, "step")
      let text = jstr(event, "text")
      if step != "" {
        model.agent_step = step
      }
      if text != "" {
        model.agent_text = text
      }
      match jstr(event, "status") {
        "running" | "queued" =>
          model.task_line = if step == "" {
            "代理处理中 \{text.length()} 字"
          } else {
            "代理处理中 \{text.length()} 字 · \{step}"
          }
        "completed" => {
          model.task_line = "代理完成 \{text.length()} 字"
          finish_agent(
            model,
            "完成，用时 \{fixed1(elapsed_ms(model.agent_started_ms) / 1000.0)}s",
          )
          add_log(model, "task \{jstr(event, "taskId")} completed")
        }
        "cancelled" => {
          model.task_line = "代理已取消"
          finish_agent(model, "已取消")
          add_log(model, "task \{jstr(event, "taskId")} cancelled")
        }
        _ => {
          model.task_line = "代理失败"
          finish_agent(model, "失败")
          add_log(model, "task \{jstr(event, "taskId")} failed: \{text}")
        }
      }
      refresh_status(model)
      @cmd.none
    }
    "permission.request" => {
      hide_permission(model)
      model.permission_id = jstr(event, "requestId")
      model.permission_text = "\{jstr(event, "operation")} · \{jstr(event, "description")}"
      model.permission_timeout_ms = jnum(event, "timeoutMs").to_int()
      add_log(
        model,
        "permission requested: \{jstr(event, "operation")} \{jstr(event, "description")}",
      )
      let request_id = model.permission_id
      @cmd.delay(
        emit(Msg::PermissionTimeout(request_id)),
        if model.permission_timeout_ms < 1000 {
          1000
        } else {
          model.permission_timeout_ms
        },
      )
    }
    "permission.resolved" => {
      hide_permission(model)
      add_log(
        model,
        "permission \{jstr(event, "requestId")} \{jstr(event, "decision")} (\{jstr(event, "source")})",
      )
      @cmd.none
    }
    "error" => {
      let code = jstr(event, "code")
      add_log(model, "error \{code}: \{jstr(event, "message")}")
      if jbool(event, "retryable") {
        model.status = "上游错误：\{code}，等待重连"
      } else {
        model.fatal = true
        model.status = "不可恢复的错误：\{code}"
      }
      @cmd.none
    }
    other => {
      add_log(model, "event \{other}")
      @cmd.none
    }
  }
}

///|
fn pow2(exponent : Int32) -> Int32 {
  let mut result = 1
  for _ in 0..<exponent {
    result = result * 2
  }
  result
}

///|
fn schedule_reconnect(model : Model, emit : Emit[Msg]) -> Cmd {
  if model.reconnect_attempt >= MAX_RECONNECT_ATTEMPTS {
    add_log(model, "giving up after \{model.reconnect_attempt} attempts")
    model.status = "重连失败，请点“开始”重试"
    teardown()
    set_running(model, false)
    return @cmd.none
  }
  model.reconnect_attempt = model.reconnect_attempt + 1
  let delay = if pow2(model.reconnect_attempt - 1) > MAX_BACKOFF_MS / 500 {
    MAX_BACKOFF_MS
  } else {
    500 * pow2(model.reconnect_attempt - 1)
  }
  model.status = "连接断开，\{delay} ms 后重连（第 \{model.reconnect_attempt} 次）"
  add_log(
    model,
    "reconnect in \{delay} ms (attempt \{model.reconnect_attempt})",
  )
  @cmd.delay(emit(Msg::Reconnect), delay)
}

///|
fn connect_socket(emit : Emit[Msg]) -> Cmd {
  @websocket.connect(
    "realtime",
    socket_url(),
    on_event=fn(event) { emit(Msg::SocketEvent(event)) },
    failed=fn(message) { emit(Msg::SocketFailed(message)) },
  )
}

///|
fn hello(model : Model) -> Json {
  let capabilities = [
    "realtime.audio-in", "realtime.audio-out", "realtime.text-in", "realtime.interrupt",
    "realtime.playback-clear", "realtime.task", "realtime.permission", "realtime.workspace",
    "realtime.backend",
  ]
  Json::object({
    "type": Json::string("session.hello"),
    "requestId": Json::string("c-\{now_ms().to_int()}"),
    "protocolVersion": Json::string("0.6.4"),
    "capabilities": Json::array(capabilities.map(Json::string)),
    "backend": Json::string(model.backend_selected),
    "workspace": Json::string(
      if workspace_required(model) {
        model.workspace_path
      } else {
        ""
      },
    ),
  })
}

///|
fn start_capture(emit : Emit[Msg]) -> Cmd {
  @cmd.perform(
    fn(result : Result[Capture, String]) { emit(Msg::CaptureResult(result)) },
    async fn() noraise {
      try {
        let ctx = new_audio_context(INPUT_RATE)
        add_worklet_module(audio_worklet(ctx), "/pcm-worklet.js").wait()
        let stream = get_user_media(true, true, true).wait()
        let source = create_media_stream_source(ctx, stream)
        let node = new_aworklet_node(ctx, "pcm-capture")
        connect(@js.Value::cast_from(source), @js.Value::cast_from(node))
        let mute = create_gain(ctx)
        set_gain(mute, 0.0)
        connect(@js.Value::cast_from(node), @js.Value::cast_from(mute))
        connect(
          @js.Value::cast_from(mute),
          @js.Value::cast_from(audio_context_destination(ctx)),
        )
        Ok({
          ctx,
          playback_ctx: new_audio_context(OUTPUT_RATE),
          node,
          source,
          stream,
        })
      } catch {
        error => Err(error.to_string())
      } noraise {
        result => result
      }
    },
  )
}

///|
fn fetch_json(
  url : String,
  tag : (Result[Json, String]) -> Msg,
  emit : Emit[Msg],
) -> Cmd {
  @http.get(url).expect_json(fn(result) {
    emit(
      tag(
        match result {
          Ok(json) => Ok(json)
          Err(error) => Err(error.to_string())
        },
      ),
    )
  })
}

///|
fn settings_cmds(emit : Emit[Msg]) -> Cmd {
  @cmd.batch([
    fetch_json(
      api_url("/api/backends"),
      fn(result) { Msg::BackendsLoaded(result) },
      emit,
    ),
    fetch_json(
      api_url("/api/fs/roots"),
      fn(result) { Msg::RootsLoaded(result) },
      emit,
    ),
  ])
}

///|
fn load_roots(emit : Emit[Msg]) -> Cmd {
  fetch_json(
    api_url("/api/fs/roots"),
    fn(result) { Msg::RootsLoaded(result) },
    emit,
  )
}

///|
fn list_directory(model : Model, path : String, emit : Emit[Msg]) -> Cmd {
  model.picker_error = ""
  let separator = if api_url("/api/fs/roots").contains("?") { "&" } else { "?" }
  let url = "\{api_url("/api/fs/list")}\{separator}path=\{encode_uri_component(path)}"
  fetch_json(url, fn(result) { Msg::DirLoaded(result) }, emit)
}

///|
fn update(previous : Model, message : Msg, emit : Emit[Msg]) -> (Model, Cmd) {
  // Rabbita re-renders only when !Eq::equal(old, new). Mutating the passed
  // model in place leaves both sides pointing at the same value, so start from
  // a fresh copy and advance the revision to guarantee a distinct state.
  let model = copy_model(previous)
  model.revision = model.revision + 1
  match message {
    Msg::Start => {
      guard !model.running else { (model, @cmd.none) }
      model.fatal = false
      model.reconnect_attempt = 0
      model.received_audio_seconds = 0.0
      model.session_id = ""
      set_running(model, true)
      model.status = "连接中…"
      reset_lines(model)
      model.transcript = []
      (model, start_capture(emit))
    }
    Msg::Stop => {
      guard model.running else { (model, @cmd.none) }
      let commands : Array[Cmd] = []
      if model.socket_open {
        commands.push(send_simple(emit, "session.close"))
      }
      commands.push(@websocket.close("realtime"))
      teardown()
      set_running(model, false)
      model.status = "未连接"
      add_log(model, "stopped")
      (model, @cmd.batch(commands))
    }
    Msg::Interrupt => {
      guard model.running else { (model, @cmd.none) }
      stop_playback()
      (model, send_simple(emit, "session.interrupt"))
    }
    Msg::CaptureResult(Ok(capture)) => {
      capture_ref.val = Some(capture)
      playback_ref.val = Some({
        ctx: capture.playback_ctx,
        sources: Ref([]),
        next_at: Ref(0.0),
      })
      add_log(model, "microphone streaming")
      (
        model,
        @cmd.batch([
          set_worklet_handler(
            capture.node,
            emit.map(fn(bytes) { Msg::MicFrame(bytes) }),
          ),
          connect_socket(emit),
        ]),
      )
    }
    Msg::CaptureResult(Err(error)) => {
      add_log(model, "microphone failed: \{error}")
      model.status = "麦克风不可用，需要 https 或 127.0.0.1"
      teardown()
      set_running(model, false)
      (model, @cmd.none)
    }
    Msg::MicFrame(bytes) => {
      let event = Json::object({
        "type": Json::string("input.audio.append"),
        "data": Json::string(base64_encode(bytes)),
        "format": Json::string("pcm16"),
        "sampleRate": Json::number(INPUT_RATE.to_double()),
        "channels": Json::number(1.0),
      })
      (model, send_json(emit, event))
    }
    Msg::SocketEvent(@websocket.Event::Opened) => {
      model.socket_open = true
      add_log(model, "socket open, hello sent")
      model.status = "握手中…"
      (model, send_json(emit, hello(model)))
    }
    Msg::SocketEvent(@websocket.Event::Message(text)) =>
      (model, handle_message(model, emit, text))
    Msg::SocketEvent(@websocket.Event::Closed(_)) => {
      model.socket_open = false
      stop_playback()
      if model.fatal {
        model.status = "已停止：不可恢复的错误"
        set_running(model, false)
        (model, @cmd.none)
      } else if !model.running {
        model.status = "未连接"
        (model, @cmd.none)
      } else {
        (model, schedule_reconnect(model, emit))
      }
    }
    Msg::SocketEvent(@websocket.Event::Errored) => {
      add_log(model, "socket error")
      (model, @cmd.none)
    }
    Msg::SocketFailed(message) => {
      add_log(model, "socket failed: \{message}")
      (model, @cmd.none)
    }
    Msg::Reconnect => {
      guard model.running && !model.fatal else { (model, @cmd.none) }
      (model, connect_socket(emit))
    }
    Msg::AgentTick => {
      if model.agent_active {
        model.agent_state = "处理中 \{fixed1(elapsed_ms(model.agent_started_ms) / 1000.0)}s"
      }
      (model, @cmd.none)
    }
    Msg::PermissionTimeout(request_id) => {
      if model.permission_id == request_id {
        add_log(model, "permission timed out")
        hide_permission(model)
      }
      (model, @cmd.none)
    }
    Msg::PermissionAnswer(decision) => {
      guard model.permission_id != "" else { (model, @cmd.none) }
      let request_id = model.permission_id
      hide_permission(model)
      let event = Json::object({
        "type": Json::string("permission.respond"),
        "requestId": Json::string(request_id),
        "decision": Json::string(decision),
      })
      add_log(model, "permission answered: \{decision}")
      (model, send_json(emit, event))
    }
    Msg::Log(message) => {
      add_log(model, message)
      (model, @cmd.none)
    }
    Msg::BackendsLoaded(Ok(json)) => {
      model.backends = jarr(json, "backends").map(fn(entry) {
        {
          id: jstr(entry, "id"),
          label: jstr(entry, "label"),
          requires_workspace: jbool(entry, "requiresWorkspace"),
        }
      })
      model.backend_default = jstr(json, "default")
      if model.backends.length() > 0 {
        model.backend_selected = model.backend_default
        let available = model.backends.any(fn(entry) {
          entry.id == model.backend_selected
        })
        if !available {
          model.backend_selected = model.backends[0].id
        }
      }
      apply_settings(model)
      (model, @cmd.none)
    }
    Msg::BackendsLoaded(Err(error)) => {
      model.backends = []
      model.fs_enabled = false
      apply_settings(model)
      add_log(model, "settings unavailable: \{error}")
      (model, @cmd.none)
    }
    Msg::RootsLoaded(Ok(json)) => {
      model.fs_enabled = jbool(json, "enabled")
      model.workspace_default = jstr(json, "default")
      model.picker_roots = jarr(json, "roots").map(fn(root) {
        { name: jstr(root, "name"), path: jstr(root, "path"), }
      })
      apply_settings(model)
      if model.picker_pending {
        model.picker_pending = false
        let default_root = jstr(json, "default")
        let first_root = if model.picker_roots.length() > 0 {
          model.picker_roots[0].path
        } else {
          ""
        }
        let start = if model.workspace_path != "" {
          model.workspace_path
        } else if default_root != "" {
          default_root
        } else {
          first_root
        }
        if start == "" {
          model.picker_error = "没有可浏览的根目录"
          (model, @cmd.none)
        } else {
          (model, list_directory(model, start, emit))
        }
      } else {
        (model, @cmd.none)
      }
    }
    Msg::RootsLoaded(Err(error)) => {
      add_log(model, "settings unavailable: \{error}")
      (model, @cmd.none)
    }
    Msg::BackendChanged(value) => {
      model.backend_selected = value
      apply_settings(model)
      let label = match selected_backend(model) {
        Some(entry) => if entry.label == "" { entry.id } else { entry.label }
        None => value
      }
      add_log(model, "backend selected: \{label}")
      (model, @cmd.none)
    }
    Msg::BrowseWorkspace => {
      show_dialog("dir-dialog")
      model.picker_open = true
      model.picker_pending = true
      model.picker_error = ""
      (model, load_roots(emit))
    }
    Msg::ResetWorkspace => {
      model.workspace_path = ""
      apply_settings(model)
      add_log(model, "workspace reset to default")
      (model, @cmd.none)
    }
    Msg::DirRootChanged(path) => (model, list_directory(model, path, emit))
    Msg::DirUp => {
      guard model.picker_parent != "" else { (model, @cmd.none) }
      let parent = model.picker_parent
      (model, list_directory(model, parent, emit))
    }
    Msg::DirEntryChosen(path) => (model, list_directory(model, path, emit))
    Msg::DirLoaded(Ok(json)) => {
      model.picker_error = ""
      model.picker_path = jstr(json, "path")
      model.picker_parent = jstr(json, "parent")
      model.picker_entries = jarr(json, "entries").map(fn(entry) {
        { name: jstr(entry, "name"), path: jstr(entry, "path"), }
      })
      if jbool(json, "truncated") {
        model.picker_error = "目录条目过多，只显示前 1000 项；请选择更具体的目录。"
      }
      (model, @cmd.none)
    }
    Msg::DirLoaded(Err(error)) => {
      model.picker_error = error
      (model, @cmd.none)
    }
    Msg::DirChoose => {
      guard model.picker_path != "" else { (model, @cmd.none) }
      model.workspace_path = model.picker_path
      apply_settings(model)
      close_dialog("dir-dialog")
      model.picker_open = false
      add_log(model, "workspace selected: \{model.picker_path}")
      (model, @cmd.none)
    }
    Msg::DirCancel => {
      close_dialog("dir-dialog")
      model.picker_open = false
      (model, @cmd.none)
    }
  }
}

///|
fn subscriptions(model : Model, emit : Emit[Msg]) -> @sub.Sub {
  if model.agent_active {
    @sub.every(200, emit(Msg::AgentTick))
  } else {
    @sub.none
  }
}

///|
fn log_html(model : Model) -> Html {
  @html.pre(id="log", class="log", [text(model.logs.join("\n"))])
}

///|
fn transcript_html(model : Model) -> Html {
  @html.div(
    id="transcript",
    class="transcript",
    model.transcript.map(fn(line) {
      @html.div([
        @html.span(class="role", [
          text(if line.role == "user" { "你" } else { "助手" }),
        ]),
        @html.span([text(line.text)]),
      ])
    }),
  )
}

///|
fn view(model : Model, emit : Emit[Msg]) -> Html {
  let backend_options = model.backends.map(fn(entry) {
    @html.option(value=entry.id, selected=entry.id == model.backend_selected, [
      text(if entry.label == "" { entry.id } else { entry.label }),
    ])
  })
  let workspace_placeholder = if !selected_backend(model)
    .map(fn(entry) { entry.requires_workspace })
    .unwrap_or(false) {
    "此后端不使用工作目录"
  } else if !model.fs_enabled {
    "本部署没有可用的 ACP 目录"
  } else if model.workspace_default == "" {
    "默认"
  } else {
    "默认（\{model.workspace_default}）"
  }
  let need_workspace = workspace_required(model)
  @html.main_([
    @html.h1([text("Majiwari")]),
    @html.p(class="hint", [
      text(
        "参考客户端：麦克风 → 网关 → DashScope Realtime → 播放。需要 Chrome 或 ",
      ),
      text("Edge，且页面必须通过 "),
      @html.code([text("http://127.0.0.1")]),
      text(" 访问。"),
    ]),
    @html.div(class="controls", [
      @html.button(
        id="start",
        type_="button",
        disabled=model.running,
        on_click=emit(Msg::Start),
        [text("开始")],
      ),
      @html.button(
        id="stop",
        type_="button",
        disabled=!model.running,
        on_click=emit(Msg::Stop),
        [text("停止")],
      ),
      @html.button(
        id="interrupt",
        type_="button",
        disabled=!model.running,
        on_click=emit(Msg::Interrupt),
        [text("打断")],
      ),
    ]),
    @html.div(class="settings", [
      @html.label(for_="backend", [text("后台代理")]),
      @html.select(
        id="backend",
        disabled=model.running || model.backends.length() == 0,
        on_change=fn(value) { emit(Msg::BackendChanged(value)) },
        backend_options,
      ),
    ]),
    @html.div(class="workspace", [
      @html.label(for_="workspace-path", [text("工作目录")]),
      @html.input(
        id="workspace-path",
        value=if need_workspace { model.workspace_path } else { "" },
        read_only=true,
        placeholder=workspace_placeholder,
      ),
      @html.button(
        id="workspace-browse",
        type_="button",
        disabled=model.running || !need_workspace,
        on_click=emit(Msg::BrowseWorkspace),
        [text("浏览…")],
      ),
      @html.button(
        id="workspace-reset",
        type_="button",
        disabled=model.running || !need_workspace,
        on_click=emit(Msg::ResetWorkspace),
        [text("用默认")],
      ),
    ]),
    @html.dialog(id="dir-dialog", [
      @html.h2([text("选择工作目录")]),
      @html.div(class="dir-toolbar", [
        @html.button(
          id="dir-up",
          type_="button",
          disabled=model.picker_parent == "",
          on_click=emit(Msg::DirUp),
          [text("上级")],
        ),
        @html.select(
          id="dir-roots",
          on_change=fn(value) { emit(Msg::DirRootChanged(value)) },
          model.picker_roots.map(fn(root) {
            @html.option(value=root.path, [
              text(if root.name == "" { root.path } else { root.name }),
            ])
          }),
        ),
      ]),
      @html.p(id="dir-path", class="dir-path", [text(model.picker_path)]),
      @html.ul(
        id="dir-list",
        class="dir-list",
        model.picker_entries.map(fn(entry) {
          @html.li([
            @html.button(
              type_="button",
              class="dir-entry",
              on_click=emit(Msg::DirEntryChosen(entry.path)),
              [text(entry.name)],
            ),
          ])
        }),
      ),
      @html.p(
        id="dir-error",
        class="\{if model.picker_error == "" { "dir-error hidden" } else { "dir-error" }}",
        [text(model.picker_error)],
      ),
      @html.div(class="controls", [
        @html.button(
          id="dir-choose",
          type_="button",
          on_click=emit(Msg::DirChoose),
          [text("选择此目录")],
        ),
        @html.button(
          id="dir-cancel",
          type_="button",
          on_click=emit(Msg::DirCancel),
          [text("取消")],
        ),
      ]),
    ]),
    @html.p(id="status", class="status", [text(model.status)]),
    @html.section(
      id="agent",
      class="\{if model.agent_active { "agent" } else { "agent hidden" }}",
      [
        @html.h2([
          text("后台代理 "),
          @html.span(id="agent-state", class="agent-state", [
            text(model.agent_state),
          ]),
        ]),
        @html.p(id="agent-step", class="agent-step", [text(model.agent_step)]),
        @html.pre(id="agent-text", class="agent-text", [text(model.agent_text)]),
      ],
    ),
    @html.section(
      id="permission",
      class="\{if model.permission_id == "" { "permission hidden" } else { "permission" }}",
      [
        @html.h2([text("需要批准")]),
        @html.p(id="permission-text", class="permission-text", [
          text(model.permission_text),
        ]),
        @html.div(class="controls", [
          @html.button(on_click=emit(Msg::PermissionAnswer("allow_once")), [
            text("允许一次"),
          ]),
          @html.button(on_click=emit(Msg::PermissionAnswer("allow_task")), [
            text("本次任务都允许"),
          ]),
          @html.button(on_click=emit(Msg::PermissionAnswer("allow_session")), [
            text("本会话都允许"),
          ]),
          @html.button(on_click=emit(Msg::PermissionAnswer("deny")), [
            text("拒绝"),
          ]),
        ]),
      ],
    ),
    @html.section([@html.h2([text("对话")]), transcript_html(model)]),
    @html.section([@html.h2([text("事件")]), log_html(model)]),
  ])
}

///|
fn app() -> @rabbita.Val[Html] {
  let (model, emit) = @rabbita.create_state_with_init(
    init=fn(_emit) { (initial_model(), settings_cmds(_emit)) },
    update~,
    subscriptions~,
  )
  model.map(fn(current) { view(current, emit) })
}

///|
fn main {
  @rabbita.new(app).mount("app")
}
