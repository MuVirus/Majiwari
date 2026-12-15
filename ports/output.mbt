///|
/// What an announcement is about.
///
/// The distinction is semantic: progress, result and plan are different kinds
/// of content, not different wordings.
#derive(Eq, Debug)
pub(all) enum AnnouncementKind {
  /// Work is still in flight.
  Progress
  /// Work reached a terminal outcome.
  Result
  /// An outline or plan is available.
  Plan
}

///|
/// The kind of semantic content one output part is asked to present.
#derive(Eq, Debug)
pub(all) enum OutputKind {
  /// A reply from the assistant.
  AssistantReply
  /// A typed announcement from livesched.
  Announcement(AnnouncementKind)
  /// A structured state or event payload.
  StructuredEvent
  /// A hint about what action is available or being taken.
  ActionHint
}

///|
/// How urgent one content item is relative to other output.
///
/// The presenter compares ranks when deciding which source may stay on the
/// air; a higher rank can preempt an interruptible lower-ranked source.
#derive(Eq, Debug)
pub(all) enum OutputPriority {
  Low
  Normal
  High
}

///|
/// Numeric rank used for arbitration, ordered Low < Normal < High.
pub fn OutputPriority::rank(self : OutputPriority) -> Int32 {
  match self {
    Low => 0
    Normal => 1
    High => 2
  }
}

///|
/// How long a content item's output is expected to live.
#derive(Eq, Debug)
pub(all) enum OutputLifecycle {
  /// Bound to the response turn; an interrupt drops it.
  TurnBound
  /// Replaceable snapshot state.
  Replaceable
  /// Kept until explicitly cleared.
  Persistent
}

///|
/// The body of one content item: text or a structured payload.
///
/// Structured payloads are carried as an opaque string so the port stays
/// vendor-neutral and does not depend on a JSON type.
#derive(Eq, Debug)
pub(all) enum OutputPayload {
  Text(String)
  Structured(String)
}

///|
/// Semantic content that one or more output parts present to the user.
///
/// This describes *what* to express, never audio chunks or wire events. The
/// presenter and the output parts decide *how* to present it.
#derive(Eq, Debug)
pub(all) struct OutputContent {
  kind : OutputKind
  /// Logical output stream this content belongs to.
  stream_id : String
  /// Conversation turn the content belongs to.
  turn_id : String
  payload : OutputPayload
  priority : OutputPriority
  lifecycle : OutputLifecycle
  /// Related task, goal or permission identifier, when one applies.
  task_id : String?
  goal_id : String?
  permission_id : String?
  /// BCP-47 language tag, when known.
  language : String?
  /// Whether a newer source or an interrupt may cancel this output.
  interruptible : Bool
}

///|
/// One incremental piece produced by an output part.
#derive(Eq, Debug)
pub(all) enum OutputDelta {
  /// A chunk of audio with its explicit format.
  Audio(data~ : String, format~ : AudioFormat)
  /// A piece of text, such as a partial transcript or subtitle delta.
  Text(text~ : String)
  /// A structured payload delta.
  Structured(data~ : String)
}

///|
/// One event produced by an output part.
///
/// These types never cross into `protocol/`: the presentation layer reads
/// them and maps them onto the existing northbound events.
#derive(Eq, Debug)
pub(all) enum OutputEvent {
  /// An incremental piece of a stream.
  Delta(
    stream_id~ : String,
    turn_id~ : String,
    sequence~ : Int32,
    delta~ : OutputDelta,
  )
  /// The stream finished, optionally carrying its final text.
  Done(stream_id~ : String, turn_id~ : String, final_text~ : String?)
  /// The stream was cancelled, for example by an interrupt.
  Cancelled(stream_id~ : String, turn_id~ : String, reason~ : String)
  /// The part failed. `code` is a stable internal token, not a northbound
  /// error code; the presentation layer maps it onto the wire.
  Failed(
    stream_id~ : String,
    turn_id~ : String,
    code~ : String,
    message~ : String,
    retryable~ : Bool,
  )
}

///|
/// An output part behind the presentation layer.
///
/// It receives semantic content, emits internal `OutputEvent`s, and declares
/// what it can present in the same capability domain as input parts. It never
/// produces a `ServerEvent`; mapping onto the wire is the presentation layer's
/// job.
pub(open) trait OutputPort {
  /// Send semantic content to this part for presentation.
  async fn present(Self, content : OutputContent) -> Unit

  /// Cancel the stream being presented. An empty `stream_id` cancels every
  /// stream this part owns; a non-empty id cancels only that stream and is a
  /// no-op when it is not the part's active stream.
  async fn interrupt(Self, stream_id : String) -> Unit

  /// Release resources. Safe to call more than once.
  async fn close(Self) -> Unit

  /// Return the next output event, or `None` when the part has no further
  /// event to deliver.
  async fn next_event(Self) -> OutputEvent?

  /// What this part can present.
  fn capability(Self) -> Capability
}

///|
/// True when the output content may be cancelled by a newer stream or an
/// interrupt.
pub fn OutputContent::is_interruptible(self : OutputContent) -> Bool {
  self.interruptible
}
