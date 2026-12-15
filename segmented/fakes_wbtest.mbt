///|
/// A scripted ASR double. `send_audio` records audio and releases the
/// configured transcript script; `next_event` follows the port contract for
/// interrupt (late results of the cancelled utterance are dropped).
struct FakeAsr {
  events : @aqueue.Queue[@ports.AsrEvent?]
  on_audio : Ref[Array[@ports.AsrEvent]]
  sent_audio : Ref[Array[String]]
  interrupts : Ref[Int32]
  closes : Ref[Int32]
  closed : Ref[Bool]
  utterance_active : Ref[Bool]
  dropping : Ref[Bool]
  /// When false, `close` leaves `next_event` blocked to mimic a real socket
  /// whose pending read is not woken by the close path.
  wake_on_close : Bool
  capability_value : Ref[@ports.Capability]
}

///|
fn test_asr_capability(
  sample_rate~ : Int32 = 16000,
  vad_preset~ : String = "server_vad",
) -> @ports.Capability {
  {
    direction: @ports.Direction::Input,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
    interruptible: true,
    input_format: Some(
      @ports.MediaFormat::Audio({
        sample_rate,
        channels: 1,
        encoding: "pcm16",
        chunk_duration_ms: None,
      }),
    ),
    output_format: None,
    interim_results: true,
    vad_owner: @ports.VadOwner::Server,
    vad_preset: Some(vad_preset),
    timestamps: @ports.TimestampGranularity::NoTimestamps,
    cumulative_replace: false,
    supports_subtitles: false,
    output_shape: @ports.OutputShape::FreeText,
    supports_annotations: false,
    renderable: false,
  }
}

///|
fn FakeAsr::new(
  capability~ : @ports.Capability = test_asr_capability(),
  wake_on_close~ : Bool = true,
) -> FakeAsr {
  {
    events: @aqueue.Queue(kind=Unbounded),
    on_audio: Ref([]),
    sent_audio: Ref([]),
    interrupts: Ref(0),
    closes: Ref(0),
    closed: Ref(false),
    utterance_active: Ref(false),
    dropping: Ref(false),
    wake_on_close,
    capability_value: Ref(capability),
  }
}

///|
fn FakeAsr::script_audio(
  self : FakeAsr,
  events : Array[@ports.AsrEvent],
) -> Unit {
  self.on_audio.val = events
}

///|
async fn FakeAsr::push(self : FakeAsr, event : @ports.AsrEvent) -> Unit {
  self.events.put(Some(event))
}

///|
fn test_tts_format(sample_rate~ : Int32 = 24000) -> @ports.AudioFormat {
  { sample_rate, channels: 1, encoding: "pcm16", chunk_duration_ms: None, }
}

///|
fn test_tts_capability(sample_rate~ : Int32 = 24000) -> @ports.Capability {
  {
    direction: @ports.Direction::Output,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
    interruptible: true,
    input_format: None,
    output_format: Some(
      @ports.MediaFormat::Audio(test_tts_format(sample_rate~)),
    ),
    interim_results: false,
    vad_owner: @ports.VadOwner::NoVad,
    vad_preset: None,
    timestamps: @ports.TimestampGranularity::NoTimestamps,
    cumulative_replace: false,
    supports_subtitles: false,
    output_shape: @ports.OutputShape::FreeText,
    supports_annotations: false,
    renderable: false,
  }
}

///|
pub impl @ports.AsrPort for FakeAsr with fn send_audio(self, data) {
  self.sent_audio.val.push(data)
  if !self.on_audio.val.is_empty() {
    let script = self.on_audio.val
    self.on_audio.val = []
    for event in script {
      self.events.put(Some(event))
    }
  }
}

///|
pub impl @ports.AsrPort for FakeAsr with fn interrupt(self) {
  self.interrupts.val = self.interrupts.val + 1
  if self.utterance_active.val {
    self.dropping.val = true
    self.utterance_active.val = false
  }
}

///|
pub impl @ports.AsrPort for FakeAsr with fn close(self) {
  if self.closed.val {
    return
  }
  self.closed.val = true
  self.closes.val = self.closes.val + 1
  if self.wake_on_close {
    self.events.put(None)
  }
}

///|
pub impl @ports.AsrPort for FakeAsr with fn next_event(self) {
  for ;; {
    match self.events.get() {
      None => return None
      Some(event) =>
        match event {
          @ports.AsrEvent::Transcript(transcript) =>
            if self.dropping.val {
              if transcript.is_final {
                self.dropping.val = false
                self.utterance_active.val = false
              }
              continue
            } else {
              self.utterance_active.val = !transcript.is_final
              return Some(event)
            }
          @ports.AsrEvent::SpeechStarted => {
            self.utterance_active.val = true
            return Some(event)
          }
          @ports.AsrEvent::Failed(..) => return Some(event)
        }
    }
  }
  None
}

///|
pub impl @ports.AsrPort for FakeAsr with fn capability(self) {
  self.capability_value.val
}

///|
/// A scripted TTS double. By default each `send_text` queues one audio chunk
/// and each `commit` queues `Completed`; tests that need to hold or interrupt
/// playback can turn auto events off and push `TtsEvent`s directly.
struct FakeTts {
  events : @aqueue.Queue[@ports.TtsEvent?]
  sent : Ref[Array[String]]
  commits : Ref[Int32]
  interrupts : Ref[Int32]
  closes : Ref[Int32]
  closed : Ref[Bool]
  auto_events : Ref[Bool]
  format : Ref[@ports.AudioFormat]
  wake_on_close : Bool
  capability_value : Ref[@ports.Capability]
}

///|
fn FakeTts::new(
  capability~ : @ports.Capability = test_tts_capability(),
  format~ : @ports.AudioFormat = test_tts_format(),
  auto_events~ : Bool = true,
  wake_on_close~ : Bool = true,
) -> FakeTts {
  {
    events: @aqueue.Queue(kind=Unbounded),
    sent: Ref([]),
    commits: Ref(0),
    interrupts: Ref(0),
    closes: Ref(0),
    closed: Ref(false),
    auto_events: Ref(auto_events),
    format: Ref(format),
    wake_on_close,
    capability_value: Ref(capability),
  }
}

///|
async fn FakeTts::emit(self : FakeTts, event : @ports.TtsEvent) -> Unit {
  self.events.put(Some(event))
}

///|
pub impl @ports.TtsPort for FakeTts with fn send_text(self, text) {
  self.sent.val.push(text)
  if self.auto_events.val && text != "" {
    self.events.put(
      Some(
        @ports.TtsEvent::Audio({
          data: "audio:" + text,
          format: self.format.val,
        }),
      ),
    )
  }
}

///|
pub impl @ports.TtsPort for FakeTts with fn commit(self) {
  self.commits.val = self.commits.val + 1
  if self.auto_events.val {
    self.events.put(Some(@ports.TtsEvent::Completed))
  }
}

///|
pub impl @ports.TtsPort for FakeTts with fn interrupt(self) {
  self.interrupts.val = self.interrupts.val + 1
}

///|
pub impl @ports.TtsPort for FakeTts with fn close(self) {
  if self.closed.val {
    return
  }
  self.closed.val = true
  self.closes.val = self.closes.val + 1
  if self.wake_on_close {
    self.events.put(None)
  }
}

///|
pub impl @ports.TtsPort for FakeTts with fn next_event(self) {
  self.events.get()
}

///|
pub impl @ports.TtsPort for FakeTts with fn capability(self) {
  self.capability_value.val
}

///|
/// One scripted streaming completion. Initial events are delivered first;
/// later events can be pushed while the stream is in progress. `cancel` wakes
/// a blocked reader and discards every later event.
struct FakeLlmStream {
  initial : Ref[Array[@ports.LlmStreamEvent]]
  incoming : @aqueue.Queue[@ports.LlmStreamEvent?]
  cancelled : Ref[Bool]
  cancels : Ref[Int32]
  closes : Ref[Int32]
}

///|
fn FakeLlmStream::new(initial : Array[@ports.LlmStreamEvent]) -> FakeLlmStream {
  {
    initial: Ref(initial),
    incoming: @aqueue.Queue(kind=Unbounded),
    cancelled: Ref(false),
    cancels: Ref(0),
    closes: Ref(0),
  }
}

///|
async fn FakeLlmStream::push(
  self : FakeLlmStream,
  event : @ports.LlmStreamEvent,
) -> Unit {
  self.incoming.put(Some(event))
}

///|
pub impl @ports.LlmStreamPort for FakeLlmStream with fn next_event(self) {
  for ;; {
    if self.cancelled.val {
      return None
    }
    if !self.initial.val.is_empty() {
      return Some(self.initial.val.remove(0))
    }
    match self.incoming.get() {
      None => return None
      Some(event) =>
        if self.cancelled.val {
          return None
        } else {
          return Some(event)
        }
    }
  }
  None
}

///|
pub impl @ports.LlmStreamPort for FakeLlmStream with fn cancel(self) {
  if self.cancelled.val {
    return
  }
  self.cancelled.val = true
  self.cancels.val = self.cancels.val + 1
  self.incoming.put(None)
}

///|
pub impl @ports.LlmStreamPort for FakeLlmStream with fn close(self) {
  self.closes.val = self.closes.val + 1
  if !self.cancelled.val {
    self.cancelled.val = true
    self.incoming.put(None)
  }
}

///|
/// A scripted text-model double: every `stream` call records the request and
/// pops the next script as its initial event sequence.
struct FakeLlm {
  scripts : Ref[Array[Array[@ports.LlmStreamEvent]]]
  requests : Ref[Array[@ports.LlmStreamRequest]]
  streams : Ref[Array[FakeLlmStream]]
}

///|
fn FakeLlm::new(scripts : Array[Array[@ports.LlmStreamEvent]]) -> FakeLlm {
  { scripts: Ref(scripts), requests: Ref([]), streams: Ref([]), }
}

///|
async fn wait_for_stream(llm : FakeLlm, count : Int32) -> FakeLlmStream {
  let mut tries = 0
  while llm.streams.val.length() < count && tries < 500 {
    @async.sleep(1)
    tries = tries + 1
  }
  if llm.streams.val.length() < count {
    fail("the text model stream never started")
  }
  llm.streams.val[count - 1]
}

///|
pub impl @ports.LlmPort for FakeLlm with fn complete(_self, _request) {
  Err(@ports.LlmFailure::{
    code: @ports.llm_code_unsupported,
    message: "complete is not used by the segmented provider",
    retryable: false,
  })
}

///|
pub impl @ports.LlmPort for FakeLlm with fn stream(self, request) {
  self.requests.val.push(request)
  let script = if self.scripts.val.is_empty() {
    []
  } else {
    self.scripts.val.remove(0)
  }
  let stream = FakeLlmStream::new(script)
  self.streams.val.push(stream)
  stream as &@ports.LlmStreamPort
}

///|
fn test_tool() -> @ports.LlmTool {
  {
    name: "delegate_goal",
    description: "delegate a goal",
    parameters: "{\"type\":\"object\",\"properties\":{\"goal\":{\"type\":\"string\"}},\"required\":[\"goal\"]}",
  }
}

///|
fn test_config(
  session_id~ : String = "s-1",
  tools~ : Array[@ports.LlmTool] = [],
) -> SegmentedConfig {
  {
    session_id,
    instructions: "You are a concise assistant.",
    tools,
    model: None,
    language: Some("zh-CN"),
  }
}

///|
priv enum NextResult {
  Event(@ports.RealtimeEvent)
  Closed
  TimedOut
}

///|
async fn next_result(
  provider : SegmentedProvider,
  timeout_ms : Int32,
) -> NextResult {
  match @async.with_timeout_opt(timeout_ms, () => provider.next_event()) {
    None => NextResult::TimedOut
    Some(None) => NextResult::Closed
    Some(Some(event)) => NextResult::Event(event)
  }
}

///|
async fn expect_event(
  provider : SegmentedProvider,
  timeout_ms~ : Int32 = 500,
) -> @ports.RealtimeEvent {
  match next_result(provider, timeout_ms) {
    Event(event) => event
    Closed => fail("the provider closed while waiting for an event")
    TimedOut => fail("timed out waiting for a provider event")
  }
}

///|
async fn expect_no_event(
  provider : SegmentedProvider,
  timeout_ms~ : Int32 = 30,
) -> Unit {
  match next_result(provider, timeout_ms) {
    TimedOut => ()
    Closed => fail("the provider closed unexpectedly")
    Event(_) => fail("an unexpected provider event arrived")
  }
}

///|
fn user_partial(text : String) -> @protocol.ServerEvent {
  @protocol.ServerEvent::TranscriptPartial(session_id="s-1", role="user", text~)
}

///|
fn user_final(text : String) -> @protocol.ServerEvent {
  @protocol.ServerEvent::TranscriptFinal(session_id="s-1", role="user", text~)
}

///|
fn assistant_partial(text : String) -> @protocol.ServerEvent {
  @protocol.ServerEvent::TranscriptPartial(
    session_id="s-1",
    role="assistant",
    text~,
  )
}

///|
fn assistant_final(text : String) -> @protocol.ServerEvent {
  @protocol.ServerEvent::TranscriptFinal(
    session_id="s-1",
    role="assistant",
    text~,
  )
}

///|
fn audio_delta(data : String) -> @protocol.ServerEvent {
  @protocol.ServerEvent::AudioDelta(
    session_id="s-1",
    data~,
    format="pcm16",
    sample_rate=24000,
    channels=1,
  )
}

///|
async fn expect_forward(
  provider : SegmentedProvider,
  timeout_ms~ : Int32 = 500,
) -> @protocol.ServerEvent {
  match expect_event(provider, timeout_ms~) {
    @ports.RealtimeEvent::Forward(event~) => event
    @ports.RealtimeEvent::ToolCall(..) =>
      fail("expected a forwarded event, got a tool call")
  }
}

///|
/// Read the final reply, cumulative partial and audio chunk of a one-token
/// answer, in any scheduling order, and check each shape.
async fn expect_single_token_reply(
  provider : SegmentedProvider,
  expected : String,
) -> Unit {
  let mut saw_partial = false
  let mut saw_final = false
  let mut saw_audio = false
  for _ in 0..<3 {
    match expect_forward(provider) {
      @protocol.ServerEvent::TranscriptPartial(role~, text~, ..) => {
        assert_eq(role, "assistant")
        assert_eq(text, expected)
        saw_partial = true
      }
      @protocol.ServerEvent::TranscriptFinal(role~, text~, ..) => {
        assert_eq(role, "assistant")
        assert_eq(text, expected)
        saw_final = true
      }
      @protocol.ServerEvent::AudioDelta(data~, ..) => {
        assert_eq(data, "audio:" + expected)
        saw_audio = true
      }
      _ => fail("unexpected event while reading the reply")
    }
  }
  assert_true(saw_partial && saw_final && saw_audio)
}

///|
fn transcript(text : String, is_final : Bool) -> @ports.AsrEvent {
  let t : @ports.AsrTranscript = {
    text,
    is_final,
    start_ms: None,
    end_ms: None,
    confidence: None,
  }
  @ports.AsrEvent::Transcript(t)
}
