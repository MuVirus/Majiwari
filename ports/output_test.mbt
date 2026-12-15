///|
fn sample_content() -> @ports.OutputContent {
  {
    kind: @ports.OutputKind::Announcement(@ports.AnnouncementKind::Progress),
    stream_id: "stream-1",
    turn_id: "turn-1",
    payload: @ports.OutputPayload::Text("working"),
    priority: @ports.OutputPriority::Normal,
    lifecycle: @ports.OutputLifecycle::TurnBound,
    task_id: Some("t-1"),
    goal_id: Some("g-1"),
    permission_id: None,
    language: Some("zh-CN"),
    interruptible: true,
  }
}

///|
test "output content carries semantic fields and a priority rank" {
  let content = sample_content()
  assert_eq(
    content.kind,
    @ports.OutputKind::Announcement(@ports.AnnouncementKind::Progress),
  )
  assert_eq(content.stream_id, "stream-1")
  assert_eq(content.turn_id, "turn-1")
  assert_eq(content.task_id, Some("t-1"))
  assert_eq(content.goal_id, Some("g-1"))
  assert_eq(content.permission_id, None)
  assert_eq(content.language, Some("zh-CN"))
  assert_true(content.is_interruptible())
  assert_true(
    @ports.OutputPriority::Low.rank() < @ports.OutputPriority::Normal.rank(),
  )
  assert_true(
    @ports.OutputPriority::Normal.rank() < @ports.OutputPriority::High.rank(),
  )
}

///|
test "output events keep audio formats explicit" {
  let format : @ports.AudioFormat = {
    sample_rate: 24000,
    channels: 1,
    encoding: "pcm16",
    chunk_duration_ms: Some(100),
  }
  let event = @ports.OutputEvent::Delta(
    stream_id="stream-1",
    turn_id="turn-1",
    sequence=1,
    delta=@ports.OutputDelta::Audio(data="AAEC", format~),
  )
  match event {
    @ports.OutputEvent::Delta(
      delta=@ports.OutputDelta::Audio(data~, format~),
      ..
    ) => {
      assert_eq(data, "AAEC")
      assert_eq(format.sample_rate, 24000)
      assert_eq(format.channels, 1)
      assert_eq(format.encoding, "pcm16")
      assert_eq(format.chunk_duration_ms, Some(100))
    }
    _ => fail("an audio delta should carry its chunk and format")
  }
  let done = @ports.OutputEvent::Done(
    stream_id="stream-1",
    turn_id="turn-1",
    final_text=Some("final"),
  )
  match done {
    @ports.OutputEvent::Done(final_text~, ..) =>
      assert_eq(final_text, Some("final"))
    _ => fail("a done event should carry its final text")
  }
}

///|
struct ShapeProbe {
  queued : Ref[Array[@ports.OutputEvent]]
  content : @ports.OutputContent
}

///|
pub impl @ports.OutputPort for ShapeProbe with fn present(self, content) {
  let _ = self
  let _ = content
  ()
}

///|
pub impl @ports.OutputPort for ShapeProbe with fn interrupt(self, stream_id) {
  let _ = self
  let _ = stream_id
  ()
}

///|
pub impl @ports.OutputPort for ShapeProbe with fn close(self) {
  let _ = self
  ()
}

///|
pub impl @ports.OutputPort for ShapeProbe with fn next_event(self) {
  let _ = self
  None
}

///|
pub impl @ports.OutputPort for ShapeProbe with fn capability(_self) {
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
        chunk_duration_ms: Some(100),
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
test "an output part declares output capabilities and events" {
  let probe = ShapeProbe::{ queued: Ref([]), content: sample_content(), }
  let port : &@ports.OutputPort = probe as &@ports.OutputPort
  let capability = port.capability()
  assert_eq(capability.direction, @ports.Direction::Output)
  assert_eq(capability.modality, @ports.Modality::Voice)
  assert_true(capability.supports_live_pipeline())
  assert_eq(probe.queued.val.length(), 0)
  assert_eq(
    probe.content.kind,
    @ports.OutputKind::Announcement(@ports.AnnouncementKind::Progress),
  )
}
