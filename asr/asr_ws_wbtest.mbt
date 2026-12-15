///|
/// Run `body` against a live ASR stream backed by a scripted WebSocket server.
///
/// The server records the handshake request and the client's `session.update`,
/// answers `session.created` / `session.updated`, then hands its side to
/// `script`.
async fn with_dashscope_asr(
  headers~ : @aqueue.Queue[@http.RequestHeader],
  update~ : @aqueue.Queue[String],
  script~ : async (@websocket.Conn) -> Unit,
  body~ : async (DashScopeAsr) -> Unit,
) -> Unit {
  @async.with_task_group() <| group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.local_addr().port
    group.spawn_bg() <| () => {
      defer server.close()
      let conn = server.accept()
      defer conn.close()
      let request = conn.read_request()
      let ws = @websocket.from_http_server(request, conn)
      defer ws.close()
      headers.put(request)
      ws.send_text("{\"type\":\"session.created\"}")
      update.put(ws.recv().text.read_all())
      ws.send_text("{\"type\":\"session.updated\"}")
      script(ws)
    }
    let config = AsrConfig::new(
      api_key="test-key",
      endpoint="ws://127.0.0.1:" + port.to_string() + "/",
      read_timeout_ms=500,
      open_timeout_ms=1000,
    )
    let asr = DashScopeAsr::open(config)
    body(asr)
    asr.close()
  }
}

///|
fn parse_frame(text : String) -> Json {
  @json.parse(text) catch {
    _ => Json::object({})
  }
}

///|
fn json_field(json : Json, name : String) -> Json? {
  match json {
    Json::Object(map) => map.get(name)
    _ => None
  }
}

///|
fn json_string(json : Json, name : String) -> String? {
  match json_field(json, name) {
    Some(Json::String(value)) => Some(value)
    _ => None
  }
}

///|
fn json_number(json : Json, name : String) -> Double? {
  match json_field(json, name) {
    Some(Json::Number(value, ..)) => Some(value)
    _ => None
  }
}

///|
/// The client must send the auth headers and a `session.update` that names the
/// input shape and the server-side VAD preset.
async test "connect sends the ASR session.update and headers" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(headers~, update~, script=fn(_ws) {  }, body=async fn(
    _asr,
  ) {
    let request = headers.get()
    assert_eq(
      request.headers.get(@http.CaseInsensitiveString("Authorization")),
      Some("Bearer test-key"),
    )
    assert_eq(
      request.headers.get(@http.CaseInsensitiveString("OpenAI-Beta")),
      Some("realtime=v1"),
    )
    let frame = parse_frame(update.get())
    assert_eq(json_string(frame, "type"), Some("session.update"))
    let session = match json_field(frame, "session") {
      Some(value) => value
      None => frame
    }
    assert_eq(json_string(session, "input_audio_format"), Some("pcm"))
    assert_eq(json_number(session, "input_audio_sample_rate"), Some(16000))
    assert_eq(json_number(session, "input_audio_channels"), Some(1))
    let vad = match json_field(session, "turn_detection") {
      Some(value) => value
      None => session
    }
    assert_eq(json_string(vad, "type"), Some("server_vad"))
    assert_eq(json_number(vad, "threshold"), Some(0))
    assert_eq(json_number(vad, "silence_duration_ms"), Some(400))
  })
}

///|
/// Audio is appended as the base64 string the port received, with no second
/// encoding.
async test "send_audio appends the base64 payload unchanged" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  let appended = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(
    headers~,
    update~,
    script=async fn(ws) { appended.put(ws.recv().text.read_all()) },
    body=async fn(asr) {
      asr.send_audio("AAECAwQ=")
      let frame = parse_frame(appended.get())
      assert_eq(json_string(frame, "type"), Some("input_audio_buffer.append"))
      assert_eq(json_string(frame, "audio"), Some("AAECAwQ="))
    },
  )
}

///|
/// Partials stream as cumulative text; the final keeps the utterance text.
async test "partial and final transcripts reach next_event" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text(
        "{\"type\":\"conversation.item.input_audio_transcription.text\",\"text\":\"你好\",\"stash\":\"世界\"}",
      )
      ws.send_text(
        "{\"type\":\"conversation.item.input_audio_transcription.completed\",\"transcript\":\"你好，世界。\"}",
      )
    },
    body=async fn(asr) {
      match asr.next_event() {
        Some(@ports.AsrEvent::Transcript(transcript)) => {
          assert_eq(transcript.text, "你好世界")
          assert_false(transcript.is_final)
          assert_true(transcript.start_ms is None)
          assert_true(transcript.end_ms is None)
          assert_true(transcript.confidence is None)
        }
        _ => fail("the partial transcript must arrive first")
      }
      match asr.next_event() {
        Some(@ports.AsrEvent::Transcript(transcript)) => {
          assert_eq(transcript.text, "你好，世界。")
          assert_true(transcript.is_final)
        }
        _ => fail("the final transcript must arrive second")
      }
    },
  )
}

///|
/// Handshake acknowledgements, buffer lifecycle and item bookkeeping are
/// absorbed; the next transcript is the first thing the caller sees.
async test "non-transcript frames are absorbed" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text("{\"type\":\"input_audio_buffer.speech_stopped\"}")
      ws.send_text("{\"type\":\"input_audio_buffer.committed\"}")
      ws.send_text("{\"type\":\"conversation.item.created\"}")
      ws.send_text("{\"type\":\"session.finished\"}")
      ws.send_text(
        "{\"type\":\"conversation.item.input_audio_transcription.text\",\"text\":\"好\",\"stash\":\"的\"}",
      )
    },
    body=async fn(asr) {
      match asr.next_event() {
        Some(@ports.AsrEvent::Transcript(transcript)) =>
          assert_eq(transcript.text, "好的")
        _ => fail("status frames must not surface as transcripts")
      }
    },
  )
}

///|
/// The server VAD speech-start frame reaches the caller as `SpeechStarted`,
/// so the session can trigger a user barge-in before any transcript arrives.
async test "speech_started surfaces as SpeechStarted" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text("{\"type\":\"input_audio_buffer.speech_started\"}")
      ws.send_text(
        "{\"type\":\"conversation.item.input_audio_transcription.text\",\"text\":\"你\",\"stash\":\"\"}",
      )
    },
    body=async fn(asr) {
      match asr.next_event() {
        Some(@ports.AsrEvent::SpeechStarted) => ()
        _ => fail("speech_started must surface as SpeechStarted")
      }
      match asr.next_event() {
        Some(@ports.AsrEvent::Transcript(transcript)) =>
          assert_eq(transcript.text, "你")
        _ => fail("the transcript must follow the speech start")
      }
    },
  )
}

///|
/// A wire error becomes `Failed`; a non-auth error is retryable.
async test "an upstream error becomes a retryable failure" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text(
        "{\"type\":\"error\",\"error\":{\"code\":\"invalid_value\",\"message\":\"bad audio\"}}",
      )
    },
    body=async fn(asr) {
      match asr.next_event() {
        Some(@ports.AsrEvent::Failed(code~, message~, retryable~)) => {
          assert_eq(code, "asr_upstream_error")
          assert_eq(message, "bad audio")
          assert_true(retryable)
        }
        _ => fail("an upstream error must become Failed")
      }
    },
  )
}

///|
/// An authentication failure is not retryable.
async test "an authentication error is not retryable" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text(
        "{\"type\":\"error\",\"error\":{\"message\":\"Unauthorized\"}}",
      )
    },
    body=async fn(asr) {
      match asr.next_event() {
        Some(@ports.AsrEvent::Failed(code~, retryable~, ..)) => {
          assert_eq(code, "asr_auth_failed")
          assert_false(retryable)
        }
        _ => fail("an authentication error must become Failed")
      }
    },
  )
}

///|
/// A normal upstream close ends the event stream instead of failing it.
async test "an upstream close ends the stream with None" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(
    headers~,
    update~,
    script=async fn(ws) { ws.send_close() },
    body=async fn(asr) { assert_eq(asr.next_event(), None) },
  )
}

///|
/// A client interrupt drops the partials and the final of the utterance in
/// flight, then the next utterance is recognized on the same connection.
async test "interrupt drops late results until the next utterance" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  let go_on = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text(
        "{\"type\":\"conversation.item.input_audio_transcription.text\",\"text\":\"你\",\"stash\":\"好\"}",
      )
      go_on.get()
      // Late results of the interrupted utterance, then a new utterance.
      ws.send_text(
        "{\"type\":\"conversation.item.input_audio_transcription.text\",\"text\":\"你好\",\"stash\":\"\"}",
      )
      ws.send_text(
        "{\"type\":\"conversation.item.input_audio_transcription.completed\",\"transcript\":\"你好。\"}",
      )
      ws.send_text("{\"type\":\"input_audio_buffer.speech_started\"}")
      ws.send_text(
        "{\"type\":\"conversation.item.input_audio_transcription.text\",\"text\":\"新\",\"stash\":\"\"}",
      )
    },
    body=async fn(asr) {
      match asr.next_event() {
        Some(@ports.AsrEvent::Transcript(transcript)) => {
          assert_eq(transcript.text, "你好")
          assert_false(transcript.is_final)
        }
        _ => fail("the first partial must arrive")
      }
      asr.interrupt()
      go_on.put(())
      match asr.next_event() {
        Some(@ports.AsrEvent::SpeechStarted) => ()
        _ => fail("the next utterance should announce its speech start")
      }
      match asr.next_event() {
        Some(@ports.AsrEvent::Transcript(transcript)) => {
          assert_eq(transcript.text, "新")
          assert_false(transcript.is_final)
        }
        _ => fail("the next utterance must be recognized after an interrupt")
      }
    },
  )
}

///|
/// `close` sends `session.finish` and is safe to repeat.
async test "close sends session.finish and is idempotent" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  let finish = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(
    headers~,
    update~,
    script=async fn(ws) { finish.put(ws.recv().text.read_all()) },
    body=async fn(asr) {
      asr.close()
      asr.close()
      asr.send_audio("AAECAwQ=")
      let frame = parse_frame(finish.get())
      assert_eq(json_string(frame, "type"), Some("session.finish"))
    },
  )
}

///|
/// The capability declaration is the model capability domain of the ASR stage.
async test "capability declares the ASR capability domain" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(headers~, update~, script=fn(_ws) {  }, body=asr => {
    let capability = asr.capability()
    assert_eq(capability.direction, @ports.Direction::Input)
    assert_eq(capability.modality, @ports.Modality::Voice)
    assert_true(capability.streaming.enabled)
    assert_true(capability.streaming.incremental)
    assert_true(capability.interim_results)
    assert_eq(capability.vad_owner, @ports.VadOwner::Server)
    assert_eq(capability.vad_preset, Some("server_vad"))
    assert_eq(capability.timestamps, @ports.TimestampGranularity::NoTimestamps)
    assert_false(capability.tools)
    assert_true(capability.interruptible)
    assert_true(capability.output_format is None)
    match capability.input_format {
      Some(@ports.MediaFormat::Audio(format)) => {
        assert_eq(format.sample_rate, 16000)
        assert_eq(format.channels, 1)
        assert_eq(format.encoding, "pcm16")
        assert_true(format.chunk_duration_ms is None)
      }
      _ => fail("the ASR input format must be declared as audio")
    }
  })
}

///|
/// An abrupt socket close (no close frame) also ends the event stream.
async test "an abrupt upstream close ends the stream with None" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_asr(headers~, update~, script=fn(ws) { ws.close() }, body=async fn(
    asr,
  ) {
    assert_eq(asr.next_event(), None)
  })
}
