///|
/// A live DashScope Realtime session.
///
/// Owns exactly one upstream WebSocket. Each instance is owned by one client
/// session and must be closed when the client disconnects.
pub struct DashScopeSession {
  ws : @websocket.Conn
  session_id : String
  /// Model ID this session was opened for. Tool support and turn detection
  /// differ per model, so the capability declaration resolves this profile.
  priv model : String
  input_rate : Int32
  output_rate : Int32
  mut closed : Bool
  /// True between `response.created` and `response.done`. Cancelling when no
  /// response is active makes DashScope answer with
  /// `Conversation has no active response.`, which would surface to the client
  /// as a spurious provider error.
  mut response_active : Bool
  /// Cumulative user transcript for the current speech item.
  mut user_partial : String
  /// Cumulative assistant transcript for the current response.
  mut assistant_partial : String
  /// Keeps the assistant transcript to one channel per response and one final
  /// per response id. The upstream can send the same answer as both
  /// `response.audio_transcript.*` and `response.text.*`.
  priv transcript_guard : AssistantTranscriptGuard
  /// Serializes frame writes. Client audio, tool receipts, and background
  /// results are sent from different tasks of one session.
  send_lock : @async.Mutex
}

///|
/// Deduplicates the assistant transcript across the two upstream channels.
///
/// The first channel that streams non-empty partials owns the response; the
/// other channel's partials are ignored. A final is emitted at most once per
/// `response_id`. When the provider omits `response_id`, a second identical
/// final in the same response generation is treated as a duplicate; generation
/// 0 (no `response.created` ever seen) falls back to a short time window. A
/// final that arrives after `PlaybackClear` is dropped until the next response
/// starts.
///
/// A channel lock is not exclusive for finals: an empty audio final (or no
/// audio final at all) must not swallow the only answer the text channel
/// supplies.
priv struct AssistantTranscriptGuard {
  mut channel : String
  mut final_response : String
  mut interrupted : Bool
  /// Monotonic response generation, bumped by `on_response_started`.
  ///
  /// Id-less deduplication is scoped to one generation: two independent
  /// responses may legitimately say the same short answer ("好的"), and only a
  /// double `done` inside one response is a duplicate. Generation 0 means the
  /// provider never announced a response, so the time window is the only
  /// available boundary.
  mut generation : Int32
  /// Generation of the last emitted final.
  mut last_final_generation : Int32
  /// Text of the last emitted final, for deduplication when no response id is
  /// available.
  mut last_final_text : String
  mut last_final_at : Int64
}

///|
/// How close two id-less finals must be to count as the same answer.
let transcript_dedupe_window_ms : Int64 = 1500

///|
fn AssistantTranscriptGuard::new() -> AssistantTranscriptGuard {
  {
    channel: "",
    final_response: "",
    interrupted: false,
    generation: 0,
    last_final_generation: 0,
    last_final_text: "",
    last_final_at: 0L,
  }
}

///|
fn AssistantTranscriptGuard::on_response_started(
  self : AssistantTranscriptGuard,
) -> Unit {
  self.generation = self.generation + 1
  self.channel = ""
  self.interrupted = false
}

///|
fn AssistantTranscriptGuard::on_interrupt(
  self : AssistantTranscriptGuard,
) -> Unit {
  self.interrupted = true
  self.channel = ""
}

///|
/// Whether a partial from `channel` belongs to the response already streaming.
///
/// An empty fragment never establishes ownership: the upstream can send an
/// empty `response.audio_transcript.delta` before the text channel produces
/// the actual answer, and locking on that frame would drop the only final.
fn AssistantTranscriptGuard::accept_partial(
  self : AssistantTranscriptGuard,
  channel : String,
  text : String,
) -> Bool {
  if self.interrupted {
    return false
  }
  if channel == "" || text == "" {
    return true
  }
  if self.channel == "" {
    self.channel = channel
    return true
  }
  self.channel == channel
}

///|
/// Whether this final is the one to emit. Empty text never counts, so an empty
/// audio transcript leaves room for the text channel to supply the answer.
///
/// The channel lock only suppresses duplicate partials. It does not suppress a
/// final: when the owning channel never delivers a (non-empty) final, the other
/// channel must be able to supply the one answer the client will ever get.
fn AssistantTranscriptGuard::accept_final(
  self : AssistantTranscriptGuard,
  response_id : String,
  channel : String,
  text : String,
) -> Bool {
  if self.interrupted {
    return false
  }
  if text == "" {
    // An empty transcript is not the answer; release the channel so the other
    // one can supply it.
    if channel == self.channel {
      self.channel = ""
    }
    return false
  }
  if response_id != "" && response_id == self.final_response {
    return false
  }
  let now = @async.now()
  if response_id == "" {
    if self.generation > 0 {
      // Same generation and same text: the provider sent two `done` frames
      // for one response. A new response bumps the generation, so an identical
      // answer from an independent turn is kept.
      if self.generation == self.last_final_generation &&
        text == self.last_final_text {
        return false
      }
    } else if text == self.last_final_text &&
      now - self.last_final_at <= transcript_dedupe_window_ms {
      // No response boundary was ever announced, so fall back to the window.
      return false
    }
  }
  if response_id != "" {
    self.final_response = response_id
  }
  self.last_final_generation = self.generation
  self.last_final_text = text
  self.last_final_at = now
  self.channel = ""
  true
}

///|
/// How long a background result waits for the current response to finish
/// before sending anyway. A response that never ends must not strand the
/// result forever.
let background_result_wait_ms : Int32 = 20000

///|
/// Response instructions for a background result. Mirrors the reference
/// project's `resultResponseInstructions`: the item is material, not a new
/// user request, and the model must not start another tool loop.
let background_result_instructions : String = "这是先前提交工作的最终结果，不是用户的新请求。把结果当作事实材料，结合当前对话自然回应；开头直接说实际结果、关键发现、阻塞或必要问题，不用“好的、收到、任务完成了”等空泛承接语。屏幕上已经展示详细结果时，只说重点和查看方向，不要逐字朗读。不要朗读协议前缀、字段、执行 ID、路径、URL 或不适合口语的长内容。不要调用工具，不要添加结果中没有的事实，也不要把未完成说成完成。"

///|
/// Merge a provider transcript fragment into the running partial for a role.
///
/// The wire is inconsistent: DashScope sends user input as cumulative
/// `text` + `stash`, while assistant output arrives as incremental deltas.
/// Clients get one cumulative value per segment so they can replace the line
/// instead of appending, which is the only behaviour that works for both.
pub fn merge_partial(
  role : String,
  current : String,
  incoming : String,
) -> String {
  if role == "user" {
    incoming
  } else {
    current + incoming
  }
}

///|
/// Map a normalized provider event to the northbound event.
///
/// `TurnComplete` has no northbound representation: the client learns a turn
/// ended by the absence of further `audio.delta` events.
pub fn to_server_event(
  session_id : String,
  event : ProviderEvent,
) -> @protocol.ServerEvent? {
  match event {
    ResponseStarted => None
    AudioDelta(delta~, sample_rate~) =>
      Some(
        @protocol.ServerEvent::AudioDelta(
          session_id~,
          data=delta,
          format="pcm16",
          sample_rate~,
          channels=1,
        ),
      )
    TranscriptPartial(role~, text~) =>
      Some(@protocol.ServerEvent::TranscriptPartial(session_id~, role~, text~))
    TranscriptFinal(role~, text~) =>
      Some(@protocol.ServerEvent::TranscriptFinal(session_id~, role~, text~))
    Interrupted =>
      Some(
        @protocol.ServerEvent::PlaybackClear(
          session_id~,
          reason="user_interruption",
        ),
      )
    TurnComplete => None
    // Tool calls are routed by the gateway when a backend is configured; this
    // fallback drops them rather than leaking them to clients as unknown events.
    FunctionCall(..) => None
    Error(code~, message~, retryable~) =>
      Some(@protocol.ServerEvent::Error(code~, message~, retryable~))
  }
}

///|
/// Send a text frame, converting transport failures into `ProviderError`.
async fn send_frame(
  ws : @websocket.Conn,
  frame : String,
) -> Unit raise ProviderError {
  ws.send_text(frame) catch {
    error => raise ConnectFailed(error.to_string())
  }
}

///|
/// Serialize one frame write for this session.
///
/// WebSocket frames are atomic, but unrelated tasks must not interleave a
/// multi-frame sequence such as `conversation.item.create` + `response.create`.
async fn DashScopeSession::write(
  self : DashScopeSession,
  frame : String,
) -> Unit raise ProviderError {
  self.send_lock.acquire()
  defer self.send_lock.release()
  send_frame(self.ws, frame)
}

///|
/// Read one raw frame and normalize it. Returns `None` when the socket closed
/// or the frame carried no northbound event.
async fn DashScopeSession::recv_event(
  self : DashScopeSession,
  timeout_ms : Int32,
) -> @ports.RealtimeEvent? raise ProviderError {
  let raw = try
    @async.with_timeout_opt(timeout_ms) <| () => {
      self.ws.recv().text.read_all()
    }
  catch {
    error => raise ConnectFailed(error.to_string())
  }
  match raw {
    None => None
    Some(text) => {
      let (event, response_id, channel) = normalize_incoming_meta(text)
      match event {
        Some(provider_event) =>
          match provider_event {
            ResponseStarted => {
              self.response_active = true
              self.assistant_partial = ""
              self.transcript_guard.on_response_started()
              None
            }
            TurnComplete => {
              self.response_active = false
              None
            }
            TranscriptPartial(role~, text~) =>
              if role == "assistant" &&
                !self.transcript_guard.accept_partial(channel, text) {
                None
              } else {
                let current = if role == "user" {
                  self.user_partial
                } else {
                  self.assistant_partial
                }
                let merged = merge_partial(role, current, text)
                if role == "user" {
                  self.user_partial = merged
                } else {
                  self.assistant_partial = merged
                }
                if merged == "" {
                  None
                } else {
                  Some(
                    @ports.RealtimeEvent::Forward(
                      event=@protocol.ServerEvent::TranscriptPartial(
                        session_id=self.session_id,
                        role~,
                        text=merged,
                      ),
                    ),
                  )
                }
              }
            TranscriptFinal(role~, text~) => {
              // The done frame normally repeats the whole segment; fall back to
              // what was streamed when it does not.
              let merged = if text != "" {
                text
              } else if role == "user" {
                self.user_partial
              } else {
                self.assistant_partial
              }
              if role == "assistant" &&
                !self.transcript_guard.accept_final(
                  response_id, channel, merged,
                ) {
                None
              } else {
                if role == "user" {
                  self.user_partial = ""
                } else {
                  self.assistant_partial = ""
                }
                Some(
                  @ports.RealtimeEvent::Forward(
                    event=@protocol.ServerEvent::TranscriptFinal(
                      session_id=self.session_id,
                      role~,
                      text=merged,
                    ),
                  ),
                )
              }
            }
            Interrupted => {
              self.user_partial = ""
              self.assistant_partial = ""
              self.transcript_guard.on_interrupt()
              Some(
                @ports.RealtimeEvent::Forward(
                  event=@protocol.ServerEvent::PlaybackClear(
                    session_id=self.session_id,
                    reason="user_interruption",
                  ),
                ),
              )
            }
            FunctionCall(call_id~, name~, arguments~) => {
              // The response that carried the call is over: `response.done` is
              // queued behind this frame but the gateway will not read it until
              // after the tool finishes. Treating the response as still active
              // makes an interrupt send `response.cancel`, which DashScope
              // rejects with "Conversation has no active response.".
              self.response_active = false
              Some(@ports.RealtimeEvent::ToolCall(call_id~, name~, arguments~))
            }
            _ =>
              match to_server_event(self.session_id, provider_event) {
                Some(server_event) =>
                  Some(@ports.RealtimeEvent::Forward(event=server_event))
                None => None
              }
          }
        None => None
      }
    }
  }
}

///|
/// Connect, configure the session, and wait until the provider accepts it.
///
/// Fails with `ConnectFailed` when the socket or TLS handshake fails, and with
/// `SessionRejected` when the provider answers `session.update` with an error.
pub async fn DashScopeSession::open(
  config : ProviderConfig,
  session_id : String,
  instructions : String,
  tools? : @json.Json,
) -> DashScopeSession raise ProviderError {
  let provider = DashScopeProvider::new(config)
  let model = config.model
  let headers : Map[@http.CaseInsensitiveString, String] = Map([
    (@http.CaseInsensitiveString("Authorization"), provider.auth_header()),
  ])
  let ws = @websocket.connect(provider.connect_url(), headers~) catch {
    error => raise ConnectFailed(error.to_string())
  }
  // Every failure from here on must drop the socket before propagating.
  errdefer ws.close()
  let session : DashScopeSession = {
    ws,
    session_id,
    model,
    input_rate: provider.input_sample_rate(),
    output_rate: provider.output_sample_rate(),
    closed: false,
    response_active: false,
    user_partial: "",
    assistant_partial: "",
    transcript_guard: AssistantTranscriptGuard::new(),
    send_lock: @async.Mutex(),
  }
  // The provider sends `session.created` before it accepts any command.
  let _ = session.recv_event(10000)
  let session_update = match tools {
    Some(tool_list) => provider.session_update(instructions, tools=tool_list)
    None => provider.session_update(instructions)
  }
  send_frame(ws, session_update.stringify())
  // `session.updated` is not a northbound event, so acceptance is "the next
  // frame is not an error". A rejected `session.update` always answers with
  // `error` first.
  let first = session.recv_event(10000)
  match first {
    Some(
      @ports.RealtimeEvent::Forward(
        event=@protocol.ServerEvent::Error(code~, message~, ..),
      ),
    ) => raise SessionRejected(code.to_code() + ": " + message)
    _ => ()
  }
  session
}

///|
pub async fn DashScopeSession::send_audio(
  self : DashScopeSession,
  data : String,
) -> Unit raise ProviderError {
  self.write(encode_audio_append(data).stringify())
}

///|
pub async fn DashScopeSession::send_text(
  self : DashScopeSession,
  text : String,
) -> Unit raise ProviderError {
  self.write(encode_text_message(text).stringify())
  self.write(encode_response_create().stringify())
  self.response_active = true
}

///|
/// Inject a background result as a user-role note and start a new response.
///
/// The result may arrive while the acceptance reply is still streaming, so
/// wait for the current response to finish first. The response explicitly
/// disables tools: the model should narrate the result, not delegate again.
pub async fn DashScopeSession::send_background_result(
  self : DashScopeSession,
  text : String,
) -> Unit raise ProviderError {
  let mut waited : Int32 = 0
  while self.response_active && waited < background_result_wait_ms {
    @async.sleep(100)
    waited = waited + 100
  }
  self.write(encode_text_message("[后台任务结果]\n" + text).stringify())
  self.write(
    encode_response_create_with_instructions(background_result_instructions).stringify(),
  )
  self.response_active = true
}

///|
/// How long a context injection waits for the current response to finish before
/// sending anyway. The acceptance receipt is often still streaming when a plan
/// becomes ready; creating an item during an active response is rejected by the
/// provider.
let context_inject_wait_ms : Int32 = 20000

///|
/// Append an internal note without starting a response.
///
/// `conversation.item.create` only adds the item to the conversation; omitting
/// `response.create` is what keeps the model from speaking it now. The note is
/// available on the next turn, which is exactly what a plan outline needs.
///
/// The note waits for the active response to finish, like
/// `send_background_result`, because the provider rejects new items while a
/// response is streaming. The wait happens in the announcer task, never in the
/// read loop.
pub async fn DashScopeSession::inject_context(
  self : DashScopeSession,
  text : String,
) -> Unit raise ProviderError {
  let mut waited : Int32 = 0
  while self.response_active && waited < context_inject_wait_ms {
    @async.sleep(100)
    waited = waited + 100
  }
  if self.response_active {
    println(
      "[realtime] inject_context: response still active after " +
      context_inject_wait_ms.to_string() +
      "ms; injecting anyway, the provider may reject it",
    )
  }
  self.write(encode_text_message("[内部提示]\n" + text).stringify())
}

///|
/// Cancel the in-flight response, if there is one.
///
/// Sending `response.cancel` while idle makes DashScope answer with
/// `Conversation has no active response.`, so the adapter tracks response
/// state instead of cancelling blindly. `input_audio_buffer.clear` is not sent
/// either: with server-side VAD the input buffer is already committed, and
/// clearing it would discard audio the user is still speaking.
pub async fn DashScopeSession::interrupt(
  self : DashScopeSession,
) -> Unit raise ProviderError {
  // A client interrupt cancels the response being spoken exactly like an
  // upstream VAD interruption: mark the guard so a late final from that
  // response is dropped, and clear the partial it would otherwise fall back to.
  // The next `response.created` resets the guard.
  self.transcript_guard.on_interrupt()
  self.assistant_partial = ""
  if self.response_active {
    self.response_active = false
    self.write(encode_response_cancel().stringify())
  }
}

///|
pub async fn DashScopeSession::close(self : DashScopeSession) -> Unit {
  if !self.closed {
    self.closed = true
    self.ws.send_close()
    self.ws.close()
  }
}

///|
/// Block until the next upstream item. `None` means the upstream closed.
pub async fn DashScopeSession::next_event(
  self : DashScopeSession,
) -> @ports.RealtimeEvent? {
  for _ in 0..<1000 {
    let event = self.recv_event(60000) catch {
      error =>
        return Some(
          @ports.RealtimeEvent::Forward(
            event=@protocol.ServerEvent::Error(
              code=@protocol.ErrorCode::ProviderUnavailable,
              message=error.to_string(),
              retryable=true,
            ),
          ),
        )
    }
    match event {
      Some(item) => return Some(item)
      None => ()
    }
  }
  None
}

///|
/// Answer a tool call and let the model continue the turn.
pub async fn DashScopeSession::send_tool_result(
  self : DashScopeSession,
  call_id : String,
  output : String,
  continue_turn : Bool,
) -> Unit raise ProviderError {
  self.write(encode_function_output(call_id, output).stringify())
  if continue_turn {
    self.write(encode_response_create().stringify())
    self.response_active = true
  }
}

///|
pub fn DashScopeSession::input_sample_rate(self : DashScopeSession) -> Int32 {
  self.input_rate
}

///|
pub fn DashScopeSession::output_sample_rate(self : DashScopeSession) -> Int32 {
  self.output_rate
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn send_audio(
  self,
  data,
) {
  self.send_audio(data) catch {
    _ => ()
  }
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn send_text(
  self,
  text,
) {
  self.send_text(text) catch {
    _ => ()
  }
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn interrupt(self) {
  self.interrupt() catch {
    _ => ()
  }
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn close(self) {
  self.close()
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn next_event(self) {
  self.next_event()
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn send_tool_result(
  self,
  call_id,
  output,
  continue_turn,
) {
  self.send_tool_result(call_id, output, continue_turn) catch {
    _ => ()
  }
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn send_background_result(
  self,
  text,
) {
  self.send_background_result(text) catch {
    _ => ()
  }
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn inject_context(
  self,
  text,
) {
  self.inject_context(text) catch {
    error => println("[realtime] inject_context failed: " + error.to_string())
  }
}

///|
/// What this session's model can do.
pub fn DashScopeSession::capability(
  self : DashScopeSession,
) -> @ports.Capability {
  dashscope_model_capability(self.model)
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn input_sample_rate(
  self,
) {
  self.input_sample_rate()
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn output_sample_rate(
  self,
) {
  self.output_sample_rate()
}

///|
pub impl @ports.RealtimeProvider for DashScopeSession with fn capability(self) {
  self.capability()
}
