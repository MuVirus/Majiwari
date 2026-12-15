///|
/// One recognized fragment of speech.
///
/// A partial result may be replaced by a later one; a final result may not.
/// `start_ms` and `end_ms` are milliseconds from the start of the stream and
/// are absent when the upstream reports no timings. `confidence` is a
/// percentage in 0..100 and is absent when the upstream reports no score.
#derive(Eq, Debug)
pub(all) struct AsrTranscript {
  text : String
  /// True for the final transcript of an utterance; false for a partial one.
  is_final : Bool
  start_ms : Int32?
  end_ms : Int32?
  confidence : Int32?
}

///|
/// One event from a recognition session.
#derive(Eq, Debug)
pub(all) enum AsrEvent {
  /// The upstream detected the start of an utterance.
  ///
  /// This is the server-VAD barge-in signal: speech began while the session
  /// may still be playing a reply. It carries no text yet; partials follow.
  SpeechStarted
  /// A partial or final transcript.
  Transcript(AsrTranscript)
  /// The upstream failed. `code` is a stable internal token and never a
  /// northbound error code; `retryable` tells the caller whether repeating the
  /// request could succeed.
  Failed(code~ : String, message~ : String, retryable~ : Bool)
}

///|
pub extend AsrEvent with Eq::{not_equal, equal}

///|
pub extend AsrEvent with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// A live speech-recognition session.
///
/// One instance serves one session. The gateway owns the lifecycle and talks
/// to the upstream only through this trait; `asr/` implements it. Neither
/// package imports the other, so vendor wire details cannot leak into the
/// gateway.
pub(open) trait AsrPort {
  /// Append base64 audio to the current recognition stream.
  async fn send_audio(Self, data : String) -> Unit

  /// Close the current utterance and discard every late result.
  ///
  /// The stream stays open, so speech that is already in flight keeps being
  /// recognized in the next utterance.
  async fn interrupt(Self) -> Unit

  /// Close the upstream connection. Safe to call more than once.
  async fn close(Self) -> Unit

  /// Block until the next event.
  ///
  /// `None` means the upstream closed and no further events will arrive.
  /// Upstream failures arrive as `AsrEvent::Failed`, not as `None`.
  async fn next_event(Self) -> AsrEvent?

  /// What this session reads and reports.
  fn capability(Self) -> Capability
}
