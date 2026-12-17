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
  HealthLoaded(Result[Json, String])
  BackendsLoaded(Result[Json, String])
  RootsLoaded(Result[Json, String])
  DirLoaded(Result[Json, String])
  BackendChanged(String)
  AgentChanged(String)
  RealtimeModelChanged(String)
  RealtimeVoiceChanged(String)
  VoicePipelineChanged(String)
  AcpModelChanged(String)
  AsrModelChanged(String)
  TtsModelChanged(String)
  TtsVoiceChanged(String)
  BrowseWorkspace
  ResetWorkspace
  DirChoose
  DirCancel
  DirUp
  DirRootChanged(String)
  DirEntryChosen(String)
  PermissionAnswer(String)
  PermissionTimeout(String)
  TabChanged(String)
  SideChanged(String)
  SettingsSectionChanged(String)
  ChatInput(String)
  ChatSend
  ChatScrolled
  CopySession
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
extern "js" fn location_origin() -> String =
  #| () => location.origin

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
extern "js" fn copy_text(value : String) =
  #| (value) => {
  #|   if (navigator.clipboard && navigator.clipboard.writeText) {
  #|     navigator.clipboard.writeText(value).catch(() => {});
  #|   }
  #| }

///|
extern "js" fn chat_pinned() -> Bool =
  #| () => {
  #|   const element = document.getElementById("chat-scroll");
  #|   if (!element) return true;
  #|   return element.scrollHeight - element.scrollTop - element.clientHeight < 24;
  #| }

///|
extern "js" fn scroll_chat_to_bottom() =
  #| () => {
  #|   requestAnimationFrame(() => {
  #|     const element = document.getElementById("chat-scroll");
  #|     if (element) element.scrollTop = element.scrollHeight;
  #|   });
  #| }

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
fn scroll_cmd(model : Model) -> Cmd {
  if model.chat_pinned {
    @cmd.custom_cmd(fn(_scheduler) { scroll_chat_to_bottom() })
  } else {
    @cmd.none
  }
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
/// Microphone level as mean absolute amplitude, scaled for a speech meter.
fn pcm_level(bytes : Bytes) -> Double {
  let frames = bytes.length() / 2
  if frames == 0 {
    return 0.0
  }
  let mut sum = 0.0
  for index = 0; index < frames; index = index + 1 {
    let low = bytes[2 * index].to_int()
    let high = bytes[2 * index + 1].to_int()
    let raw = if high >= 128 {
      ((high << 8) | low) - 65536
    } else {
      (high << 8) | low
    }
    let value = raw.to_double() / 32768.0
    let magnitude = if value < 0.0 { -value } else { value }
    sum = sum + magnitude
  }
  let level = sum / frames.to_double() * 6.0
  if level > 1.0 {
    1.0
  } else {
    level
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
  model.agent_state = "处理中"
}

///|
fn finish_agent(model : Model, label : String) -> Unit {
  model.agent_active = false
  model.agent_state = label
}

///|
fn hide_permission(model : Model) -> Unit {
  model.permission_id = ""
  // Clear the client copy too, otherwise the next synced event would bring the
  // dismissed prompt back.
  model.client.permission = None
}

///|
fn handle_message(model : Model, emit : Emit[Msg], text : String) -> Cmd {
  let event = @client.decode_server_event(text)
  @client.apply_event(model.client, event)
  sync_client_state(model)
  match event {
    @client.ServerEvent::Ready(..) => {
      model.reconnect_attempt = 0
      model.received_audio_seconds = 0.0
      model.error_text = ""
      hide_agent(model)
      add_log(
        model,
        "ready session=\{model.client.session_id} backend=\{model.client.backend}",
      )
      scroll_cmd(model)
    }
    @client.ServerEvent::TextDelta(..) => scroll_cmd(model)
    @client.ServerEvent::AudioDelta(data~) => {
      let audio = @client.base64_decode(data)
      model.received_audio_seconds = model.received_audio_seconds +
        audio.length().to_double() / 2.0 / OUTPUT_RATE.to_double()
      play_bytes(audio)
      @cmd.none
    }
    @client.ServerEvent::PlaybackClear(reason~) => {
      add_log(model, "playback.clear reason=\{reason}")
      stop_playback()
      if reason == "user_interruption" {
        hide_agent(model)
      }
      @cmd.none
    }
    @client.ServerEvent::TaskUpdated(task_id~, status~, step~, text~, ..) => {
      if status != "blocked" && status != "queued" {
        show_agent(model)
      }
      if step != "" {
        model.agent_step = step
      }
      if text != "" {
        model.agent_text = text
      }
      match status {
        // A blocked task is accepted but not executing: it waits for its
        // prerequisites, so it must not show the agent as processing.
        "blocked" =>
          if !model.agent_active {
            model.agent_state = "等待前置"
          }
        // Promotion out of `blocked` must drop the waiting label instead of
        // leaving it until the task starts running.
        "queued" => if !model.agent_active { model.agent_state = "排队中" }
        "running" => ()
        "completed" => {
          finish_agent(
            model,
            "完成 \{clock_text(elapsed_ms(model.agent_started_ms))}",
          )
          add_log(model, "task \{task_id} completed")
        }
        "cancelled" => {
          finish_agent(model, "已取消")
          add_log(model, "task \{task_id} cancelled")
        }
        _ => {
          finish_agent(model, "失败")
          add_log(model, "task \{task_id} failed: \{text}")
        }
      }
      @cmd.none
    }
    @client.ServerEvent::GoalUpdated(goal_id~, state~, ..) => {
      add_log(model, "goal \{goal_id} \{state}")
      @cmd.none
    }
    @client.ServerEvent::PermissionRequest(timeout_ms~, ..) => {
      add_log(model, "permission requested: \{model.permission_text}")
      model.permission_started_ms = now_ms()
      let request_id = model.permission_id
      @cmd.delay(
        emit(Msg::PermissionTimeout(request_id)),
        if timeout_ms < 1000 {
          1000
        } else {
          timeout_ms
        },
      )
    }
    @client.ServerEvent::PermissionResolved(id~, decision~, source~) => {
      add_log(model, "permission \{id} \{decision} (\{source})")
      @cmd.none
    }
    @client.ServerEvent::ErrorEvent(code~, message~, ..) => {
      add_log(model, "error \{code}: \{message}")
      model.error_text = if model.fatal {
        "不可恢复：\{code}"
      } else {
        "上游错误：\{code}"
      }
      @cmd.none
    }
    @client.ServerEvent::SessionClosed(reason~) => {
      add_log(model, "session closed: \{reason}")
      @cmd.none
    }
    @client.ServerEvent::Unknown(kind~) => {
      add_log(model, "event \{kind}")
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
    model.error_text = "重连失败"
    teardown()
    model.worklet_ready = false
    model.input_level = 0.0
    set_running(model, false)
    return @cmd.none
  }
  model.reconnect_attempt = model.reconnect_attempt + 1
  let delay = if pow2(model.reconnect_attempt - 1) > MAX_BACKOFF_MS / 500 {
    MAX_BACKOFF_MS
  } else {
    500 * pow2(model.reconnect_attempt - 1)
  }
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
  let capabilities = @client.base_capabilities()
  if model.model_select_supported {
    capabilities.push("realtime.model-select")
  }
  if model.pipeline_select_supported {
    capabilities.push("realtime.pipeline-select")
  }
  if model.segmented_select_supported {
    capabilities.push("realtime.segmented-select")
  }
  // Older gateways do not advertise these fields; omit them so they keep
  // working. The client core also drops them without the capability.
  let agent = if model.agent_select_supported &&
    acp_selected(model) &&
    model.agent_selected != "" {
    Some(model.agent_selected)
  } else {
    None
  }
  // Only an explicit user choice travels as an override. An untouched select
  // sends nothing, so the gateway keeps its configured process default.
  let send_realtime = model.realtime_selection_touched &&
    model.realtime_model_selected != ""
  let realtime_model = if send_realtime {
    Some(model.realtime_model_selected)
  } else {
    None
  }
  let realtime_voice = if send_realtime && model.realtime_voice_selected != "" {
    Some(model.realtime_voice_selected)
  } else {
    None
  }
  let acp_model = if model.acp_model_selected == "" {
    None
  } else {
    Some(model.acp_model_selected)
  }
  // Send the selected pipeline whenever the gateway offers a choice; older
  // gateways lack the capability and the client core drops the field anyway.
  let voice_pipeline = if model.pipeline_select_supported &&
    voice_pipeline_options(model).length() > 0 &&
    model.voice_pipeline_selected != "" {
    Some(model.voice_pipeline_selected)
  } else {
    None
  }
  // Segmented-pipeline selections: free-form ids sent only when the gateway
  // advertises the capability and the input is non-empty. An empty input
  // keeps the process default shown as the placeholder.
  let segmented_supported = model.segmented_select_supported
  let asr_model = if segmented_supported && model.asr_model_selected != "" {
    Some(model.asr_model_selected)
  } else {
    None
  }
  let tts_model = if segmented_supported && model.tts_model_selected != "" {
    Some(model.tts_model_selected)
  } else {
    None
  }
  let tts_voice = if segmented_supported && model.tts_voice_selected != "" {
    Some(model.tts_voice_selected)
  } else {
    None
  }
  @client.encode_hello(
    request_id="c-\{now_ms().to_int()}",
    capabilities~,
    backend=model.backend_selected,
    workspace=if workspace_required(model) { model.workspace_path } else { "" },
    agent~,
    realtime_model~,
    realtime_voice~,
    acp_model~,
    voice_pipeline~,
    asr_model~,
    tts_model~,
    tts_voice~,
  )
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
      api_url("/api/health"),
      fn(result) { Msg::HealthLoaded(result) },
      emit,
    ),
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
      model.error_text = ""
      model.mic_error = ""
      model.mic_device = ""
      model.worklet_ready = false
      model.input_level = 0.0
      model.reconnect_attempt = 0
      model.received_audio_seconds = 0.0
      model.session_id = ""
      set_running(model, true)
      @client.start_connecting(model.client)
      model.client.backend = model.backend_selected
      model.client.agent = model.agent_selected
      model.client.workspace = model.workspace_path
      model.client.realtime_model = model.realtime_model_selected
      model.client.realtime_voice = model.realtime_voice_selected
      model.client.acp_model = model.acp_model_selected
      model.client.voice_pipeline = model.voice_pipeline_selected
      model.transcript = []
      model.agent_step = ""
      model.agent_text = ""
      model.chat_pinned = true
      (model, start_capture(emit))
    }
    Msg::Stop => {
      guard model.running else { (model, @cmd.none) }
      let commands : Array[Cmd] = []
      if model.socket_open {
        commands.push(send_json(emit, @client.encode_session_close()))
      }
      commands.push(@websocket.close("realtime"))
      teardown()
      model.worklet_ready = false
      model.mic_device = ""
      model.input_level = 0.0
      set_running(model, false)
      @client.mark_closed(model.client, "stopped")
      add_log(model, "stopped")
      (model, @cmd.batch(commands))
    }
    Msg::Interrupt => {
      guard model.running else { (model, @cmd.none) }
      stop_playback()
      (model, send_json(emit, @client.encode_interrupt()))
    }
    Msg::CaptureResult(Ok(capture)) => {
      capture_ref.val = Some(capture)
      playback_ref.val = Some({
        ctx: capture.playback_ctx,
        sources: Ref([]),
        next_at: Ref(0.0),
      })
      model.worklet_ready = true
      model.mic_error = ""
      let tracks = stream_tracks(capture.stream)
      if tracks.length() > 0 {
        model.mic_device = track_label(tracks[0])
      }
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
      model.worklet_ready = false
      model.mic_error = error
      model.input_level = 0.0
      teardown()
      set_running(model, false)
      (model, @cmd.none)
    }
    Msg::MicFrame(bytes) => {
      model.input_level = pcm_level(bytes)
      let event = @client.encode_audio_append(
        data=@client.base64_encode(bytes),
        sample_rate=INPUT_RATE,
        channels=1,
      )
      (model, send_json(emit, event))
    }
    Msg::SocketEvent(@websocket.Event::Opened) => {
      model.socket_open = true
      model.gateway_known = true
      model.gateway_ok = true
      model.error_text = ""
      add_log(model, "socket open, hello sent")
      (model, send_json(emit, hello(model)))
    }
    Msg::SocketEvent(@websocket.Event::Message(text)) =>
      (model, handle_message(model, emit, text))
    Msg::SocketEvent(@websocket.Event::Closed(_)) => {
      model.socket_open = false
      stop_playback()
      if model.fatal {
        teardown()
        model.worklet_ready = false
        model.input_level = 0.0
        set_running(model, false)
        (model, @cmd.none)
      } else if !model.running {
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
      // A reconnect is a new upstream session: drop the previous session's
      // tasks, goals, transcript, and pending permission before re-helloing.
      @client.start_connecting(model.client)
      model.session_id = ""
      model.transcript = []
      model.permission_id = ""
      hide_agent(model)
      (model, connect_socket(emit))
    }
    Msg::AgentTick => {
      if model.agent_active {
        model.agent_state = "处理中"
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
      let event = @client.encode_permission_reply(request_id~, decision~)
      add_log(model, "permission answered: \{decision}")
      (model, send_json(emit, event))
    }
    Msg::Log(message) => {
      add_log(model, message)
      (model, @cmd.none)
    }
    Msg::HealthLoaded(Ok(json)) => {
      model.gateway_known = true
      model.gateway_ok = true
      let version = jstr(json, "protocolVersion")
      if version != "" {
        model.protocol_version = version
      }
      // Older gateways omit the field; an empty or unknown value means the
      // pipeline is not advertised and the realtime selectors stay usable.
      model.voice_pipeline = jstr(json, "voicePipeline")
      model.voice_pipelines = jstrs(json, "voicePipelines")
      let capabilities = jstrs(json, "capabilities")
      model.model_select_supported = capabilities.contains(
        "realtime.model-select",
      )
      model.pipeline_select_supported = capabilities.contains(
        "realtime.pipeline-select",
      )
      model.segmented_select_supported = capabilities.contains(
        "realtime.segmented-select",
      )
      let pipeline_options = voice_pipeline_options(model)
      let keep_pipeline = model.voice_pipeline_touched &&
        model.voice_pipeline_selected != "" &&
        pipeline_options.contains(model.voice_pipeline_selected)
      if keep_pipeline {
        // Keep the user's explicit choice across health refreshes.
      } else if model.voice_pipeline != "" &&
        pipeline_options.contains(model.voice_pipeline) {
        model.voice_pipeline_selected = model.voice_pipeline
        model.voice_pipeline_touched = false
      } else if pipeline_options.length() > 0 {
        model.voice_pipeline_selected = pipeline_options[0]
        model.voice_pipeline_touched = false
      } else {
        model.voice_pipeline_selected = ""
        model.voice_pipeline_touched = false
      }
      model.client.voice_pipeline = model.voice_pipeline_selected
      model.realtime_models = jarr(json, "realtimeModels").map(fn(entry) {
        { id: jstr(entry, "id"), voices: jstrs(entry, "voices"), }
      })
      // `realtimeDefault` is the process default the session actually uses.
      // `realtimeModels[0]` is only the first option, never a default.
      let defaults = field(json, "realtimeDefault")
      model.realtime_default_model = match defaults {
        Some(value) => jstr(value, "model")
        None => ""
      }
      model.realtime_default_voice = match defaults {
        Some(value) => jstr(value, "voice")
        None => ""
      }
      let keep_selection = model.realtime_selection_touched &&
        model.realtime_model_selected != "" &&
        (
          model.realtime_model_available(model.realtime_model_selected) ||
          model.realtime_model_selected == model.realtime_default_model
        )
      if keep_selection {
        let voices = realtime_voices(model)
        if !voices.contains(model.realtime_voice_selected) {
          model.realtime_voice_selected = if voices.length() > 0 {
            voices[0]
          } else {
            ""
          }
        }
      } else if model.realtime_default_model != "" {
        model.realtime_model_selected = model.realtime_default_model
        let voices = realtime_voices(model)
        model.realtime_voice_selected = if model.realtime_default_voice != "" &&
          voices.contains(model.realtime_default_voice) {
          model.realtime_default_voice
        } else if voices.length() > 0 {
          voices[0]
        } else {
          ""
        }
        model.realtime_selection_touched = false
      } else if model.realtime_models.length() > 0 {
        model.realtime_model_selected = model.realtime_models[0].id
        let voices = realtime_voices(model)
        model.realtime_voice_selected = if voices.length() > 0 {
          voices[0]
        } else {
          ""
        }
        model.realtime_selection_touched = false
      } else {
        model.realtime_model_selected = ""
        model.realtime_voice_selected = ""
        model.realtime_selection_touched = false
      }
      model.client.realtime_model = model.realtime_model_selected
      model.client.realtime_voice = model.realtime_voice_selected
      model.acp_models = jstrs(json, "acpModels")
      // The deployment decides the default agent model; the page only shows it
      // and sends it back when the user changes it.
      let acp_model_default = jstr(json, "acpModelDefault")
      if model.acp_model_selected == "" && acp_model_default != "" {
        model.acp_model_selected = acp_model_default
        model.client.acp_model = acp_model_default
      }
      // Segmented suggestions and the process defaults the placeholders show.
      model.asr_models = jstrs(json, "asrModels")
      model.tts_models = jstrs(json, "ttsModels")
      model.tts_voices = jstrs(json, "ttsVoices")
      let segmented_defaults = field(json, "segmentedDefault")
      model.segmented_default_asr = match segmented_defaults {
        Some(value) => jstr(value, "asrModel")
        None => ""
      }
      model.segmented_default_tts = match segmented_defaults {
        Some(value) => jstr(value, "ttsModel")
        None => ""
      }
      model.segmented_default_voice = match segmented_defaults {
        Some(value) => jstr(value, "ttsVoice")
        None => ""
      }
      // Keep the defaults selectable in the suggestion lists even when the
      // catalog does not repeat them, so the datalist never hides the value
      // the session actually uses.
      if model.segmented_default_asr != "" &&
        !model.asr_models.contains(model.segmented_default_asr) {
        model.asr_models.push(model.segmented_default_asr)
      }
      if model.segmented_default_tts != "" &&
        !model.tts_models.contains(model.segmented_default_tts) {
        model.tts_models.push(model.segmented_default_tts)
      }
      if model.segmented_default_voice != "" &&
        !model.tts_voices.contains(model.segmented_default_voice) {
        model.tts_voices.push(model.segmented_default_voice)
      }
      (model, @cmd.none)
    }
    Msg::HealthLoaded(Err(error)) => {
      model.gateway_known = true
      if !model.socket_open {
        model.gateway_ok = false
      }
      add_log(model, "health unavailable: \{error}")
      (model, @cmd.none)
    }
    Msg::BackendsLoaded(Ok(json)) => {
      model.gateway_known = true
      model.gateway_ok = true
      model.backends = jarr(json, "backends").map(fn(entry) {
        {
          id: jstr(entry, "id"),
          label: jstr(entry, "label"),
          requires_workspace: jbool(entry, "requiresWorkspace"),
        }
      })
      model.backend_default = jstr(json, "default")
      model.agents = jarr(json, "agents").map(fn(entry) {
        { id: jstr(entry, "id"), label: jstr(entry, "label"), }
      })
      model.agent_default = jstr(json, "agentDefault")
      model.agent_select_supported = jhas(json, "agents")
      if model.agents.length() > 0 {
        model.agent_selected = model.agent_default
        let available = model.agents.any(fn(entry) {
          entry.id == model.agent_selected
        })
        if !available {
          model.agent_selected = model.agents[0].id
        }
      } else {
        model.agent_selected = ""
      }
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
      model.gateway_known = true
      if !model.socket_open {
        model.gateway_ok = false
      }
      model.backends = []
      model.agents = []
      model.agent_selected = ""
      model.agent_select_supported = false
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
      model.client.backend = value
      apply_settings(model)
      let label = match selected_backend(model) {
        Some(entry) => if entry.label == "" { entry.id } else { entry.label }
        None => value
      }
      add_log(model, "backend selected: \{label}")
      (model, @cmd.none)
    }
    Msg::AgentChanged(value) => {
      model.agent_selected = value
      model.client.agent = value
      add_log(model, "ACP agent selected: \{value}")
      (model, @cmd.none)
    }
    Msg::RealtimeModelChanged(value) => {
      select_realtime_model(model, value)
      add_log(model, "realtime model selected: \{value}")
      (model, @cmd.none)
    }
    Msg::RealtimeVoiceChanged(value) => {
      model.realtime_selection_touched = true
      model.realtime_voice_selected = value
      model.client.realtime_voice = value
      add_log(model, "realtime voice selected: \{value}")
      (model, @cmd.none)
    }
    Msg::VoicePipelineChanged(value) => {
      select_voice_pipeline(model, value)
      add_log(model, "voice pipeline selected: \{value}")
      (model, @cmd.none)
    }
    Msg::AcpModelChanged(value) => {
      model.acp_model_selected = value
      model.client.acp_model = value
      (model, @cmd.none)
    }
    Msg::AsrModelChanged(value) => {
      model.asr_model_selected = value
      model.client.asr_model = value
      (model, @cmd.none)
    }
    Msg::TtsModelChanged(value) => {
      model.tts_model_selected = value
      model.client.tts_model = value
      (model, @cmd.none)
    }
    Msg::TtsVoiceChanged(value) => {
      model.tts_voice_selected = value
      model.client.tts_voice = value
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
      model.client.workspace = ""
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
        model.picker_error = "目录条目过多，只显示前 1000 项。"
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
      model.client.workspace = model.picker_path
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
    Msg::TabChanged(value) => {
      model.tab = value
      if value == "chat" {
        (model, scroll_cmd(model))
      } else {
        (model, @cmd.none)
      }
    }
    Msg::SideChanged(value) => {
      model.side = value
      (model, @cmd.none)
    }
    Msg::SettingsSectionChanged(value) => {
      model.settings_section = value
      (model, @cmd.none)
    }
    Msg::ChatInput(value) => {
      model.input_text = value
      (model, @cmd.none)
    }
    Msg::ChatSend => {
      let text = model.input_text.trim().to_owned()
      guard model.running && model.socket_open && text != "" else {
        (model, @cmd.none)
      }
      model.input_text = ""
      model.chat_pinned = true
      (
        model,
        @cmd.batch([
          send_json(emit, @client.encode_text_input(text~)),
          scroll_cmd(model),
        ]),
      )
    }
    Msg::ChatScrolled => {
      model.chat_pinned = chat_pinned()
      (model, @cmd.none)
    }
    Msg::CopySession => {
      if model.session_id != "" {
        copy_text(model.session_id)
        add_log(model, "session id copied")
      }
      (model, @cmd.none)
    }
  }
}

///|
fn subscriptions(model : Model, emit : Emit[Msg]) -> @sub.Sub {
  if model.agent_active || model.permission_id != "" {
    @sub.every(200, emit(Msg::AgentTick))
  } else {
    @sub.none
  }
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
