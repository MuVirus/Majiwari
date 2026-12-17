///|
/// One ordered item produced by the built-in realtime part.
///
/// Realtime output events (audio, transcripts, playback clear, errors) go
/// through the internal `OutputEvent` model. Any other normalized state event
/// a pass-through provider forwards stays a passthrough item so the existing
/// wire behavior is preserved without putting protocol types into `ports/`.
pub(all) enum AdapterItem {
  Output(@ports.OutputEvent)
  Passthrough(@protocol.ServerEvent)
}

///|
/// The built-in output part for a pass-through realtime provider.
///
/// `RealtimeProvider` keeps its contract: it is still an audio-in, event-out
/// live session. This adapter wraps it as an `OutputPort` so its forwarded
/// events enter the same presentation outlet as every other output part.
/// Tool calls are not output: the provider pump keeps handling them directly.
pub struct BuiltinRealtimeOutput {
  provider : &@ports.RealtimeProvider
  /// Logical stream id this adapter owns.
  stream_id : String
  pending : Ref[Array[AdapterItem]]
  closed : Ref[Bool]
}

///|
pub fn BuiltinRealtimeOutput::new(
  provider : &@ports.RealtimeProvider,
  stream_id~ : String = "builtin-realtime",
) -> BuiltinRealtimeOutput {
  { provider, stream_id, pending: Ref([]), closed: Ref(false), }
}

///|
/// The logical output stream this adapter owns, so content presented through
/// the same outlet can align with the stream its forwarded events carry.
pub fn BuiltinRealtimeOutput::stream_id(self : BuiltinRealtimeOutput) -> String {
  self.stream_id
}

///|
/// Translate one forwarded provider event into an internal output event.
pub fn BuiltinRealtimeOutput::translate(
  stream_id : String,
  event : @protocol.ServerEvent,
) -> @ports.OutputEvent? {
  match event {
    @protocol.ServerEvent::AudioDelta(
      data~,
      format~,
      sample_rate~,
      channels~,
      ..
    ) =>
      Some(
        @ports.OutputEvent::Delta(
          stream_id~,
          turn_id="",
          sequence=0,
          delta=@ports.OutputDelta::Audio(data~, format={
            sample_rate,
            channels,
            encoding: format,
            chunk_duration_ms: None,
          }),
        ),
      )
    @protocol.ServerEvent::TranscriptPartial(role~, text~, ..) =>
      if role == "assistant" {
        Some(
          @ports.OutputEvent::Delta(
            stream_id~,
            turn_id="",
            sequence=0,
            delta=@ports.OutputDelta::Text(text~),
          ),
        )
      } else {
        // User transcripts are input-side semantics: pass them through with
        // their role intact instead of turning them into assistant output.
        None
      }
    @protocol.ServerEvent::TranscriptFinal(role~, text~, ..) =>
      if role == "assistant" {
        Some(
          @ports.OutputEvent::Done(
            stream_id~,
            turn_id="",
            final_text=Some(text),
          ),
        )
      } else {
        None
      }
    @protocol.ServerEvent::PlaybackClear(reason~, ..) =>
      Some(@ports.OutputEvent::Cancelled(stream_id="", turn_id="", reason~))
    @protocol.ServerEvent::Error(code~, message~, retryable~) =>
      Some(
        @ports.OutputEvent::Failed(
          stream_id~,
          turn_id="",
          code=code.to_code(),
          message~,
          retryable~,
        ),
      )
    _ => None
  }
}

///|
/// Feed one forwarded event from the provider pump into this part.
///
/// The event is translated immediately and queued for `next_event`, so the
/// provider pump can drain this part through the presentation layer without
/// changing the `RealtimeProvider` contract.
pub fn BuiltinRealtimeOutput::feed_forward(
  self : BuiltinRealtimeOutput,
  event : @protocol.ServerEvent,
) -> Unit {
  match BuiltinRealtimeOutput::translate(self.stream_id, event) {
    Some(output) => self.pending.val.push(AdapterItem::Output(output))
    None => self.pending.val.push(AdapterItem::Passthrough(event))
  }
}

///|
/// Pop the next ordered adapter item, whether it is an output event or a
/// passthrough state event.
pub fn BuiltinRealtimeOutput::next_item(
  self : BuiltinRealtimeOutput,
) -> AdapterItem? {
  if self.pending.val.is_empty() {
    None
  } else {
    Some(self.pending.val.remove(0))
  }
}

///|
pub impl @ports.OutputPort for BuiltinRealtimeOutput with fn present(
  self,
  content,
) {
  // Progress and result announcements are spoken by the realtime model in a
  // new turn. A plan is context only and is injected by the gateway's plan
  // branch, never presented here. Under a pass-through realtime model the
  // assistant's own reply is generated upstream, so other kinds are a no-op.
  match content.kind {
    @ports.OutputKind::Announcement(kind) =>
      match kind {
        @ports.AnnouncementKind::Progress | @ports.AnnouncementKind::Result =>
          match content.payload {
            @ports.OutputPayload::Text(text) =>
              self.provider.send_background_result(text)
            @ports.OutputPayload::Structured(_) => ()
          }
        @ports.AnnouncementKind::Plan => ()
      }
    _ => ()
  }
}

///|
pub impl @ports.OutputPort for BuiltinRealtimeOutput with fn interrupt(
  self,
  stream_id,
) {
  if stream_id == "" || stream_id == self.stream_id {
    self.pending.val = []
    self.provider.interrupt()
  }
}

///|
pub impl @ports.OutputPort for BuiltinRealtimeOutput with fn close(self) {
  self.closed.val = true
  self.provider.close()
}

///|
pub impl @ports.OutputPort for BuiltinRealtimeOutput with fn next_event(self) {
  if self.pending.val.is_empty() {
    None
  } else {
    match self.pending.val[0] {
      AdapterItem::Output(event) => {
        let _ = self.pending.val.remove(0)
        Some(event)
      }
      // Passthrough state events are drained through `presenter.drain_adapter`.
      AdapterItem::Passthrough(_) => None
    }
  }
}

///|
pub impl @ports.OutputPort for BuiltinRealtimeOutput with fn capability(self) {
  self.provider.capability()
}
