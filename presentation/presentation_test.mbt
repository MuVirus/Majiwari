///|
fn output_capability() -> @ports.Capability {
  {
    direction: @ports.Direction::Output,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
    interruptible: true,
    input_format: None,
    output_format: Some(
      @ports.MediaFormat::Audio({
        sample_rate: 24000,
        channels: 1,
        encoding: "pcm16",
        chunk_duration_ms: None,
      }),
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
fn duplex_capability() -> @ports.Capability {
  {
    direction: @ports.Direction::Duplex,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: true,
    interruptible: true,
    input_format: Some(
      @ports.MediaFormat::Audio({
        sample_rate: 16000,
        channels: 1,
        encoding: "pcm16",
        chunk_duration_ms: None,
      }),
    ),
    output_format: Some(
      @ports.MediaFormat::Audio({
        sample_rate: 24000,
        channels: 1,
        encoding: "pcm16",
        chunk_duration_ms: None,
      }),
    ),
    interim_results: true,
    vad_owner: @ports.VadOwner::Server,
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
struct NullProvider {
  interrupted : Ref[Bool]
  background_results : Ref[Array[String]]
  context_notes : Ref[Array[String]]
}

///|
fn NullProvider::new() -> NullProvider {
  {
    interrupted: Ref(false),
    background_results: Ref([]),
    context_notes: Ref([]),
  }
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn send_audio(
  _self,
  _data,
) {
  ()
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn send_text(
  _self,
  _text,
) {
  ()
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn interrupt(self) {
  self.interrupted.val = true
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn close(_self) {
  ()
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn next_event(_self) {
  None
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn send_tool_result(
  _self,
  _call_id,
  _output,
  _continue_turn,
) {
  ()
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn send_background_result(
  self,
  text,
) {
  self.background_results.val.push(text)
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn inject_context(
  self,
  text,
) {
  self.context_notes.val.push(text)
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn input_sample_rate(
  _self,
) {
  16000
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn output_sample_rate(
  _self,
) {
  24000
}

///|
pub impl @ports.RealtimeProvider for NullProvider with fn capability(_self) {
  duplex_capability()
}

///|
struct RecordingOutput {
  presented : Ref[Array[@ports.OutputContent]]
  interrupted : Ref[Array[String]]
}

///|
fn RecordingOutput::new() -> RecordingOutput {
  { presented: Ref([]), interrupted: Ref([]), }
}

///|
pub impl @ports.OutputPort for RecordingOutput with fn present(self, content) {
  self.presented.val.push(content)
}

///|
pub impl @ports.OutputPort for RecordingOutput with fn interrupt(
  self,
  stream_id,
) {
  self.interrupted.val.push(stream_id)
}

///|
pub impl @ports.OutputPort for RecordingOutput with fn close(_self) {
  ()
}

///|
pub impl @ports.OutputPort for RecordingOutput with fn next_event(_self) {
  None
}

///|
pub impl @ports.OutputPort for RecordingOutput with fn capability(_self) {
  output_capability()
}

///|
fn sample_content(
  stream_id : String,
  priority : @ports.OutputPriority,
) -> @ports.OutputContent {
  {
    kind: @ports.OutputKind::AssistantReply,
    stream_id,
    turn_id: "turn-1",
    payload: @ports.OutputPayload::Text("hello"),
    priority,
    lifecycle: @ports.OutputLifecycle::TurnBound,
    task_id: None,
    goal_id: None,
    permission_id: None,
    language: None,
    interruptible: true,
  }
}

///|
/// The built-in realtime part turns forwarded provider events into internal
/// output events and the presenter maps them back onto the unchanged wire
/// shapes.
async test "builtin realtime output round-trips every forwarded event shape" {
  let provider = NullProvider::new()
  let adapter = @presentation.BuiltinRealtimeOutput::new(
    provider as &@ports.RealtimeProvider,
  )
  adapter.feed_forward(
    @protocol.ServerEvent::AudioDelta(
      session_id="s-1",
      data="AAEC",
      format="pcm16",
      sample_rate=24000,
      channels=1,
    ),
  )
  adapter.feed_forward(
    @protocol.ServerEvent::TranscriptPartial(
      session_id="s-1",
      role="assistant",
      text="hel",
    ),
  )
  adapter.feed_forward(
    @protocol.ServerEvent::TranscriptFinal(
      session_id="s-1",
      role="assistant",
      text="hello",
    ),
  )
  adapter.feed_forward(
    @protocol.ServerEvent::PlaybackClear(
      session_id="s-1",
      reason="user_interruption",
    ),
  )
  adapter.feed_forward(
    @protocol.ServerEvent::Error(
      code=@protocol.ErrorCode::ProviderUnavailable,
      message="gone",
      retryable=true,
    ),
  )
  let presenter = @presentation.OutputPresenter::new("s-1")
  let adapter_port : &@ports.OutputPort = adapter as &@ports.OutputPort
  let mapped = presenter.drain(adapter_port)
  assert_eq(mapped, [
    @protocol.ServerEvent::AudioDelta(
      session_id="s-1",
      data="AAEC",
      format="pcm16",
      sample_rate=24000,
      channels=1,
    ),
    @protocol.ServerEvent::TranscriptPartial(
      session_id="s-1",
      role="assistant",
      text="hel",
    ),
    @protocol.ServerEvent::TranscriptFinal(
      session_id="s-1",
      role="assistant",
      text="hello",
    ),
    @protocol.ServerEvent::PlaybackClear(
      session_id="s-1",
      reason="user_interruption",
    ),
    @protocol.ServerEvent::Error(
      code=@protocol.ErrorCode::ProviderUnavailable,
      message="gone",
      retryable=true,
    ),
  ])
  assert_eq(adapter_port.capability(), duplex_capability())
  assert_eq(adapter_port.next_event(), None)
  let parts : Array[&@ports.OutputPort] = [adapter_port]
  let clears = presenter.interrupt(parts, "client_interrupt")
  assert_eq(clears, [
    @protocol.ServerEvent::PlaybackClear(
      session_id="s-1",
      reason="client_interrupt",
    ),
  ])
  assert_true(provider.interrupted.val)
}

///|
/// User transcripts are input-side semantics. They pass through unchanged
/// with role `user` and do not arbitrate or end the assistant output stream.
async test "builtin realtime output passes user transcripts through with their role" {
  let provider = NullProvider::new()
  let adapter = @presentation.BuiltinRealtimeOutput::new(
    provider as &@ports.RealtimeProvider,
  )
  let presenter = @presentation.OutputPresenter::new("s-1")
  adapter.feed_forward(
    @protocol.ServerEvent::AudioDelta(
      session_id="s-1",
      data="AAAA",
      format="pcm16",
      sample_rate=24000,
      channels=1,
    ),
  )
  adapter.feed_forward(
    @protocol.ServerEvent::TranscriptPartial(
      session_id="s-1",
      role="user",
      text="你",
    ),
  )
  adapter.feed_forward(
    @protocol.ServerEvent::TranscriptFinal(
      session_id="s-1",
      role="user",
      text="你好",
    ),
  )
  adapter.feed_forward(
    @protocol.ServerEvent::TranscriptPartial(
      session_id="s-1",
      role="assistant",
      text="在",
    ),
  )
  let mapped = presenter.drain_adapter(adapter)
  assert_eq(mapped, [
    @protocol.ServerEvent::AudioDelta(
      session_id="s-1",
      data="AAAA",
      format="pcm16",
      sample_rate=24000,
      channels=1,
    ),
    @protocol.ServerEvent::TranscriptPartial(
      session_id="s-1",
      role="user",
      text="你",
    ),
    @protocol.ServerEvent::TranscriptFinal(
      session_id="s-1",
      role="user",
      text="你好",
    ),
    @protocol.ServerEvent::TranscriptPartial(
      session_id="s-1",
      role="assistant",
      text="在",
    ),
  ])
}

///|
/// Only one source may be on the air: output from another stream is dropped
/// until the active stream reaches a terminal event.
test "presenter keeps a single active output source" {
  let presenter = @presentation.OutputPresenter::new("s-1")
  let format : @ports.AudioFormat = {
    sample_rate: 24000,
    channels: 1,
    encoding: "pcm16",
    chunk_duration_ms: None,
  }
  let from_a = @ports.OutputEvent::Delta(
    stream_id="a",
    turn_id="turn-1",
    sequence=0,
    delta=@ports.OutputDelta::Audio(data="AAAA", format~),
  )
  let from_b = @ports.OutputEvent::Delta(
    stream_id="b",
    turn_id="turn-1",
    sequence=0,
    delta=@ports.OutputDelta::Audio(data="BBBB", format~),
  )
  assert_eq(presenter.route_event(from_a).length(), 1)
  assert_eq(presenter.active_stream(), Some("a"))
  assert_true(presenter.route_event(from_b).is_empty())
  assert_eq(presenter.active_stream(), Some("a"))
  assert_eq(
    presenter
    .route_event(
      @ports.OutputEvent::Done(
        stream_id="a",
        turn_id="turn-1",
        final_text=Some("done"),
      ),
    )
    .length(),
    1,
  )
  assert_eq(presenter.active_stream(), None)
  assert_eq(presenter.route_event(from_b).length(), 1)
  assert_eq(presenter.active_stream(), Some("b"))
}

///|
/// Presentation fans one content item out to every selected output part and
/// arbitrates priority: lower priority cannot preempt, higher priority does.
async test "presenter fans out content and arbitrates by priority" {
  let presenter = @presentation.OutputPresenter::new("s-1")
  let first = RecordingOutput::new()
  let second = RecordingOutput::new()
  let parts : Array[&@ports.OutputPort] = [
    first as &@ports.OutputPort,
    second as &@ports.OutputPort,
  ]
  let normal = sample_content("a", @ports.OutputPriority::Normal)
  match presenter.present(parts, normal) {
    @presentation.OutputAdmission::Started(stream_id~, ..) =>
      assert_eq(stream_id, "a")
    _ => fail("first content should start")
  }
  assert_eq(first.presented.val.length(), 1)
  assert_eq(second.presented.val.length(), 1)

  let low = sample_content("b", @ports.OutputPriority::Low)
  match presenter.present(parts, low) {
    @presentation.OutputAdmission::Blocked(active_stream_id~) =>
      assert_eq(active_stream_id, "a")
    _ => fail("lower priority should be blocked")
  }
  assert_eq(first.presented.val.length(), 1)

  let high = sample_content("c", @ports.OutputPriority::High)
  match presenter.present(parts, high) {
    @presentation.OutputAdmission::Started(stream_id~, ..) =>
      assert_eq(stream_id, "c")
    _ => fail("higher priority should preempt")
  }
  assert_eq(first.interrupted.val, ["a"])
  assert_eq(second.interrupted.val, ["a"])
  assert_eq(first.presented.val.length(), 2)
  assert_eq(second.presented.val.length(), 2)
  assert_eq(first.presented.val[1].stream_id, "c")
}

///|
/// An interrupt clears the active stream, tells every part to cancel, and
/// returns the northbound playback clear.
async test "interrupt clears the active stream and returns playback.clear" {
  let presenter = @presentation.OutputPresenter::new("s-1")
  let part = RecordingOutput::new()
  let parts : Array[&@ports.OutputPort] = [part as &@ports.OutputPort]
  let content = sample_content("a", @ports.OutputPriority::High)
  ignore(presenter.present(parts, content))
  assert_eq(presenter.active_stream(), Some("a"))
  let events = presenter.interrupt(parts, "client_interrupt")
  assert_eq(events, [
    @protocol.ServerEvent::PlaybackClear(
      session_id="s-1",
      reason="client_interrupt",
    ),
  ])
  assert_eq(presenter.active_stream(), None)
  // The active stream id was interrupted on the part.
  assert_eq(part.interrupted.val, ["a"])
}

///|
fn announcement_content(
  stream_id : String,
  kind : @ports.AnnouncementKind,
  text : String,
) -> @ports.OutputContent {
  {
    kind: @ports.OutputKind::Announcement(kind),
    stream_id,
    turn_id: "",
    payload: @ports.OutputPayload::Text(text),
    priority: @ports.OutputPriority::Normal,
    lifecycle: @ports.OutputLifecycle::TurnBound,
    task_id: None,
    goal_id: None,
    permission_id: None,
    language: None,
    interruptible: true,
  }
}

///|
/// The built-in realtime part speaks progress and result announcements through
/// `send_background_result`; plan and assistant-reply content are no-ops.
async test "builtin realtime present speaks only progress and result" {
  let provider = NullProvider::new()
  let adapter = @presentation.BuiltinRealtimeOutput::new(
    provider as &@ports.RealtimeProvider,
  )
  let port : &@ports.OutputPort = adapter as &@ports.OutputPort
  port.present(
    announcement_content(
      "builtin-realtime",
      @ports.AnnouncementKind::Progress,
      "progress text",
    ),
  )
  port.present(
    announcement_content(
      "builtin-realtime",
      @ports.AnnouncementKind::Result,
      "result text",
    ),
  )
  port.present(
    announcement_content(
      "builtin-realtime",
      @ports.AnnouncementKind::Plan,
      "plan text",
    ),
  )
  port.present({
    kind: @ports.OutputKind::AssistantReply,
    stream_id: "builtin-realtime",
    turn_id: "turn-1",
    payload: @ports.OutputPayload::Text("reply"),
    priority: @ports.OutputPriority::Normal,
    lifecycle: @ports.OutputLifecycle::TurnBound,
    task_id: None,
    goal_id: None,
    permission_id: None,
    language: None,
    interruptible: true,
  })
  assert_eq(provider.background_results.val, ["progress text", "result text"])
  assert_true(provider.context_notes.val.is_empty())
  assert_false(provider.interrupted.val)
}

///|
/// Presenting an announcement on the adapter's stream keeps that stream on the
/// air, so the model's audio after the announcement still flows through, and
/// another stream is still dropped by the single-source rule.
async test "announcement on the adapter stream does not block subsequent audio" {
  let provider = NullProvider::new()
  let adapter = @presentation.BuiltinRealtimeOutput::new(
    provider as &@ports.RealtimeProvider,
  )
  let stream_id = adapter.stream_id()
  let presenter = @presentation.OutputPresenter::new("s-1")
  let parts : Array[&@ports.OutputPort] = [adapter as &@ports.OutputPort]
  // A model reply is already on the air on the adapter stream.
  adapter.feed_forward(
    @protocol.ServerEvent::AudioDelta(
      session_id="s-1",
      data="AAAA",
      format="pcm16",
      sample_rate=24000,
      channels=1,
    ),
  )
  assert_eq(presenter.drain_adapter(adapter).length(), 1)
  assert_eq(presenter.active_stream(), Some(stream_id))
  ignore(
    presenter.present(
      parts,
      announcement_content(
        stream_id,
        @ports.AnnouncementKind::Progress,
        "progress text",
      ),
    ),
  )
  assert_eq(provider.background_results.val, ["progress text"])
  // Same stream: presenting content must not interrupt the provider.
  assert_false(provider.interrupted.val)
  adapter.feed_forward(
    @protocol.ServerEvent::AudioDelta(
      session_id="s-1",
      data="BBBB",
      format="pcm16",
      sample_rate=24000,
      channels=1,
    ),
  )
  let events = presenter.drain_adapter(adapter)
  assert_eq(events, [
    @protocol.ServerEvent::AudioDelta(
      session_id="s-1",
      data="BBBB",
      format="pcm16",
      sample_rate=24000,
      channels=1,
    ),
  ])
  // Another source is still dropped while this stream is active.
  let format : @ports.AudioFormat = {
    sample_rate: 24000,
    channels: 1,
    encoding: "pcm16",
    chunk_duration_ms: None,
  }
  let other = @ports.OutputEvent::Delta(
    stream_id="other",
    turn_id="turn-1",
    sequence=0,
    delta=@ports.OutputDelta::Audio(data="CCCC", format~),
  )
  assert_true(presenter.route_event(other).is_empty())
  assert_false(provider.interrupted.val)
}

///|
/// A second announcement on the same stream is presented without preempting
/// the first response or interrupting the provider.
async test "sequential announcements on one stream do not preempt each other" {
  let provider = NullProvider::new()
  let adapter = @presentation.BuiltinRealtimeOutput::new(
    provider as &@ports.RealtimeProvider,
  )
  let stream_id = adapter.stream_id()
  let presenter = @presentation.OutputPresenter::new("s-1")
  let parts : Array[&@ports.OutputPort] = [adapter as &@ports.OutputPort]
  ignore(
    presenter.present(
      parts,
      announcement_content(stream_id, @ports.AnnouncementKind::Progress, "p-1"),
    ),
  )
  ignore(
    presenter.present(
      parts,
      announcement_content(stream_id, @ports.AnnouncementKind::Result, "r-1"),
    ),
  )
  assert_eq(provider.background_results.val, ["p-1", "r-1"])
  assert_false(provider.interrupted.val)
  assert_eq(presenter.active_stream(), Some(stream_id))
}
