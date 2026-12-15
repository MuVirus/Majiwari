///|
/// One piece of semantic input content, independent of how it was captured.
///
/// A transcript from a realtime model, an ASR stream, a sign-language adapter
/// or a typed-text source all arrive at the scheduler as this one shape. It
/// carries only text and metadata; media payloads never cross this boundary.
/// Fields that a producer does not know stay absent or empty rather than being
/// guessed.
#derive(Eq, Debug)
pub(all) struct SemanticEvent {
  /// The recognized or supplied content.
  text : String
  /// True for the final content of the utterance or segment; false for a
  /// partial one that a later event may replace.
  is_final : Bool
  /// Start time in milliseconds from the start of the stream, when known.
  start_ms : Int32?
  /// End time in milliseconds from the start of the stream, when known.
  end_ms : Int32?
  /// Confidence percentage in 0..100, when the producer reports one.
  confidence : Int32?
  /// Which modality produced the content.
  modality : Modality
  /// Logical input stream this content belongs to; "" when not tracked.
  stream_id : String
  /// Conversation turn this content belongs to; "" when not tracked.
  turn_id : String
  /// Speaker role, such as `user` or `assistant`; "" when not applicable.
  role : String
}

///|
/// Build a semantic event from transcript content.
///
/// The defaults describe a final or partial user speech transcript; a caller
/// with timestamps, confidence, identifiers or another modality supplies them
/// explicitly.
pub fn SemanticEvent::transcript(
  text : String,
  is_final : Bool,
  start_ms~ : Int32? = None,
  end_ms~ : Int32? = None,
  confidence~ : Int32? = None,
  modality~ : Modality = Modality::Voice,
  stream_id~ : String = "",
  turn_id~ : String = "",
  role~ : String = "user",
) -> SemanticEvent {
  {
    text,
    is_final,
    start_ms,
    end_ms,
    confidence,
    modality,
    stream_id,
    turn_id,
    role,
  }
}

///|
/// Lift a recognized speech fragment into the shared semantic event shape,
/// keeping its text, boundary flag, timings and confidence.
pub fn SemanticEvent::from_asr(
  transcript : AsrTranscript,
  modality~ : Modality = Modality::Voice,
  stream_id~ : String = "",
  turn_id~ : String = "",
  role~ : String = "user",
) -> SemanticEvent {
  {
    text: transcript.text,
    is_final: transcript.is_final,
    start_ms: transcript.start_ms,
    end_ms: transcript.end_ms,
    confidence: transcript.confidence,
    modality,
    stream_id,
    turn_id,
    role,
  }
}
