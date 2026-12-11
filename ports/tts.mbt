///|
/// One chunk of synthesized audio.
#derive(Eq, Debug)
pub(all) struct TtsChunk {
  /// Base64 payload of the chunk.
  data : String
  /// The format of this chunk. It does not change inside one session.
  format : AudioFormat
}

///|
/// One event from a synthesis session.
#derive(Eq, Debug)
pub(all) enum TtsEvent {
  /// A chunk of audio.
  Audio(TtsChunk)
  /// The current synthesis request is finished. The next request may start.
  Completed
  /// The upstream failed. `code` is a stable internal token and never a
  /// northbound error code; `retryable` tells the caller whether repeating the
  /// request could succeed.
  Failed(code~ : String, message~ : String, retryable~ : Bool)
}

///|
pub extend TtsEvent with Eq::{not_equal, equal}

///|
pub extend TtsEvent with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// A live speech-synthesis session.
///
/// One instance serves one session. The gateway owns the lifecycle and talks
/// to the upstream only through this trait; `tts/` implements it. Neither
/// package imports the other, so vendor wire details cannot leak into the
/// gateway.
pub(open) trait TtsPort {
  /// Append text to the synthesis buffer.
  async fn send_text(Self, text : String) -> Unit

  /// Ask the upstream to synthesize what is buffered now.
  ///
  /// Adapters whose upstream decides by itself may treat this as a hint: the
  /// port does not say who cuts the text into speakable pieces.
  async fn commit(Self) -> Unit

  /// Drop the buffered text and stop the audio in flight.
  async fn interrupt(Self) -> Unit

  /// Close the upstream connection. Safe to call more than once.
  async fn close(Self) -> Unit

  /// Block until the next event.
  ///
  /// `None` means the upstream closed and no further events will arrive.
  /// Upstream failures arrive as `TtsEvent::Failed`, not as `None`.
  async fn next_event(Self) -> TtsEvent?

  /// What this session reads and writes.
  fn capability(Self) -> ModelCapability
}
