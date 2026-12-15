///|
/// Map one internal output event onto the existing northbound wire event.
///
/// The wire shapes are unchanged: audio deltas stay `audio.delta`, text
/// deltas and final text stay `transcript.partial` / `transcript.final`, a
/// cancellation stays `playback.clear`, and a failure maps onto `error`.
/// `None` means the event has no northbound representation (for example a
/// structured delta that is carried by a structured wire event elsewhere).
pub fn map_output_event(
  session_id : String,
  event : @ports.OutputEvent,
  role~ : String = "assistant",
) -> @protocol.ServerEvent? {
  match event {
    @ports.OutputEvent::Delta(delta~, ..) =>
      match delta {
        @ports.OutputDelta::Audio(data~, format~) =>
          Some(
            @protocol.ServerEvent::AudioDelta(
              session_id~,
              data~,
              format=format.encoding,
              sample_rate=format.sample_rate,
              channels=format.channels,
            ),
          )
        @ports.OutputDelta::Text(text~) =>
          Some(
            @protocol.ServerEvent::TranscriptPartial(session_id~, role~, text~),
          )
        @ports.OutputDelta::Structured(_) => None
      }
    @ports.OutputEvent::Done(final_text~, ..) =>
      match final_text {
        Some(text) =>
          Some(
            @protocol.ServerEvent::TranscriptFinal(session_id~, role~, text~),
          )
        None => None
      }
    @ports.OutputEvent::Cancelled(reason~, ..) =>
      Some(@protocol.ServerEvent::PlaybackClear(session_id~, reason~))
    @ports.OutputEvent::Failed(code~, message~, retryable~, ..) =>
      Some(
        @protocol.ServerEvent::Error(
          code=@protocol.ErrorCode::from_code(code),
          message~,
          retryable~,
        ),
      )
  }
}
