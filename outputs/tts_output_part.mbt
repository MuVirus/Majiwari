///|
/// Output part that synthesizes semantic content through a `TtsPort`.
///
/// It wraps one live TTS session as a pluggable output part: `present`
/// buffers incremental text and commits it to the synthesis port only at
/// sentence boundaries, so the upstream synthesizes whole sentences instead
/// of one prosody-broken response per delta; `flush` commits the buffered
/// tail at the end of a reply, `next_event` maps the port's
/// audio/completion/failure events onto internal `OutputEvent`s, and
/// `interrupt` cancels the active stream through the port while dropping
/// buffered text and any late event that still belongs to it.
pub struct TtsOutputPart {
  tts : &@ports.TtsPort
  /// Logical stream id of the content currently owned by this part. Empty
  /// means no stream is on the air (before any content or after an interrupt).
  stream_id : Ref[String]
  turn_id : Ref[String]
  sequence : Ref[Int32]
  /// Text accumulated since the last sentence boundary, not yet sent.
  buffered : Ref[String]
  /// Synthesis responses committed but not yet completed.
  pending : Ref[Int32]
  closed : Ref[Bool]
}

///|
pub fn TtsOutputPart::new(tts : &@ports.TtsPort) -> TtsOutputPart {
  {
    tts,
    stream_id: Ref(""),
    turn_id: Ref(""),
    sequence: Ref(0),
    buffered: Ref(""),
    pending: Ref(0),
    closed: Ref(false),
  }
}

///|
/// Sentence-closing punctuation. Pauses inside a sentence (commas,
/// enumeration commas) stay inside the buffered text; only these characters
/// end a synthesis unit.
fn is_sentence_end(ch : Char) -> Bool {
  ch == '。' ||
  ch == '！' ||
  ch == '？' ||
  ch == '；' ||
  ch == '…' ||
  ch == '!' ||
  ch == '?' ||
  ch == ';' ||
  ch == '\n'
}

///|
fn is_ascii_space(ch : Char) -> Bool {
  ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n'
}

///|
/// How many characters may stay buffered without any sentence punctuation
/// before the part commits them anyway; it bounds the wait before speech
/// starts for replies that never hit a boundary.
let tts_sentence_flush_limit : Int32 = 120

///|
/// Send one synthesis unit and count it as pending until it completes.
async fn TtsOutputPart::commit_text(
  self : TtsOutputPart,
  text : String,
) -> Unit {
  if text == "" {
    return
  }
  self.tts.send_text(text)
  self.tts.commit()
  self.pending.val = self.pending.val + 1
}

///|
/// Commit every complete sentence in the buffer and keep the tail buffered.
///
/// An ASCII period only closes a sentence before whitespace, so decimals
/// such as `3.14` stay in one unit while `Done. Next` splits after `Done.`.
/// A run longer than the flush limit without any punctuation is committed
/// whole to bound the delay.
async fn TtsOutputPart::commit_sentences(self : TtsOutputPart) -> Unit {
  let buffered = self.buffered.val
  if buffered == "" {
    return
  }
  let mut sentence = StringBuilder()
  let mut after_period = false
  for ch in buffered.iter() {
    if after_period {
      after_period = false
      if is_ascii_space(ch) {
        // The ASCII period closed a sentence; the whitespace that proves it
        // belongs to neither unit.
        self.commit_text(sentence.to_string())
        sentence = StringBuilder()
        continue
      }
    }
    sentence.write_char(ch)
    if is_sentence_end(ch) {
      self.commit_text(sentence.to_string())
      sentence = StringBuilder()
    } else if ch == '.' {
      after_period = true
    }
  }
  let tail = sentence.to_string()
  if tail != "" && tail.length() >= tts_sentence_flush_limit {
    self.commit_text(tail)
    self.buffered.val = ""
  } else {
    self.buffered.val = tail
  }
}

///|
/// Commit the text still buffered at the end of a reply. The caller invokes
/// it once the reply's stream is complete; buffered text of other streams
/// and text after an interrupt stays dropped.
pub async fn TtsOutputPart::flush(
  self : TtsOutputPart,
  stream_id : String,
) -> Unit {
  if self.closed.val {
    return
  }
  if self.stream_id.val != stream_id || self.buffered.val == "" {
    return
  }
  let text = self.buffered.val
  self.buffered.val = ""
  self.commit_text(text)
}

///|
/// Synthesis responses committed but not yet completed. Buffered text does
/// not count: it can still be dropped by an interrupt without a sound.
pub fn TtsOutputPart::pending(self : TtsOutputPart) -> Int32 {
  self.pending.val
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
        self.buffered.val = ""
      }
      self.stream_id.val = content.stream_id
      self.turn_id.val = content.turn_id
      self.buffered.val = self.buffered.val + text
      self.commit_sentences()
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
    self.buffered.val = ""
    self.pending.val = 0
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
  self.buffered.val = ""
  self.pending.val = 0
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
            @ports.TtsEvent::Completed => {
              if self.pending.val > 0 {
                self.pending.val = self.pending.val - 1
              }
              return Some(
                @ports.OutputEvent::Done(stream_id~, turn_id~, final_text=None),
              )
            }
            @ports.TtsEvent::Failed(code~, message~, retryable~) => {
              self.pending.val = 0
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
  }
  None
}

///|
pub impl @ports.OutputPort for TtsOutputPart with fn capability(self) {
  self.tts.capability()
}
