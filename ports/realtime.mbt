///|
/// A provider failure already translated into contract terms.
///
/// The gateway only needs these three fields; it never inspects provider error
/// shapes. Adapters build this from their own error type.
#derive(Eq, Debug)
pub(all) struct ProviderFailure {
  code : @protocol.ErrorCode
  message : String
  retryable : Bool
}

///|
pub extend ProviderFailure with Eq::{not_equal, equal}

///|
pub extend ProviderFailure with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One item read from the upstream session.
///
/// Most events are forwarded to the client unchanged. A `ToolCall` is not a
/// northbound event: the gateway decides whether to delegate it to a backend
/// and answers with `send_tool_result`.
#derive(Eq, Debug)
pub(all) enum RealtimeEvent {
  Forward(event~ : @protocol.ServerEvent)
  ToolCall(call_id~ : String, name~ : String, arguments~ : String)
}

///|
pub extend RealtimeEvent with Eq::{not_equal, equal}

///|
pub extend RealtimeEvent with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// A live upstream realtime session.
///
/// `gateway/` owns client connections and session lifecycle; it talks to the
/// upstream only through this trait. `realtime/` implements it. Neither package
/// imports the other, so provider wire details cannot leak into the gateway.
pub(open) trait RealtimeProvider {
  /// Append base64 PCM16 audio to the current input turn.
  async fn send_audio(Self, data : String) -> Unit

  /// Send a text turn.
  async fn send_text(Self, text : String) -> Unit

  /// Cancel the in-flight response and discard buffered input.
  async fn interrupt(Self) -> Unit

  /// Launch any background pumps this provider needs inside `group`.
  ///
  /// Pull-based providers need no hook and keep the default no-op. A provider
  /// that owns pumps (for example the segmented pipeline) starts them here so
  /// they belong to the session task group and stop when it ends or the
  /// provider closes.
  fn start(Self, @async.TaskGroup) -> Unit = _

  /// Close the upstream connection. Safe to call more than once.
  async fn close(Self) -> Unit

  /// Block until the next normalized event.
  ///
  /// `None` means the upstream closed and no further events will arrive.
  /// Upstream failures arrive as `Forward(ServerEvent::Error)`, not as `None`.
  async fn next_event(Self) -> RealtimeEvent?

  /// Answer a `ToolCall` so the model can continue the turn.
  ///
  /// `continue_turn = false` records the result without asking the model to
  /// speak, which is what an interrupted turn needs: the user asked for
  /// silence, so a late tool result must not start a new response.
  async fn send_tool_result(
    Self,
    call_id : String,
    output : String,
    continue_turn : Bool,
  ) -> Unit

  /// Inject the final result of a background task and ask the model to speak
  /// it in a new turn.
  ///
  /// This is separate from `send_tool_result` because `delegate_task` answers
  /// the tool call with an acceptance receipt immediately; the result arrives
  /// later, after the model has already confirmed that work started.
  async fn send_background_result(Self, text : String) -> Unit

  /// Append an internal note to the conversation without starting a response.
  ///
  /// The model sees the note on its next turn, but nothing is spoken now. Plan
  /// readiness uses this so the user does not hear "the plan is ready" unless
  /// they ask; progress and results still go through
  /// `send_background_result`.
  async fn inject_context(Self, text : String) -> Unit

  /// Sample rate the upstream expects for client audio.
  fn input_sample_rate(Self) -> Int32

  /// Sample rate the upstream produces for client playback.
  fn output_sample_rate(Self) -> Int32

  /// What this session reads and writes, and how it behaves.
  ///
  /// Declared in the same capability domain as `AsrPort` and `TtsPort`, so the
  /// core can compare a realtime model with a segmented pipeline without
  /// knowing the vendor.
  fn capability(Self) -> Capability
}

///|
/// Default: no background pumps to start.
impl RealtimeProvider with fn start(_self, _group) {
  ()
}
