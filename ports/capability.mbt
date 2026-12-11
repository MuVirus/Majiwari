///|
/// The modality a model reads or writes.
#derive(Eq, Debug)
pub(all) enum Modality {
  /// Speech in or speech out.
  Voice
  /// Plain text.
  Text
  /// Still images.
  Image
  /// Moving images.
  Video
  /// Sign language glosses.
  Sign
}

///|
/// Who decides where an utterance ends.
///
/// `Server` means the upstream runs its own voice-activity detection and
/// closes the turn for us; `Local` means this side detects the boundary and
/// commits it; `NoVad` means nobody detects it and the turn is closed
/// explicitly.
#derive(Eq, Debug)
pub(all) enum VadOwner {
  Server
  Local
  NoVad
}

///|
/// How precise the reported timings are.
#derive(Eq, Debug)
pub(all) enum TimestampGranularity {
  /// The model reports no timings.
  NoTimestamps
  /// One timestamp per sentence.
  Sentence
  /// One timestamp per word.
  Word
}

///|
/// The audio shape a model reads or writes.
///
/// Nothing here is inferred: the sample rate, the channel count and the
/// encoding of every chunk are named, never guessed from the payload.
#derive(Eq, Debug)
pub(all) struct AudioFormat {
  sample_rate : Int32
  channels : Int32
  /// Wire encoding of the payload, such as `pcm16` or `opus`.
  encoding : String
  /// Nominal duration of one chunk in milliseconds, when the upstream fixes one.
  chunk_duration_ms : Int32?
}

///|
/// Whether a model speaks a live protocol and whether its output arrives in
/// pieces.
#derive(Eq, Debug)
pub(all) struct Streaming {
  /// The model keeps a connection open instead of answering one request at a
  /// time.
  enabled : Bool
  /// Output arrives in pieces the caller can consume as they arrive.
  incremental : Bool
}

///|
/// What one model can do.
///
/// This is the capability domain an adapter declares about itself: the gateway
/// reads it to choose a pipeline and never asks for a vendor name. Fields that
/// do not apply to a model are absent or false rather than guessed.
#derive(Eq, Debug)
pub(all) struct ModelCapability {
  modality : Modality
  streaming : Streaming
  /// The model reports partial results while it is still listening.
  interim_results : Bool
  /// Who decides where an utterance ends.
  vad_owner : VadOwner
  /// Identifier of the upstream turn-detection preset, when one applies.
  vad_preset : String?
  /// How precise the reported timings are.
  timestamps : TimestampGranularity
  /// The model can call tools.
  tools : Bool
  /// Work in flight can be cancelled.
  interruptible : Bool
  /// The audio this model reads.
  input_format : AudioFormat?
  /// The audio this model writes.
  output_format : AudioFormat?
}

///|
/// True when the model can take part in a live pipeline: it streams, its
/// output arrives incrementally, and work in flight can be cancelled.
///
/// A model that answers one request at a time, or that cannot be interrupted,
/// cannot be a stage of the live voice pipeline.
pub fn ModelCapability::supports_live_pipeline(self : ModelCapability) -> Bool {
  self.streaming.enabled && self.streaming.incremental && self.interruptible
}

///|
/// True when the upstream closes the turn by itself.
pub fn VadOwner::is_upstream(self : VadOwner) -> Bool {
  match self {
    Server => true
    _ => false
  }
}
