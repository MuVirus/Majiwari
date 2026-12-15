///|
/// A live pipeline stage streams incrementally and can be interrupted.
test "a live pipeline stage streams incrementally and can be interrupted" {
  let capability = @ports.Capability::{
    direction: @ports.Direction::Duplex,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
    interruptible: true,
    input_format: None,
    output_format: None,
    interim_results: true,
    vad_owner: @ports.VadOwner::Server,
    vad_preset: Some("server_vad"),
    timestamps: @ports.TimestampGranularity::NoTimestamps,
    cumulative_replace: false,
    supports_subtitles: false,
    output_shape: @ports.OutputShape::FreeText,
    supports_annotations: false,
    renderable: false,
  }
  assert_true(capability.supports_live_pipeline())
}

///|
/// A model that cannot be interrupted cannot be a stage of the live pipeline.
test "a model that cannot be interrupted is not a live pipeline stage" {
  let capability = @ports.Capability::{
    direction: @ports.Direction::Duplex,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
    interruptible: false,
    input_format: None,
    output_format: None,
    interim_results: true,
    vad_owner: @ports.VadOwner::Server,
    vad_preset: Some("server_vad"),
    timestamps: @ports.TimestampGranularity::NoTimestamps,
    cumulative_replace: false,
    supports_subtitles: false,
    output_shape: @ports.OutputShape::FreeText,
    supports_annotations: false,
    renderable: false,
  }
  assert_false(capability.supports_live_pipeline())
}

///|
/// A model that answers one request at a time cannot be a stage of the live
/// pipeline.
test "a model that answers one request at a time is not a live pipeline stage" {
  let capability = @ports.Capability::{
    direction: @ports.Direction::Duplex,
    modality: @ports.Modality::Text,
    streaming: { enabled: false, incremental: false, },
    tools: true,
    interruptible: true,
    input_format: None,
    output_format: None,
    interim_results: false,
    vad_owner: @ports.VadOwner::NoVad,
    vad_preset: None,
    timestamps: @ports.TimestampGranularity::NoTimestamps,
    cumulative_replace: false,
    supports_subtitles: false,
    output_shape: @ports.OutputShape::FreeText,
    supports_annotations: false,
    renderable: false,
  }
  assert_false(capability.supports_live_pipeline())
}

///|
/// Only a server-owned VAD lets the upstream close the turn by itself.
test "only a server-owned VAD lets the upstream close the turn" {
  assert_true(@ports.VadOwner::Server.is_upstream())
  assert_false(@ports.VadOwner::Local.is_upstream())
  assert_false(@ports.VadOwner::NoVad.is_upstream())
}

///|
/// A transcript keeps the text, its finality and its timings apart.
test "a transcript keeps the text, its finality and its timings apart" {
  let partial = @ports.AsrTranscript::{
    text: "帮我把接口改完",
    is_final: false,
    start_ms: Some(0),
    end_ms: None,
    confidence: None,
  }
  let final_transcript = @ports.AsrTranscript::{
    text: "帮我把接口改完再跑回归",
    is_final: true,
    start_ms: Some(0),
    end_ms: Some(1200),
    confidence: Some(92),
  }
  assert_false(partial.is_final)
  assert_eq(partial.end_ms, None)
  assert_true(final_transcript.is_final)
  assert_eq(final_transcript.end_ms, Some(1200))
  assert_eq(final_transcript.confidence, Some(92))
}

///|
/// An upstream failure carries a stable code and a retry hint.
test "an upstream failure carries a stable code and a retry hint" {
  let asr_failure = @ports.AsrEvent::Failed(
    code="transport",
    message="connection reset",
    retryable=true,
  )
  let tts_failure = @ports.TtsEvent::Failed(
    code="transport",
    message="connection reset",
    retryable=true,
  )
  match asr_failure {
    @ports.AsrEvent::Failed(code~, message~, retryable~) => {
      assert_eq(code, "transport")
      assert_true(message.contains("connection"))
      assert_true(retryable)
    }
    _ => fail("a failure should carry the upstream code")
  }
  match tts_failure {
    @ports.TtsEvent::Failed(code~, message~, retryable~) => {
      assert_eq(code, "transport")
      assert_true(message.contains("connection"))
      assert_true(retryable)
    }
    _ => fail("a failure should carry the upstream code")
  }
}

///|
/// A chunk names its sample rate, its channels and its encoding.
test "a chunk names its sample rate, its channels and its encoding" {
  let chunk = @ports.TtsChunk::{
    data: "AAAA",
    format: {
      sample_rate: 24000,
      channels: 1,
      encoding: "pcm16",
      chunk_duration_ms: Some(100),
    },
  }
  assert_eq(chunk.format.sample_rate, 24000)
  assert_eq(chunk.format.channels, 1)
  assert_eq(chunk.format.encoding, "pcm16")
  assert_eq(chunk.format.chunk_duration_ms, Some(100))
}
