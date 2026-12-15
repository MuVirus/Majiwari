///|
fn tts_format() -> @ports.AudioFormat {
  {
    sample_rate: 24000,
    channels: 1,
    encoding: "pcm16",
    chunk_duration_ms: None,
  }
}

///|
fn tts_capability() -> @ports.Capability {
  {
    direction: @ports.Direction::Output,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
    interruptible: true,
    input_format: None,
    output_format: Some(@ports.MediaFormat::Audio(tts_format())),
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
struct FakeTts {
  events : Ref[Array[@ports.TtsEvent]]
  sent : Ref[Array[String]]
  commits : Ref[Int32]
  interrupts : Ref[Int32]
  closes : Ref[Int32]
  keep_on_interrupt : Bool
}

///|
fn FakeTts::new(
  events : Array[@ports.TtsEvent],
  keep_on_interrupt~ : Bool = false,
) -> FakeTts {
  {
    events: Ref(events),
    sent: Ref([]),
    commits: Ref(0),
    interrupts: Ref(0),
    closes: Ref(0),
    keep_on_interrupt,
  }
}

///|
pub impl @ports.TtsPort for FakeTts with fn send_text(self, text) {
  self.sent.val.push(text)
}

///|
pub impl @ports.TtsPort for FakeTts with fn commit(self) {
  self.commits.val = self.commits.val + 1
}

///|
pub impl @ports.TtsPort for FakeTts with fn interrupt(self) {
  self.interrupts.val = self.interrupts.val + 1
  if !self.keep_on_interrupt {
    self.events.val = []
  }
}

///|
pub impl @ports.TtsPort for FakeTts with fn close(self) {
  self.closes.val = self.closes.val + 1
}

///|
pub impl @ports.TtsPort for FakeTts with fn next_event(self) {
  if self.events.val.is_empty() {
    None
  } else {
    Some(self.events.val.remove(0))
  }
}

///|
pub impl @ports.TtsPort for FakeTts with fn capability(_self) {
  tts_capability()
}

///|
fn text_content(stream_id : String, text : String) -> @ports.OutputContent {
  {
    kind: @ports.OutputKind::AssistantReply,
    stream_id,
    turn_id: "turn-1",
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
fn structured_content(
  stream_id : String,
  data : String,
) -> @ports.OutputContent {
  {
    kind: @ports.OutputKind::StructuredEvent,
    stream_id,
    turn_id: "turn-1",
    payload: @ports.OutputPayload::Structured(data),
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
async fn drain_port(port : &@ports.OutputPort) -> Array[@ports.OutputEvent] {
  let events : Array[@ports.OutputEvent] = []
  for ;; {
    match port.next_event() {
      Some(event) => events.push(event)
      None => break
    }
  }
  events
}

///|
/// TTS audio chunks carry an increasing sequence; completion and failure map
/// onto the internal terminal events without text.
async test "tts output part maps audio, completion and failure" {
  let format = tts_format()
  let fake = FakeTts::new([
    @ports.TtsEvent::Audio({ data: "AAAA", format, }),
    @ports.TtsEvent::Audio({ data: "BBBB", format, }),
    @ports.TtsEvent::Completed,
  ])
  let part = @outputs.TtsOutputPart::new(fake as &@ports.TtsPort)
  let port : &@ports.OutputPort = part as &@ports.OutputPort
  port.present(text_content("stream-1", "hello"))
  let events = drain_port(port)
  assert_eq(events, [
    @ports.OutputEvent::Delta(
      stream_id="stream-1",
      turn_id="turn-1",
      sequence=0,
      delta=@ports.OutputDelta::Audio(data="AAAA", format~),
    ),
    @ports.OutputEvent::Delta(
      stream_id="stream-1",
      turn_id="turn-1",
      sequence=1,
      delta=@ports.OutputDelta::Audio(data="BBBB", format~),
    ),
    @ports.OutputEvent::Done(
      stream_id="stream-1",
      turn_id="turn-1",
      final_text=None,
    ),
  ])
  assert_eq(port.next_event(), None)

  let failing = FakeTts::new([
    @ports.TtsEvent::Failed(
      code="tts_upstream_error",
      message="boom",
      retryable=true,
    ),
  ])
  let fail_part = @outputs.TtsOutputPart::new(failing as &@ports.TtsPort)
  let fail_port : &@ports.OutputPort = fail_part as &@ports.OutputPort
  fail_port.present(text_content("stream-2", "again"))
  assert_eq(
    fail_port.next_event(),
    Some(
      @ports.OutputEvent::Failed(
        stream_id="stream-2",
        turn_id="turn-1",
        code="tts_upstream_error",
        message="boom",
        retryable=true,
      ),
    ),
  )
  assert_eq(fail_port.next_event(), None)
}

///|
/// Structured payloads are not spoken or rendered by these free-text parts.
async test "output parts ignore structured payloads they do not declare" {
  let fake = FakeTts::new([])
  let tts_part = @outputs.TtsOutputPart::new(fake as &@ports.TtsPort)
  let text_part = @outputs.TextOutputPart::new()
  let tts_port : &@ports.OutputPort = tts_part as &@ports.OutputPort
  let text_port : &@ports.OutputPort = text_part as &@ports.OutputPort
  tts_port.present(structured_content("stream-1", "{\"a\":1}"))
  text_port.present(structured_content("stream-1", "{\"a\":1}"))
  assert_true(fake.sent.val.is_empty())
  assert_eq(fake.commits.val, 0)
  assert_eq(tts_port.next_event(), None)
  assert_eq(text_port.next_event(), None)
}

///|
/// Interrupting the active stream stops the TTS port and drops events that
/// were still in flight, even if the wrapped port keeps delivering them.
async test "tts output part interrupt drops in-flight events from the old stream" {
  let format = tts_format()
  let fake = FakeTts::new(
    [
      @ports.TtsEvent::Audio({ data: "OLD1", format, }),
      @ports.TtsEvent::Completed,
    ],
    keep_on_interrupt=true,
  )
  let part = @outputs.TtsOutputPart::new(fake as &@ports.TtsPort)
  let port : &@ports.OutputPort = part as &@ports.OutputPort
  port.present(text_content("stream-a", "first"))
  match port.next_event() {
    Some(@ports.OutputEvent::Delta(stream_id~, sequence~, ..)) => {
      assert_eq(stream_id, "stream-a")
      assert_eq(sequence, 0)
    }
    _ => fail("the first audio chunk should be delivered")
  }
  // A non-matching stream id is a no-op.
  port.interrupt("other")
  assert_eq(fake.interrupts.val, 0)
  port.interrupt("stream-a")
  assert_eq(fake.interrupts.val, 1)
  // The stale `Completed` left in the wrapped port must not surface.
  assert_eq(port.next_event(), None)
  assert_eq(port.next_event(), None)

  fake.events.val.push(@ports.TtsEvent::Audio({ data: "NEW1", format, }))
  port.present(text_content("stream-b", "second"))
  assert_eq(
    port.next_event(),
    Some(
      @ports.OutputEvent::Delta(
        stream_id="stream-b",
        turn_id="turn-1",
        sequence=0,
        delta=@ports.OutputDelta::Audio(data="NEW1", format~),
      ),
    ),
  )
  assert_eq(port.next_event(), None)
  port.close()
  port.close()
  assert_eq(fake.closes.val, 1)
  assert_eq(port.next_event(), None)
}

///|
/// Interrupting the text part drops only the queued events of the named
/// stream; an empty stream id clears every queued event.
async test "text output part clears pending events on interrupt" {
  let part = @outputs.TextOutputPart::new()
  let port : &@ports.OutputPort = part as &@ports.OutputPort
  port.present(text_content("stream-a", "hello"))
  port.present(text_content("stream-b", "other"))
  port.interrupt("stream-a")
  assert_eq(drain_port(port), [
    @ports.OutputEvent::Delta(
      stream_id="stream-b",
      turn_id="turn-1",
      sequence=1,
      delta=@ports.OutputDelta::Text(text="other"),
    ),
    @ports.OutputEvent::Done(
      stream_id="stream-b",
      turn_id="turn-1",
      final_text=Some("other"),
    ),
  ])
  port.present(text_content("stream-c", "third"))
  port.interrupt("")
  assert_eq(port.next_event(), None)
  port.close()
  port.close()
  assert_eq(port.next_event(), None)
}

///|
/// The streaming text part accumulates deltas into cumulative partials and
/// emits a single final on `finish`; an interrupt drops pending output.
async test "streaming text part emits cumulative partials and one final" {
  let part = @outputs.StreamingTextOutputPart::new()
  let port : &@ports.OutputPort = part as &@ports.OutputPort
  port.present(text_content("reply-1", "你"))
  port.present(text_content("reply-1", "好"))
  assert_eq(part.accumulated_text(), "你好")
  part.finish("reply-1", "turn-1")
  // A second finish is a no-op.
  part.finish("reply-1", "turn-1")
  assert_eq(drain_port(port), [
    @ports.OutputEvent::Delta(
      stream_id="reply-1",
      turn_id="turn-1",
      sequence=0,
      delta=@ports.OutputDelta::Text(text="你"),
    ),
    @ports.OutputEvent::Delta(
      stream_id="reply-1",
      turn_id="turn-1",
      sequence=1,
      delta=@ports.OutputDelta::Text(text="你好"),
    ),
    @ports.OutputEvent::Done(
      stream_id="reply-1",
      turn_id="turn-1",
      final_text=Some("你好"),
    ),
  ])
  assert_eq(port.next_event(), None)

  port.present(text_content("reply-2", "再"))
  port.present(text_content("reply-2", "见"))
  port.interrupt("reply-2")
  assert_eq(port.next_event(), None)
  assert_eq(part.accumulated_text(), "")
  port.close()
  port.close()
  assert_eq(port.next_event(), None)
}

///|
/// Both parts declare capabilities the output planner matches: voice goes to
/// the TTS part, text and subtitles go to the text part.
test "output parts declare output capabilities" {
  let fake = FakeTts::new([])
  let tts_part = @outputs.TtsOutputPart::new(fake as &@ports.TtsPort)
  let text_part = @outputs.TextOutputPart::new()
  let tts_port : &@ports.OutputPort = tts_part as &@ports.OutputPort
  let text_port : &@ports.OutputPort = text_part as &@ports.OutputPort
  let tts_cap = tts_port.capability()
  let text_cap = text_port.capability()
  assert_eq(tts_cap, tts_capability())
  assert_eq(text_cap, @outputs.text_output_capability())
  assert_eq(text_cap.direction, @ports.Direction::Output)
  assert_eq(text_cap.modality, @ports.Modality::Text)
  assert_eq(text_cap.input_format, None)
  assert_eq(text_cap.output_format, None)
  assert_true(text_cap.supports_subtitles)
  assert_eq(text_cap.output_shape, @ports.OutputShape::FreeText)
  assert_true(text_cap.renderable)
  assert_true(tts_cap.supports_live_pipeline())
  assert_true(text_cap.supports_live_pipeline())
}
