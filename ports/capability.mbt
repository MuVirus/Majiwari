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
/// Which side of a session a part serves.
#derive(Eq, Debug)
pub(all) enum Direction {
  /// Reads media or text into the session.
  Input
  /// Writes media or text out of the session.
  Output
  /// Reads and writes in one live session.
  Duplex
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
/// The image shape a model reads or writes.
///
/// Like audio, every field is explicit; nothing is inferred from the payload.
/// This type only reserves the shape until an image/video ADR is accepted.
#derive(Eq, Debug)
pub(all) struct ImageFormat {
  /// Wire encoding of the payload, such as `png` or `jpeg`.
  encoding : String
  width : Int32
  height : Int32
}

///|
/// The video shape a model reads or writes.
///
/// Like audio, every field is explicit; nothing is inferred from the payload.
/// This type only reserves the shape until a video transport/codec ADR is
/// accepted.
#derive(Eq, Debug)
pub(all) struct VideoFormat {
  /// Wire encoding of the payload, such as `h264` or `vp8`.
  encoding : String
  width : Int32
  height : Int32
  /// Frames per second.
  frame_rate : Double
}

///|
/// The media shape a model reads or writes.
///
/// Invariant 4 holds for every branch: formats are named, never inferred.
#derive(Eq, Debug)
pub(all) enum MediaFormat {
  Audio(AudioFormat)
  Image(ImageFormat)
  Video(VideoFormat)
}

///|
/// Whether output is free-form text or a structured payload.
#derive(Eq, Debug)
pub(all) enum OutputShape {
  /// Free-form natural-language text.
  FreeText
  /// Structured payload such as progress, results and action hints.
  Structured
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
/// What one capability declaration says about a part.
///
/// This is the capability domain an adapter declares about itself: the gateway
/// reads it to choose a pipeline and never asks for a vendor name. Fields that
/// do not apply to a model are absent or false rather than guessed.
///
/// `direction` says which side of a session the part serves. Fields marked
/// input-only are meaningful only when the part reads input; fields marked
/// output-only are meaningful only when it writes output. Storage is flat for
/// now so existing literals stay readable, but the groups are kept explicit.
#derive(Eq, Debug)
pub(all) struct Capability {
  /// Which side of a session this part serves.
  direction : Direction
  modality : Modality
  streaming : Streaming
  /// The model can call tools.
  tools : Bool
  /// Work in flight can be cancelled.
  interruptible : Bool
  /// The media this model reads. Absent when the part reads no media.
  input_format : MediaFormat?
  /// The media this model writes. Absent when the part writes no media.
  output_format : MediaFormat?
  // --- Input-only fields (meaningful when the part reads input) ---
  /// The model reports partial results while it is still listening.
  interim_results : Bool
  /// Who decides where an utterance ends.
  vad_owner : VadOwner
  /// Identifier of the upstream turn-detection preset, when one applies.
  vad_preset : String?
  /// How precise the reported timings are.
  timestamps : TimestampGranularity
  // --- Output-only fields (meaningful when the part writes output) ---
  /// A later partial replaces the accumulated output instead of appending to
  /// it.
  cumulative_replace : Bool
  /// The output can be rendered as subtitles or captions.
  supports_subtitles : Bool
  /// Whether the output is free-form text or a structured payload.
  output_shape : OutputShape
  /// The output carries annotations (such as screen markers or glosses).
  supports_annotations : Bool
  /// The output has a client-renderable form beyond plain content.
  renderable : Bool
}

///|
/// True when the model can take part in a live pipeline: it streams, its
/// output arrives incrementally, and work in flight can be cancelled.
///
/// A model that answers one request at a time, or that cannot be interrupted,
/// cannot be a stage of the live voice pipeline.
pub fn Capability::supports_live_pipeline(self : Capability) -> Bool {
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
