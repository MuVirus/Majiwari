///|
/// The ASR endpoint this adapter talks to. Same WSS host and path as the
/// realtime voice models; the model is chosen by the `model` query parameter.
///
/// See [0014](../../docs/decisions/0014-segmented-asr-tts-voice.md).
pub let dashscope_asr_endpoint : String = "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"

///|
/// The first realtime ASR model: WSS, pcm 16 kHz mono in, server-side VAD.
pub let dashscope_asr_model : String = "qwen3-asr-flash-realtime"

///|
/// The project uplink rate. The gateway never resamples implicitly, so the
/// adapter declares what it reads instead of guessing it from a chunk.
pub let asr_sample_rate : Int32 = 16000

///|
/// The turn-detection preset the adapter declares and configures.
pub let asr_vad_preset : String = "server_vad"

///|
/// Official low-latency threshold for `server_vad`.
pub let asr_vad_threshold : Double = 0.0

///|
/// How much trailing silence closes an utterance.
pub let asr_vad_silence_ms : Int32 = 400

///|
/// Configuration for one recognition stream.
///
/// Everything a deployment may vary is here: the endpoint can point at a
/// loopback test server, and the model id stays out of the port types.
pub(all) struct AsrConfig {
  api_key : String
  endpoint : String
  model : String
  /// How long one socket read waits before `next_event` starts a new one.
  read_timeout_ms : Int32
  /// Deadline for the `session.created` / `session.updated` handshake.
  open_timeout_ms : Int32
}

///|
pub fn AsrConfig::new(
  api_key~ : String,
  endpoint~ : String = dashscope_asr_endpoint,
  model~ : String = dashscope_asr_model,
  read_timeout_ms~ : Int32 = 60000,
  open_timeout_ms~ : Int32 = 10000,
) -> AsrConfig {
  { api_key, endpoint, model, read_timeout_ms, open_timeout_ms, }
}

///|
/// Failures the adapter raises while opening a stream.
///
/// Once the stream is open, failures reach the caller as
/// `AsrEvent::Failed` instead, because the port has no error channel on
/// `next_event`.
#derive(Debug)
pub(all) suberror AsrError {
  /// The socket or TLS handshake failed.
  ConnectFailed(String)
  /// The upstream rejected `session.update`.
  SessionRejected(String)
  /// The socket broke while reading.
  Transport(String)
  /// A frame was not the JSON object the protocol promises.
  InvalidFrame(String)
}

///|
pub fn AsrError::message(self : AsrError) -> String {
  match self {
    ConnectFailed(message)
    | SessionRejected(message)
    | Transport(message)
    | InvalidFrame(message) => message
  }
}

///|
/// Stable internal token for the failure, never a northbound error code.
pub fn AsrError::code(self : AsrError) -> String {
  match self {
    ConnectFailed(_) => "asr_connect_failed"
    SessionRejected(_) => "asr_session_rejected"
    Transport(_) => "asr_transport_error"
    InvalidFrame(_) => "asr_invalid_frame"
  }
}

///|
/// Whether repeating the same request could succeed.
pub fn AsrError::retryable(self : AsrError) -> Bool {
  match self {
    ConnectFailed(_) | Transport(_) => true
    SessionRejected(message) => !looks_like_auth(message)
    InvalidFrame(_) => false
  }
}

///|
fn looks_like_auth(message : String) -> Bool {
  let lower = message.to_lower()
  lower.contains("api key") ||
  lower.contains("unauthorized") ||
  lower.contains("authentication") ||
  lower.contains("auth") ||
  lower.contains("401") ||
  lower.contains("403")
}

///|
/// The `session.update` for a recognition-only stream.
///
/// The ASR model reads audio and writes text, so `modalities` has one entry.
/// The input shape is spelled out field by field: the port invariant is that
/// no audio format is inferred from the payload. Turn detection is the
/// official low-latency `server_vad` preset, which closes an utterance
/// without a client commit.
pub fn encode_session_update(
  sample_rate~ : Int32 = asr_sample_rate,
  threshold~ : Double = asr_vad_threshold,
  silence_duration_ms~ : Int32 = asr_vad_silence_ms,
) -> Json {
  Json::object({
    "type": Json::string("session.update"),
    "session": Json::object({
      "modalities": Json::array([Json::string("text")]),
      // DashScope's realtime wire names raw little-endian PCM as `pcm`; the
      // sample rate and channel count carry the rest of the format.
      "input_audio_format": Json::string("pcm"),
      "input_audio_sample_rate": Json::number(sample_rate.to_double()),
      "input_audio_channels": Json::number(1),
      "turn_detection": Json::object({
        "type": Json::string(asr_vad_preset),
        "threshold": Json::number(threshold),
        "silence_duration_ms": Json::number(silence_duration_ms.to_double()),
      }),
    }),
  })
}

///|
/// Append one chunk of already-base64 audio. The port passes base64 through,
/// so nothing is encoded again here.
pub fn encode_audio_append(audio : String) -> Json {
  Json::object({
    "type": Json::string("input_audio_buffer.append"),
    "audio": Json::string(audio),
  })
}

///|
/// Ask the upstream to flush the current utterance and end the stream.
pub fn encode_session_finish() -> Json {
  Json::object({ "type": Json::string("session.finish") })
}

///|
/// What one upstream frame means to the port.
///
/// Everything that is not speech or a failure is `Ignored`: handshake
/// acknowledgements, buffer lifecycle, and item bookkeeping must not surface
/// as transcripts.
priv enum WireEvent {
  /// Current transcript of the utterance being recognized.
  Partial(String)
  /// Final transcript of one utterance.
  Final(String)
  /// The upstream started a new utterance.
  SpeechStart
  Failure(code~ : String, message~ : String, retryable~ : Bool)
  Ignored
}

///|
fn string_field(map : Map[String, Json], key : String) -> String {
  match map.get(key) {
    Some(Json::String(value)) => value
    _ => ""
  }
}

///|
fn error_event(map : Map[String, Json]) -> WireEvent {
  let (upstream_code, message) = match map.get("error") {
    Some(Json::Object(error)) =>
      (string_field(error, "code"), string_field(error, "message"))
    _ => ("", string_field(map, "message"))
  }
  let message = if message == "" { upstream_code } else { message }
  let auth = looks_like_auth(message)
  Failure(
    code=if auth { "asr_auth_failed" } else { "asr_upstream_error" },
    message~,
    retryable=!auth,
  )
}

///|
fn classify_frame(text : String) -> WireEvent raise AsrError {
  let json = @json.parse(text) catch {
    error => raise InvalidFrame(error.to_string())
  }
  let map = match json {
    Json::Object(map) => map
    _ => raise InvalidFrame("expected a JSON object")
  }
  let kind = string_field(map, "type")
  match kind {
    "conversation.item.input_audio_transcription.text"
    | "conversation.item.input_audio_transcription.delta" => {
      // The upstream streams the transcript of the current utterance: `text`
      // plus the pending `stash` already form the whole line, and `delta` is
      // the fallback shape. Partial results replace each other, so the port
      // reports the cumulative value instead of concatenating fragments.
      let complete = string_field(map, "text") + string_field(map, "stash")
      Partial(
        if complete == "" {
          string_field(map, "delta")
        } else {
          complete
        },
      )
    }
    "conversation.item.input_audio_transcription.completed" =>
      Final(string_field(map, "transcript"))
    "input_audio_buffer.speech_started" => SpeechStart
    "error" => error_event(map)
    _ => Ignored
  }
}

///|
/// What this adapter reads and reports.
///
/// The ASR model streams transcripts with partials, runs its own VAD, reports
/// no timings, and cannot call tools. It reads 16 kHz pcm16 mono and writes no
/// audio, so `output_format` is absent.
pub fn dashscope_asr_capability() -> @ports.Capability {
  {
    direction: @ports.Direction::Input,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
    interruptible: true,
    input_format: Some(
      @ports.MediaFormat::Audio({
        sample_rate: asr_sample_rate,
        channels: 1,
        encoding: "pcm16",
        chunk_duration_ms: None,
      }),
    ),
    output_format: None,
    interim_results: true,
    vad_owner: @ports.VadOwner::Server,
    vad_preset: Some(asr_vad_preset),
    timestamps: @ports.TimestampGranularity::NoTimestamps,
    cumulative_replace: false,
    supports_subtitles: false,
    output_shape: @ports.OutputShape::FreeText,
    supports_annotations: false,
    renderable: false,
  }
}
