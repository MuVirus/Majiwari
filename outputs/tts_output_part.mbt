///|
/// Output part that synthesizes semantic content through a `TtsPort`.
///
/// It wraps one live TTS session as a pluggable output part: `present` sends
/// text and commits it to the synthesis buffer, `next_event` maps the port's
/// audio/completion/failure events onto internal `OutputEvent`s, and
/// `interrupt` cancels the active stream through the port while dropping any
/// late event that still belongs to it.
pub struct TtsOutputPart {
  tts : &@ports.TtsPort
  /// Logical stream id of the content currently owned by this part. Empty
  /// means no stream is on the air (before any content or after an interrupt).
  stream_id : Ref[String]
  turn_id : Ref[String]
  sequence : Ref[Int32]
  closed : Ref[Bool]
}

///|
pub fn TtsOutputPart::new(tts : &@ports.TtsPort) -> TtsOutputPart {
  {
    tts,
    stream_id: Ref(""),
    turn_id: Ref(""),
    sequence: Ref(0),
    closed: Ref(false),
  }
}

///|
pub impl @ports.OutputPort for TtsOutputPart with fn present(self, content) {
  if self.closed.val {
    return
  }
  match content.payload {
    @ports.OutputPayload::Text(text) => {
      if self.stream_id.val != content.stream_id {
        self.sequence.val = 0
      }
      self.stream_id.val = content.stream_id
      self.turn_id.val = content.turn_id
      self.tts.send_text(text)
      self.tts.commit()
    }
    // A TTS part declares free-text output; opaque structured payloads are
    // not spoken and are left to a dedicated structured output part.
    @ports.OutputPayload::Structured(_) => ()
  }
}

///|
pub impl @ports.OutputPort for TtsOutputPart with fn interrupt(self, stream_id) {
  if self.closed.val {
    return
  }
  let active = self.stream_id.val
  if stream_id == "" || stream_id == active {
    self.stream_id.val = ""
    self.turn_id.val = ""
    self.tts.interrupt()
  }
}

///|
pub impl @ports.OutputPort for TtsOutputPart with fn close(self) {
  if self.closed.val {
    return
  }
  self.closed.val = true
  self.stream_id.val = ""
  self.turn_id.val = ""
  self.tts.close()
}

///|
pub impl @ports.OutputPort for TtsOutputPart with fn next_event(self) {
  if self.closed.val {
    return None
  }
  while true {
    match self.tts.next_event() {
      None => return None
      Some(event) =>
        if self.closed.val {
          return None
        } else {
          let stream_id = self.stream_id.val
          let turn_id = self.turn_id.val
          if stream_id == "" {
            // No stream owns the air: late events from an interrupted stream
            // are dropped instead of being re-attributed to the next content.
            continue
          }
          match event {
            @ports.TtsEvent::Audio(chunk) => {
              let seq = self.sequence.val
              self.sequence.val = seq + 1
              return Some(
                @ports.OutputEvent::Delta(
                  stream_id~,
                  turn_id~,
                  sequence=seq,
                  delta=@ports.OutputDelta::Audio(
                    data=chunk.data,
                    format=chunk.format,
                  ),
                ),
              )
            }
            @ports.TtsEvent::Completed =>
              return Some(
                @ports.OutputEvent::Done(stream_id~, turn_id~, final_text=None),
              )
            @ports.TtsEvent::Failed(code~, message~, retryable~) =>
              return Some(
                @ports.OutputEvent::Failed(
                  stream_id~,
                  turn_id~,
                  code~,
                  message~,
                  retryable~,
                ),
              )
          }
        }
    }
  }
  None
}

///|
pub impl @ports.OutputPort for TtsOutputPart with fn capability(self) {
  self.tts.capability()
}
