///|
/// Output part that presents semantic text as text events (for transcripts,
/// text replies and subtitles).
///
/// Each text payload is queued as one text delta followed by a terminal `Done`
/// carrying the same final text, so the presenter maps it onto
/// `transcript.partial` / `transcript.final` with the assistant role.
pub struct TextOutputPart {
  pending : Ref[Array[@ports.OutputEvent]]
  sequence : Ref[Int32]
  closed : Ref[Bool]
}

///|
pub fn TextOutputPart::new() -> TextOutputPart {
  { pending: Ref([]), sequence: Ref(0), closed: Ref(false), }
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
pub impl @ports.OutputPort for TextOutputPart with fn present(self, content) {
  if self.closed.val {
    return
  }
  match content.payload {
    @ports.OutputPayload::Text(text) => {
      let seq = self.sequence.val
      self.sequence.val = seq + 1
      self.pending.val.push(
        @ports.OutputEvent::Delta(
          stream_id=content.stream_id,
          turn_id=content.turn_id,
          sequence=seq,
          delta=@ports.OutputDelta::Text(text~),
        ),
      )
      self.pending.val.push(
        @ports.OutputEvent::Done(
          stream_id=content.stream_id,
          turn_id=content.turn_id,
          final_text=Some(text),
        ),
      )
    }
    // This part declares free-text output; structured content needs a part
    // that declares `OutputShape::Structured`.
    @ports.OutputPayload::Structured(_) => ()
  }
}

///|
pub impl @ports.OutputPort for TextOutputPart with fn interrupt(self, stream_id) {
  if stream_id == "" {
    self.pending.val = []
  } else {
    let kept : Array[@ports.OutputEvent] = []
    for event in self.pending.val {
      if output_event_stream_id(event) != stream_id {
        kept.push(event)
      }
    }
    self.pending.val = kept
  }
}

///|
pub impl @ports.OutputPort for TextOutputPart with fn close(self) {
  self.closed.val = true
  self.pending.val = []
}

///|
pub impl @ports.OutputPort for TextOutputPart with fn next_event(self) {
  if self.pending.val.is_empty() {
    None
  } else {
    Some(self.pending.val.remove(0))
  }
}

///|
/// What this part can present.
///
/// It is a non-media, free-text output part that streams and is interruptible.
/// `supports_subtitles` and `renderable` are true because its text output can
/// be rendered as captions, so one capability matches both the `Text` and
/// `Subtitles` presentation forms. No input media is read and no media format
/// is written, so both media formats are absent.
pub fn text_output_capability() -> @ports.Capability {
  {
    direction: @ports.Direction::Output,
    modality: @ports.Modality::Text,
    streaming: { enabled: true, incremental: true, },
    tools: false,
    interruptible: true,
    input_format: None,
    output_format: None,
    interim_results: false,
    vad_owner: @ports.VadOwner::NoVad,
    vad_preset: None,
    timestamps: @ports.TimestampGranularity::NoTimestamps,
    cumulative_replace: false,
    supports_subtitles: true,
    output_shape: @ports.OutputShape::FreeText,
    supports_annotations: false,
    renderable: true,
  }
}

///|
pub impl @ports.OutputPort for TextOutputPart with fn capability(_self) {
  text_output_capability()
}
