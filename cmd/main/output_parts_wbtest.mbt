///|
fn test_tts_format() -> @ports.AudioFormat {
  {
    sample_rate: 24000,
    channels: 1,
    encoding: "pcm16",
    chunk_duration_ms: None,
  }
}

///|
fn test_tts_capability() -> @ports.Capability {
  {
    direction: @ports.Direction::Output,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
    interruptible: true,
    input_format: None,
    output_format: Some(@ports.MediaFormat::Audio(test_tts_format())),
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
struct TestTts {
  events : Ref[Array[@ports.TtsEvent]]
  sent : Ref[Array[String]]
  commits : Ref[Int32]
  interrupts : Ref[Int32]
}

///|
fn TestTts::new(events : Array[@ports.TtsEvent]) -> TestTts {
  { events: Ref(events), sent: Ref([]), commits: Ref(0), interrupts: Ref(0), }
}

///|
pub impl @ports.TtsPort for TestTts with fn send_text(self, text) {
  self.sent.val.push(text)
}

///|
pub impl @ports.TtsPort for TestTts with fn commit(self) {
  self.commits.val = self.commits.val + 1
}

///|
pub impl @ports.TtsPort for TestTts with fn interrupt(self) {
  self.interrupts.val = self.interrupts.val + 1
  self.events.val = []
}

///|
pub impl @ports.TtsPort for TestTts with fn close(self) {
  let _ = self
  ()
}

///|
pub impl @ports.TtsPort for TestTts with fn next_event(self) {
  if self.events.val.is_empty() {
    None
  } else {
    Some(self.events.val.remove(0))
  }
}

///|
pub impl @ports.TtsPort for TestTts with fn capability(_self) {
  test_tts_capability()
}

///|
fn test_text_content(stream_id : String, text : String) -> @ports.OutputContent {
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
/// One content item fans out to both the TTS part and the text part, and the
/// presenter maps their events back onto the unchanged northbound shapes.
async test "presenter fans content out to TTS and text parts" {
  let format = test_tts_format()
  let fake = TestTts::new([
    @ports.TtsEvent::Audio({ data: "AAAA", format, }),
    @ports.TtsEvent::Completed,
  ])
  let tts_part = @outputs.TtsOutputPart::new(fake as &@ports.TtsPort)
  let text_part = @outputs.TextOutputPart::new()
  let tts_port : &@ports.OutputPort = tts_part as &@ports.OutputPort
  let text_port : &@ports.OutputPort = text_part as &@ports.OutputPort
  let parts : Array[&@ports.OutputPort] = [tts_port, text_port]
  let presenter = @presentation.OutputPresenter::new("s-1")
  match presenter.present(parts, test_text_content("reply-1", "你好。")) {
    @presentation.OutputAdmission::Started(stream_id~, ..) =>
      assert_eq(stream_id, "reply-1")
    _ => fail("the content should start on both parts")
  }
  assert_eq(fake.sent.val, ["你好。"])
  assert_eq(fake.commits.val, 1)

  let tts_events : Array[@ports.OutputEvent] = []
  for ;; {
    match tts_port.next_event() {
      Some(event) => tts_events.push(event)
      None => break
    }
  }
  assert_eq(tts_events, [
    @ports.OutputEvent::Delta(
      stream_id="reply-1",
      turn_id="turn-1",
      sequence=0,
      delta=@ports.OutputDelta::Audio(data="AAAA", format~),
    ),
    @ports.OutputEvent::Done(
      stream_id="reply-1",
      turn_id="turn-1",
      final_text=None,
    ),
  ])
  let text_events : Array[@ports.OutputEvent] = []
  for ;; {
    match text_port.next_event() {
      Some(event) => text_events.push(event)
      None => break
    }
  }
  assert_eq(text_events, [
    @ports.OutputEvent::Delta(
      stream_id="reply-1",
      turn_id="turn-1",
      sequence=0,
      delta=@ports.OutputDelta::Text(text="你好。"),
    ),
    @ports.OutputEvent::Done(
      stream_id="reply-1",
      turn_id="turn-1",
      final_text=Some("你好。"),
    ),
  ])

  let mapped : Array[@protocol.ServerEvent] = []
  for event in tts_events {
    for server_event in presenter.route_event(event) {
      mapped.push(server_event)
    }
  }
  for event in text_events {
    for server_event in presenter.route_event(event) {
      mapped.push(server_event)
    }
  }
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
      role="assistant",
      text="你好。",
    ),
    @protocol.ServerEvent::TranscriptFinal(
      session_id="s-1",
      role="assistant",
      text="你好。",
    ),
  ])
}

///|
/// Both parts declare capabilities the output planner matches: voice goes to
/// the TTS part, text and subtitles go to the text part.
test "output parts capabilities plan voice, text and subtitles" {
  let fake = TestTts::new([])
  let tts_part = @outputs.TtsOutputPart::new(fake as &@ports.TtsPort)
  let text_part = @outputs.TextOutputPart::new()
  let tts_port : &@ports.OutputPort = tts_part as &@ports.OutputPort
  let text_port : &@ports.OutputPort = text_part as &@ports.OutputPort
  let tts_cap = tts_port.capability()
  let text_cap = text_port.capability()
  let demand : @assembly.OutputDemand = {
    forms: [
      @assembly.PresentationForm::Voice,
      @assembly.PresentationForm::Text,
      @assembly.PresentationForm::Subtitles,
    ],
    shape: @ports.OutputShape::FreeText,
  }
  match @assembly.plan_output([tts_cap, text_cap], demand) {
    @assembly.OutputAssembly::Planned(plan) => {
      assert_eq(plan.assignments.length(), 3)
      assert_eq(plan.assignments[0].form, @assembly.PresentationForm::Voice)
      assert_eq(plan.assignments[0].part, tts_cap)
      assert_eq(plan.assignments[1].form, @assembly.PresentationForm::Text)
      assert_eq(plan.assignments[1].part, text_cap)
      assert_eq(plan.assignments[2].form, @assembly.PresentationForm::Subtitles)
      assert_eq(plan.assignments[2].part, text_cap)
    }
    _ => fail("voice, text and subtitles should all be assigned")
  }
}

///|
/// Single-source arbitration survives fan-out: a lower-priority stream is
/// blocked, and an interrupt clears both parts so no old event leaks back.
async test "fan-out keeps one active source and interrupt clears both parts" {
  let format = test_tts_format()
  let fake = TestTts::new([
    @ports.TtsEvent::Audio({ data: "AAAA", format, }),
    @ports.TtsEvent::Completed,
  ])
  let tts_part = @outputs.TtsOutputPart::new(fake as &@ports.TtsPort)
  let text_part = @outputs.TextOutputPart::new()
  let tts_port : &@ports.OutputPort = tts_part as &@ports.OutputPort
  let text_port : &@ports.OutputPort = text_part as &@ports.OutputPort
  let parts : Array[&@ports.OutputPort] = [tts_port, text_port]
  let presenter = @presentation.OutputPresenter::new("s-1")
  match presenter.present(parts, test_text_content("stream-a", "你好。")) {
    @presentation.OutputAdmission::Started(stream_id~, ..) =>
      assert_eq(stream_id, "stream-a")
    _ => fail("the first content should start")
  }
  match tts_port.next_event() {
    Some(event) =>
      assert_eq(presenter.route_event(event), [
        @protocol.ServerEvent::AudioDelta(
          session_id="s-1",
          data="AAAA",
          format="pcm16",
          sample_rate=24000,
          channels=1,
        ),
      ])
    None => fail("the audio chunk should be available")
  }
  assert_eq(presenter.active_stream(), Some("stream-a"))

  let low : @ports.OutputContent = {
    kind: @ports.OutputKind::AssistantReply,
    stream_id: "stream-b",
    turn_id: "turn-1",
    payload: @ports.OutputPayload::Text("blocked"),
    priority: @ports.OutputPriority::Low,
    lifecycle: @ports.OutputLifecycle::TurnBound,
    task_id: None,
    goal_id: None,
    permission_id: None,
    language: None,
    interruptible: true,
  }
  match presenter.present(parts, low) {
    @presentation.OutputAdmission::Blocked(active_stream_id~) =>
      assert_eq(active_stream_id, "stream-a")
    _ => fail("a lower-priority stream should be blocked")
  }
  assert_eq(fake.sent.val, ["你好。"])
  assert_eq(fake.commits.val, 1)

  assert_eq(presenter.interrupt(parts, "user_interrupt"), [
    @protocol.ServerEvent::PlaybackClear(
      session_id="s-1",
      reason="user_interrupt",
    ),
  ])
  assert_eq(presenter.active_stream(), None)
  assert_eq(fake.interrupts.val, 1)
  assert_eq(tts_port.next_event(), None)
  assert_eq(text_port.next_event(), None)

  fake.events.val.push(@ports.TtsEvent::Audio({ data: "BBBB", format, }))
  fake.events.val.push(@ports.TtsEvent::Completed)
  match presenter.present(parts, test_text_content("stream-c", "再见")) {
    @presentation.OutputAdmission::Started(stream_id~, ..) =>
      assert_eq(stream_id, "stream-c")
    _ => fail("content after the interrupt should start")
  }
  assert_eq(
    tts_port.next_event(),
    Some(
      @ports.OutputEvent::Delta(
        stream_id="stream-c",
        turn_id="turn-1",
        sequence=0,
        delta=@ports.OutputDelta::Audio(data="BBBB", format~),
      ),
    ),
  )
  assert_eq(
    text_port.next_event(),
    Some(
      @ports.OutputEvent::Delta(
        stream_id="stream-c",
        turn_id="turn-1",
        sequence=1,
        delta=@ports.OutputDelta::Text(text="再见"),
      ),
    ),
  )
}
