///|
/// Configuration for one segmented voice session.
///
/// Everything a deployment may vary is injected: the framework never picks a
/// vendor or model here.
pub(all) struct SegmentedConfig {
  session_id : String
  /// System prompt placed before the conversation history.
  instructions : String
  /// Tools the text model may call; empty means a tool-less conversation.
  tools : Array[@ports.LlmTool]
  /// Optional model override; the adapter falls back to its configured one.
  model : String?
  /// BCP-47 language tag passed to output content when known.
  language : String?
}

///|
pub fn SegmentedConfig::new(
  session_id~ : String,
  instructions~ : String = "",
  tools~ : Array[@ports.LlmTool] = [],
  model~ : String? = None,
  language~ : String? = None,
) -> SegmentedConfig {
  { session_id, instructions, tools, model, language, }
}

///|
/// A voice session that composes three streaming stages into one
/// `RealtimeProvider`: ASR transcribes the user, the text model streams a
/// reply and tool calls, and TTS plus text output parts present the reply
/// through the presentation layer.
///
/// The object is created before the session runs; call `start(group)` once
/// inside the owning task group to launch the ASR, TTS and conversation pumps.
/// All shared state lives in `Ref`s and queues so gateway pumps may call
/// `send_audio`, `send_text`, `interrupt`, `inject_context` and `next_event`
/// from different tasks.
pub struct SegmentedProvider {
  session_id : String
  instructions : String
  tools : Array[@ports.LlmTool]
  model : String?
  language : String?
  asr : &@ports.AsrPort
  llm : &@ports.LlmPort
  tts : &@ports.TtsPort
  presenter : @presentation.OutputPresenter
  tts_part : @outputs.TtsOutputPart
  text_part : @outputs.StreamingTextOutputPart
  events : @aqueue.Queue[@ports.RealtimeEvent?]
  turn_requests : @aqueue.Queue[TurnRequest?]
  lock : @async.Mutex
  /// Conversation history in the vendor-neutral turn shape.
  turns : Ref[Array[@ports.LlmTurn]]
  /// Monotonic turn generation; interrupt and a new user turn advance it so
  /// late events of an old stream are discarded.
  generation : Ref[Int64]
  /// Recognition generation; a client interrupt advances it so an event
  /// already read from ASR before the interrupt is discarded.
  asr_epoch : Ref[Int64]
  active_stream : Ref[&@ports.LlmStreamPort?]
  current_stream_id : Ref[String]
  /// Tool call id -> name for building `ToolResult` turns.
  tool_call_names : Ref[Map[String, String]]
  /// Calls of the current assistant tool-call turn waiting for a result.
  pending_tool_calls : Ref[Map[String, String]]
  /// Monotonic reply counter used for turn and stream ids.
  turn_seq : Ref[Int64]
  started : Ref[Bool]
  closed : Ref[Bool]
  /// Cancellation handles for the three pumps started in `start`.
  asr_pump : Ref[@async.Task[Unit]?]
  tts_pump : Ref[@async.Task[Unit]?]
  conversation_pump : Ref[@async.Task[Unit]?]
}

///|
pub fn SegmentedProvider::new(
  asr : &@ports.AsrPort,
  llm : &@ports.LlmPort,
  tts : &@ports.TtsPort,
  config : SegmentedConfig,
) -> SegmentedProvider {
  let turns : Array[@ports.LlmTurn] = []
  if config.instructions != "" {
    turns.push(
      @ports.LlmTurn::Text(
        role=@ports.LlmRole::System,
        content=config.instructions,
      ),
    )
  }
  {
    session_id: config.session_id,
    instructions: config.instructions,
    tools: config.tools,
    model: config.model,
    language: config.language,
    asr,
    llm,
    tts,
    presenter: @presentation.OutputPresenter::new(config.session_id),
    tts_part: @outputs.TtsOutputPart::new(tts),
    text_part: @outputs.StreamingTextOutputPart::new(),
    events: @aqueue.Queue(kind=Unbounded),
    turn_requests: @aqueue.Queue(kind=Unbounded),
    lock: @async.Mutex(),
    turns: Ref(turns),
    generation: Ref(0L),
    asr_epoch: Ref(0L),
    active_stream: Ref(None),
    current_stream_id: Ref(""),
    tool_call_names: Ref(Map([])),
    pending_tool_calls: Ref(Map([])),
    turn_seq: Ref(0L),
    started: Ref(false),
    closed: Ref(false),
    asr_pump: Ref(None),
    tts_pump: Ref(None),
    conversation_pump: Ref(None),
  }
}

///|
/// Launch the pipeline pumps inside `group`. Idempotent.
///
/// The pump tasks are owned by the caller's task group and stop when the
/// provider is closed or the group ends.
pub fn SegmentedProvider::start(
  self : SegmentedProvider,
  group : @async.TaskGroup,
) -> Unit {
  if self.started.val {
    return
  }
  self.started.val = true
  self.asr_pump.val = Some(
    group.spawn(no_wait=true) <| () => { self.asr_loop() },
  )
  self.tts_pump.val = Some(
    group.spawn(no_wait=true) <| () => { self.tts_loop() },
  )
  self.conversation_pump.val = Some(
    group.spawn(no_wait=true) <| () => { self.conversation_loop() },
  )
}

///|
/// The output parts a reply fans out to: speech through TTS and cumulative
/// text/subtitles.
fn SegmentedProvider::parts(
  self : SegmentedProvider,
) -> Array[&@ports.OutputPort] {
  let tts_part = self.tts_part
  let text_part = self.text_part
  let parts : Array[&@ports.OutputPort] = [
    tts_part as &@ports.OutputPort,
    text_part as &@ports.OutputPort,
  ]
  parts
}

///|
/// Forward a northbound event to the provider consumer.
async fn SegmentedProvider::emit(
  self : SegmentedProvider,
  event : @protocol.ServerEvent,
) -> Unit {
  self.events.put(Some(@ports.RealtimeEvent::Forward(event~)))
}

///|
/// Map one failed output to the existing error event shape.
async fn SegmentedProvider::emit_output_failure(
  self : SegmentedProvider,
  stream_id : String,
  turn_id : String,
  code : String,
  message : String,
  retryable : Bool,
) -> Unit {
  let failed = @ports.OutputEvent::Failed(
    stream_id~,
    turn_id~,
    code~,
    message~,
    retryable~,
  )
  match @presentation.map_output_event(self.session_id, failed) {
    Some(event) => self.events.put(Some(@ports.RealtimeEvent::Forward(event~)))
    None => ()
  }
}

///|
/// Read one event from the provider. `None` means the session closed.
pub async fn SegmentedProvider::next_event(
  self : SegmentedProvider,
) -> @ports.RealtimeEvent? {
  if self.closed.val {
    return None
  }
  match self.events.get() {
    None => None
    Some(event) => if self.closed.val { None } else { Some(event) }
  }
}

///|
/// Append a base64 PCM chunk to the recognition stream.
pub async fn SegmentedProvider::send_audio(
  self : SegmentedProvider,
  data : String,
) -> Unit {
  if self.closed.val {
    return
  }
  self.asr.send_audio(data)
}

///|
/// Start a text user turn and ask the model for a reply.
pub async fn SegmentedProvider::send_text(
  self : SegmentedProvider,
  text : String,
) -> Unit {
  if self.closed.val || text == "" {
    return
  }
  self.lock.acquire()
  defer self.lock.release()
  if self.closed.val {
    return
  }
  if self.is_assistant_active_locked() {
    self.barge_in_locked("client_interrupt", false)
  }
  self.generation.val = self.generation.val + 1
  let gen = self.generation.val
  self.turns.val.push(
    @ports.LlmTurn::Text(role=@ports.LlmRole::User, content=text),
  )
  self.turn_requests.put(
    Some(TurnRequest::{
      generation: gen,
      content: None,
      survive_interrupt: false,
    }),
  )
}

///|
/// Inject a background task result and start a new spoken turn.
///
/// The message is queued behind any response already in flight so it never
/// races the assistant text being appended to history, and it survives an
/// interrupt of the voice stages.
pub async fn SegmentedProvider::send_background_result(
  self : SegmentedProvider,
  text : String,
) -> Unit {
  if self.closed.val || text == "" {
    return
  }
  self.lock.acquire()
  defer self.lock.release()
  if self.closed.val {
    return
  }
  let gen = self.generation.val
  self.turn_requests.put(
    Some(TurnRequest::{
      generation: gen,
      content: Some("[后台任务结果]\n" + text),
      survive_interrupt: true,
    }),
  )
}

///|
/// Append an internal note the model sees on its next turn, without speaking.
pub async fn SegmentedProvider::inject_context(
  self : SegmentedProvider,
  text : String,
) -> Unit {
  if self.closed.val || text == "" {
    return
  }
  self.lock.acquire()
  defer self.lock.release()
  if self.closed.val {
    return
  }
  self.turns.val.push(
    @ports.LlmTurn::Text(
      role=@ports.LlmRole::User,
      content="[内部提示]\n" + text,
    ),
  )
}

///|
/// Answer a tool call and continue the conversation when asked to.
pub async fn SegmentedProvider::send_tool_result(
  self : SegmentedProvider,
  call_id : String,
  output : String,
  continue_turn : Bool,
) -> Unit {
  if self.closed.val {
    return
  }
  self.lock.acquire()
  defer self.lock.release()
  if self.closed.val {
    return
  }
  let name = match self.tool_call_names.val.get(call_id) {
    Some(value) => value
    None => ""
  }
  // A result whose turn was already cancelled (an interrupt or a server VAD
  // barge-in cleared the pending set) is recorded for history but must not
  // start a reply: the user talked over that turn, and continuing it would
  // speak a stale confirmation. It also must never keep the pending set
  // non-empty, or every later tool call would stop continuing the turn.
  let was_pending = self.pending_tool_calls.val.contains(call_id)
  self.turns.val.push(
    @ports.LlmTurn::ToolResult(call_id~, name~, content=output),
  )
  if was_pending {
    self.pending_tool_calls.val.remove(call_id)
  }
  // With several calls in one assistant turn, wait until every call has a
  // result before asking the model to continue.
  if continue_turn && was_pending && self.pending_tool_calls.val.is_empty() {
    let gen = self.generation.val
    self.turn_requests.put(
      Some(TurnRequest::{
        generation: gen,
        content: None,
        survive_interrupt: false,
      }),
    )
  }
}

///|
/// Cancel the in-flight recognition, model request and playback.
///
/// The gateway confirms a client interrupt with `playback.clear`, exactly as
/// with the pass-through providers, so this method does not forward a second
/// `playback.clear`; it only cancels the three stages and their late events.
pub async fn SegmentedProvider::interrupt(self : SegmentedProvider) -> Unit {
  if self.closed.val {
    return
  }
  self.lock.acquire()
  defer self.lock.release()
  if self.closed.val {
    return
  }
  self.barge_in_locked("client_interrupt", false)
  self.asr_epoch.val = self.asr_epoch.val + 1
  self.asr.interrupt()
}

///|
/// Close every stage and release resources. Safe to call more than once.
pub async fn SegmentedProvider::close(self : SegmentedProvider) -> Unit {
  self.lock.acquire()
  defer self.lock.release()
  if self.closed.val {
    return
  }
  self.closed.val = true
  self.generation.val = self.generation.val + 1 // Cancel the pump tasks first and wait for them to unwind while the
  // upstream sockets are still open: a blocking receive can otherwise be
  // stranded when another task closes the socket underneath it.
  let pumps : Array[@async.Task[Unit]] = []
  match self.asr_pump.val {
    Some(task) => {
      pumps.push(task)
      self.asr_pump.val = None
    }
    None => ()
  }
  match self.tts_pump.val {
    Some(task) => {
      pumps.push(task)
      self.tts_pump.val = None
    }
    None => ()
  }
  match self.conversation_pump.val {
    Some(task) => {
      pumps.push(task)
      self.conversation_pump.val = None
    }
    None => ()
  }
  for task in pumps {
    task.cancel()
  }
  for task in pumps {
    task.wait() catch {
      _ => ()
    }
  }
  self.cancel_stream_locked()
  self.current_stream_id.val = ""
  let tts_part = self.tts_part
  let tts_port : &@ports.OutputPort = tts_part as &@ports.OutputPort
  tts_port.close()
  let text_part = self.text_part
  let text_port : &@ports.OutputPort = text_part as &@ports.OutputPort
  text_port.close()
  self.asr.close()
  // Wake a blocked consumer and the conversation loop.
  self.events.put(None)
  self.turn_requests.put(None)
}

///|
fn media_audio_sample_rate(format : @ports.MediaFormat?) -> Int32 {
  match format {
    Some(@ports.MediaFormat::Audio(audio)) => audio.sample_rate
    _ => 0
  }
}

///|
/// Sample rate the ASR stage expects for client audio, from its capability.
pub fn SegmentedProvider::input_sample_rate(self : SegmentedProvider) -> Int32 {
  media_audio_sample_rate(self.asr.capability().input_format)
}

///|
/// Sample rate the TTS stage produces for playback, from its capability.
pub fn SegmentedProvider::output_sample_rate(self : SegmentedProvider) -> Int32 {
  media_audio_sample_rate(self.tts.capability().output_format)
}

///|
/// Compose the duplex capability from the stages that make up this session.
///
/// Input-side fields come from ASR, output media from TTS, and the text/subtitle
/// part contributes subtitle and renderability support. Tool support reflects
/// whether the caller gave the model any tools.
pub fn SegmentedProvider::capability(
  self : SegmentedProvider,
) -> @ports.Capability {
  let asr_cap = self.asr.capability()
  let tts_cap = self.tts.capability()
  let text_cap = @outputs.text_output_capability()
  {
    direction: @ports.Direction::Duplex,
    modality: @ports.Modality::Voice,
    streaming: {
      enabled: asr_cap.streaming.enabled && tts_cap.streaming.enabled,
      incremental: asr_cap.streaming.incremental &&
      tts_cap.streaming.incremental,
    },
    tools: !self.tools.is_empty(),
    interruptible: asr_cap.interruptible && tts_cap.interruptible,
    input_format: asr_cap.input_format,
    output_format: tts_cap.output_format,
    interim_results: asr_cap.interim_results,
    vad_owner: asr_cap.vad_owner,
    vad_preset: asr_cap.vad_preset,
    timestamps: asr_cap.timestamps,
    cumulative_replace: tts_cap.cumulative_replace,
    supports_subtitles: text_cap.supports_subtitles,
    output_shape: tts_cap.output_shape,
    supports_annotations: tts_cap.supports_annotations &&
    text_cap.supports_annotations,
    renderable: text_cap.renderable,
  }
}

///|
fn output_event_stream_id(event : @ports.OutputEvent) -> String {
  match event {
    @ports.OutputEvent::Delta(stream_id~, ..) => stream_id
    @ports.OutputEvent::Done(stream_id~, ..) => stream_id
    @ports.OutputEvent::Cancelled(stream_id~, ..) => stream_id
    @ports.OutputEvent::Failed(stream_id~, ..) => stream_id
  }
}

///|
/// Read ASR events and turn user speech into transcript events and turns.
async fn SegmentedProvider::asr_loop(self : SegmentedProvider) -> Unit {
  for ;; {
    if self.closed.val {
      break
    }
    let epoch = self.asr_epoch.val
    match self.asr.next_event() {
      None => break
      Some(event) => {
        self.lock.acquire()
        if !self.closed.val && self.asr_epoch.val == epoch {
          self.handle_asr_event_locked(event)
        }
        self.lock.release()
      }
    }
  }
}

///|
/// Read TTS output events and route them through the presenter. Reading the
/// blocking port happens outside the lock; routing happens inside it.
async fn SegmentedProvider::tts_loop(self : SegmentedProvider) -> Unit {
  let tts_part = self.tts_part
  let port : &@ports.OutputPort = tts_part as &@ports.OutputPort
  for ;; {
    if self.closed.val {
      break
    }
    match port.next_event() {
      None => break
      Some(event) => {
        self.lock.acquire()
        if !self.closed.val {
          let stream_id = output_event_stream_id(event)
          if stream_id != self.current_stream_id.val {
            // Late audio from a stream that was interrupted or superseded.
            ()
          } else {
            for mapped in self.presenter.route_event(event) {
              self.emit(mapped)
            }
          }
        }
        self.lock.release()
      }
    }
  }
}

///|
/// Handle one ASR event while the provider lock is held.
async fn SegmentedProvider::handle_asr_event_locked(
  self : SegmentedProvider,
  event : @ports.AsrEvent,
) -> Unit {
  match event {
    @ports.AsrEvent::SpeechStarted =>
      // Server VAD detected the user speaking. If a reply is streaming or
      // playing, barge in: cancel the model request and clear playback.
      if self.is_assistant_active_locked() {
        self.barge_in_locked("user_interruption", true)
      }
    @ports.AsrEvent::Transcript(transcript) =>
      if transcript.is_final {
        if self.is_assistant_active_locked() {
          self.barge_in_locked("user_interruption", true)
        }
        if transcript.text != "" {
          self.generation.val = self.generation.val + 1
          let gen = self.generation.val
          self.turns.val.push(
            @ports.LlmTurn::Text(
              role=@ports.LlmRole::User,
              content=transcript.text,
            ),
          )
          self.emit(
            @protocol.ServerEvent::TranscriptFinal(
              session_id=self.session_id,
              role="user",
              text=transcript.text,
            ),
          )
          self.turn_requests.put(
            Some(TurnRequest::{
              generation: gen,
              content: None,
              survive_interrupt: false,
            }),
          )
        }
      } else {
        if self.is_assistant_active_locked() {
          self.barge_in_locked("user_interruption", true)
        }
        if transcript.text != "" {
          self.emit(
            @protocol.ServerEvent::TranscriptPartial(
              session_id=self.session_id,
              role="user",
              text=transcript.text,
            ),
          )
        }
      }
    @ports.AsrEvent::Failed(code~, message~, retryable~) =>
      self.emit_output_failure("", "", code, message, retryable)
  }
}

///|
/// Whether a reply is streaming, speaking or still has committed TTS work.
fn SegmentedProvider::is_assistant_active_locked(
  self : SegmentedProvider,
) -> Bool {
  self.active_stream.val is Some(_) ||
  self.tts_part.pending() > 0 ||
  self.presenter.active_stream() is Some(_)
}

///|
/// Cancel the in-flight model stream. Must hold the provider lock.
async fn SegmentedProvider::cancel_stream_locked(
  self : SegmentedProvider,
) -> Unit {
  match self.active_stream.val {
    Some(stream) => {
      self.active_stream.val = None
      stream.cancel()
      stream.close()
    }
    None => ()
  }
}

///|
/// Cancel the in-flight model stream and clear output parts, advancing the
/// generation so late events are dropped. Must hold the provider lock.
///
/// `emit_clear` forwards the presenter's `playback.clear` (used for a server
/// VAD user interruption); a client interrupt leaves that confirmation to the
/// gateway.
async fn SegmentedProvider::barge_in_locked(
  self : SegmentedProvider,
  reason : String,
  emit_clear : Bool,
) -> Unit {
  self.generation.val = self.generation.val + 1
  self.cancel_stream_locked()
  // Drop output events of the cancelled reply that the consumer has not read
  // yet; only the new confirmation (when emitted) and later events follow.
  //
  // A queued `ToolCall` is not stale output: the session must still answer it,
  // or the accepted task never starts and the gateway's history diverges from
  // the model's. Keep those in order ahead of the new confirmation.
  let kept : Array[@ports.RealtimeEvent] = []
  for ;; {
    let item = self.events.try_get() catch { _ => break }
    match item {
      Some(Some(event)) =>
        match event {
          @ports.RealtimeEvent::ToolCall(..) => kept.push(event)
          _ => ()
        }
      Some(None) => ()
      None => break
    }
  }
  // Calls of the cancelled turn will never be continued by the model: the
  // interrupt ended that turn. A late result is still recorded, but the empty
  // set is what keeps a later call able to continue its own turn.
  self.pending_tool_calls.val = Map([])
  self.tool_call_names.val = Map([])
  for event in kept {
    self.events.put(Some(event))
  }
  let clears = self.presenter.interrupt(self.parts(), reason)
  self.current_stream_id.val = ""
  if emit_clear {
    for event in clears {
      self.emit(event)
    }
  }
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn send_audio(
  self,
  data,
) {
  self.send_audio(data)
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn send_text(
  self,
  text,
) {
  self.send_text(text)
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn interrupt(self) {
  self.interrupt()
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn start(
  self,
  group,
) {
  self.start(group)
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn close(self) {
  self.close()
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn next_event(self) {
  self.next_event()
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn send_tool_result(
  self,
  call_id,
  output,
  continue_turn,
) {
  self.send_tool_result(call_id, output, continue_turn)
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn send_background_result(
  self,
  text,
) {
  self.send_background_result(text)
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn inject_context(
  self,
  text,
) {
  self.inject_context(text)
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn input_sample_rate(
  self,
) {
  self.input_sample_rate()
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn output_sample_rate(
  self,
) {
  self.output_sample_rate()
}

///|
pub impl @ports.RealtimeProvider for SegmentedProvider with fn capability(self) {
  self.capability()
}
