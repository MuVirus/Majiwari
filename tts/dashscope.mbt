///|
/// The TTS endpoint this adapter talks to. Same WSS host and path as the
/// realtime voice and ASR models; the model is chosen by the `model` query
/// parameter.
///
/// See [0014](../../docs/decisions/0014-segmented-asr-tts-voice.md).
pub let dashscope_tts_endpoint : String = "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"

///|
/// The first realtime TTS model: WSS, pcm 24 kHz mono out.
pub let dashscope_tts_model : String = "qwen3-tts-flash-realtime"

///|
/// The project downlink rate. The gateway never resamples implicitly, so the
/// adapter declares what it writes instead of guessing it from a chunk.
pub let tts_sample_rate : Int32 = 24000

///|
/// The default voice named by the official model page.
pub let tts_default_voice : String = "Cherry"

///|
/// Let the upstream detect the language of the text.
pub let tts_default_language : String = "Auto"

///|
/// The adapter always drives synthesis with an explicit commit: the port has
/// `commit`, so `session.update` selects the client-commit mode.
pub let tts_commit_mode : String = "commit"

///|
/// Configuration for one synthesis stream.
///
/// Everything a deployment may vary is here: the endpoint can point at a
/// loopback test server, and the model id stays out of the port types.
pub(all) struct TtsConfig {
  api_key : String
  endpoint : String
  model : String
  /// The voice the upstream synthesizes with.
  voice : String
  /// Language hint sent in `session.update`.
  language_type : String
  /// How long one socket read waits before `next_event` starts a new one.
  read_timeout_ms : Int32
  /// Deadline for the `session.created` / `session.updated` handshake.
  open_timeout_ms : Int32
}

///|
pub fn TtsConfig::new(
  api_key~ : String,
  endpoint~ : String = dashscope_tts_endpoint,
  model~ : String = dashscope_tts_model,
  voice~ : String = tts_default_voice,
  language_type~ : String = tts_default_language,
  read_timeout_ms~ : Int32 = 60000,
  open_timeout_ms~ : Int32 = 10000,
) -> TtsConfig {
  {
    api_key,
    endpoint,
    model,
    voice,
    language_type,
    read_timeout_ms,
    open_timeout_ms,
  }
}

///|
/// Failures the adapter raises while opening a stream.
///
/// Once the stream is open, failures reach the caller as `TtsEvent::Failed`
/// instead, because the port has no error channel on `next_event`.
#derive(Debug)
pub(all) suberror TtsError {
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
pub fn TtsError::message(self : TtsError) -> String {
  match self {
    ConnectFailed(message)
    | SessionRejected(message)
    | Transport(message)
    | InvalidFrame(message) => message
  }
}

///|
/// Stable internal token for the failure, never a northbound error code.
pub fn TtsError::code(self : TtsError) -> String {
  match self {
    ConnectFailed(_) => "tts_connect_failed"
    SessionRejected(_) => "tts_session_rejected"
    Transport(_) => "tts_transport_error"
    InvalidFrame(_) => "tts_invalid_frame"
  }
}

///|
/// Whether repeating the same request could succeed.
pub fn TtsError::retryable(self : TtsError) -> Bool {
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
/// The `session.update` for a synthesis-only stream.
///
/// The output shape is spelled out field by field: the port invariant is that
/// no audio format is inferred from the payload. `mode` is `commit` because
/// the port drives synthesis through `commit`; the upstream still accepts an
/// explicit commit in `server_commit`, but explicit mode makes the boundary
/// exact. `voice` and `language_type` default to the official example values.
pub fn encode_session_update(
  voice~ : String = tts_default_voice,
  language_type~ : String = tts_default_language,
  sample_rate~ : Int32 = tts_sample_rate,
) -> Json {
  Json::object({
    "type": Json::string("session.update"),
    "session": Json::object({
      "mode": Json::string(tts_commit_mode),
      "voice": Json::string(voice),
      "language_type": Json::string(language_type),
      "response_format": Json::string("pcm"),
      "sample_rate": Json::number(sample_rate.to_double()),
    }),
  })
}

///|
/// Append text to the synthesis buffer.
pub fn encode_text_append(text : String) -> Json {
  Json::object({
    "type": Json::string("input_text_buffer.append"),
    "text": Json::string(text),
  })
}

///|
/// Ask the upstream to synthesize what is buffered now.
pub fn encode_text_commit() -> Json {
  Json::object({ "type": Json::string("input_text_buffer.commit") })
}

///|
/// Drop text buffered for synthesis. Already-synthesizing responses keep
/// sending `response.audio.delta`; the adapter drops them locally.
pub fn encode_text_clear() -> Json {
  Json::object({ "type": Json::string("input_text_buffer.clear") })
}

///|
/// Ask the upstream to flush the current synthesis and end the stream.
pub fn encode_session_finish() -> Json {
  Json::object({ "type": Json::string("session.finish") })
}

///|
/// What one upstream frame means to the port.
///
/// Everything that is not audio, response completion, or a failure is
/// `Ignored`: handshake acknowledgements, buffer lifecycle, and item
/// bookkeeping must not surface as events.
priv enum WireEvent {
  /// A chunk of already-base64 audio.
  Audio(String)
  /// The upstream started a synthesis response.
  ResponseStarted
  /// One synthesis response finished.
  ResponseDone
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
    code=if auth { "tts_auth_failed" } else { "tts_upstream_error" },
    message~,
    retryable=!auth,
  )
}

///|
fn classify_frame(text : String) -> WireEvent raise TtsError {
  let json = @json.parse(text) catch {
    error => raise InvalidFrame(error.to_string())
  }
  let map = match json {
    Json::Object(map) => map
    _ => raise InvalidFrame("expected a JSON object")
  }
  let kind = string_field(map, "type")
  match kind {
    "response.audio.delta" => Audio(string_field(map, "delta"))
    "response.created" => ResponseStarted
    "response.done" => ResponseDone
    "error" => error_event(map)
    _ => Ignored
  }
}

///|
/// The audio shape this adapter writes: PCM 24 kHz mono.
pub fn tts_output_format() -> @ports.AudioFormat {
  {
    sample_rate: tts_sample_rate,
    channels: 1,
    encoding: "pcm16",
    chunk_duration_ms: None,
  }
}

///|
/// What this adapter reads and writes.
///
/// The TTS model streams synthesized audio, writes no transcripts, runs no
/// VAD, reports no timings, and cannot call tools. It reads no audio, so
/// `input_format` is absent. Its output is speech over free text: chunks are
/// appended rather than replacing an accumulated value, it renders no
/// subtitles or annotations, and it has no separate client-renderable form.
pub fn dashscope_tts_capability() -> @ports.Capability {
  {
    direction: @ports.Direction::Output,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
    interruptible: true,
    input_format: None,
    output_format: Some(@ports.MediaFormat::Audio(tts_output_format())),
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
}
