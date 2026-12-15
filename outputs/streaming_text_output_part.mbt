///|
/// Output part that streams one reply as cumulative transcript partials.
///
/// Unlike `TextOutputPart`, which treats each content item as a complete
/// fragment, this part accumulates incremental `Text` payloads on one stream:
/// every `present` emits a `Delta` carrying the text accumulated so far (the
/// northbound `transcript.partial` contract is cumulative replacement), and a
/// single terminal `Done` with the full reply is emitted when `finish` is
/// called. One reply therefore produces many partials and exactly one final.
pub struct StreamingTextOutputPart {
  pending : Ref[Array[@ports.OutputEvent]]
  text : Ref[String]
  stream_id : Ref[String]
  turn_id : Ref[String]
  sequence : Ref[Int32]
  closed : Ref[Bool]
}

///|
pub fn StreamingTextOutputPart::new() -> StreamingTextOutputPart {
  {
    pending: Ref([]),
    text: Ref(""),
    stream_id: Ref(""),
    turn_id: Ref(""),
    sequence: Ref(0),
    closed: Ref(false),
  }
}

///|
/// Finish the current stream and queue the single final transcript.
///
/// A no-op when the stream has no accumulated text or is not the active one,
/// so calling it twice cannot duplicate the final.
pub fn StreamingTextOutputPart::finish(
  self : StreamingTextOutputPart,
  stream_id : String,
  turn_id : String,
) -> Unit {
  if self.closed.val {
    return
  }
  if self.stream_id.val != stream_id || self.text.val == "" {
    return
  }
  self.pending.val.push(
    @ports.OutputEvent::Done(
      stream_id~,
      turn_id~,
      final_text=Some(self.text.val),
    ),
  )
  self.text.val = ""
}

///|
/// The reply accumulated so far on this part's current stream.
pub fn StreamingTextOutputPart::accumulated_text(
  self : StreamingTextOutputPart,
) -> String {
  self.text.val
}

///|
pub impl @ports.OutputPort for StreamingTextOutputPart with fn present(
  self,
  content,
) {
  if self.closed.val {
    return
  }
  match content.payload {
    @ports.OutputPayload::Text(text) => {
      if self.stream_id.val != content.stream_id {
        self.sequence.val = 0
        self.text.val = ""
        self.stream_id.val = content.stream_id
      }
      self.turn_id.val = content.turn_id
      self.text.val = self.text.val + text
      let seq = self.sequence.val
      self.sequence.val = seq + 1
      self.pending.val.push(
        @ports.OutputEvent::Delta(
          stream_id=self.stream_id.val,
          turn_id=self.turn_id.val,
          sequence=seq,
          delta=@ports.OutputDelta::Text(text=self.text.val),
        ),
      )
    }
    @ports.OutputPayload::Structured(_) => ()
  }
}

///|
pub impl @ports.OutputPort for StreamingTextOutputPart with fn interrupt(
  self,
  stream_id,
) {
  if stream_id == "" {
    self.pending.val = []
    self.text.val = ""
    self.stream_id.val = ""
    self.turn_id.val = ""
  } else {
    let kept : Array[@ports.OutputEvent] = []
    for event in self.pending.val {
      if output_event_stream_id(event) != stream_id {
        kept.push(event)
      }
    }
    self.pending.val = kept
    if self.stream_id.val == stream_id {
      self.text.val = ""
      self.stream_id.val = ""
      self.turn_id.val = ""
    }
  }
}

///|
pub impl @ports.OutputPort for StreamingTextOutputPart with fn close(self) {
  self.closed.val = true
  self.pending.val = []
  self.text.val = ""
  self.stream_id.val = ""
  self.turn_id.val = ""
}

///|
pub impl @ports.OutputPort for StreamingTextOutputPart with fn next_event(self) {
  if self.pending.val.is_empty() {
    None
  } else {
    Some(self.pending.val.remove(0))
  }
}

///|
pub impl @ports.OutputPort for StreamingTextOutputPart with fn capability(_self) {
  text_output_capability()
}
