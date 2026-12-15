///|
/// Run `body` against a live TTS stream backed by a scripted WebSocket server.
///
/// The server records the handshake request and the client's `session.update`,
/// answers `session.created` / `session.updated`, then hands its side to
/// `script`.
async fn with_dashscope_tts(
  headers~ : @aqueue.Queue[@http.RequestHeader],
  update~ : @aqueue.Queue[String],
  script~ : async (@websocket.Conn) -> Unit,
  body~ : async (DashScopeTts) -> Unit,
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
    let config = TtsConfig::new(
      api_key="test-key",
      endpoint="ws://127.0.0.1:" + port.to_string() + "/",
      read_timeout_ms=500,
      open_timeout_ms=1000,
    )
    let tts = DashScopeTts::open(config)
    body(tts)
    tts.close()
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
/// The client must send only bearer auth (no ASR realtime opt-in header) and a
/// `session.update` that names the explicit commit mode, voice, and 24 kHz
/// pcm output.
async test "connect sends the TTS session.update and headers" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_tts(headers~, update~, script=fn(_ws) {  }, body=async fn(
    _tts,
  ) {
    let request = headers.get()
    assert_eq(
      request.headers.get(@http.CaseInsensitiveString("Authorization")),
      Some("Bearer test-key"),
    )
    assert_true(
      request.headers.get(@http.CaseInsensitiveString("OpenAI-Beta")) is None,
    )
    let frame = parse_frame(update.get())
    assert_eq(json_string(frame, "type"), Some("session.update"))
    let session = match json_field(frame, "session") {
      Some(value) => value
      None => frame
    }
    assert_eq(json_string(session, "mode"), Some("commit"))
    assert_eq(json_string(session, "voice"), Some("Cherry"))
    assert_eq(json_string(session, "language_type"), Some("Auto"))
    assert_eq(json_string(session, "response_format"), Some("pcm"))
    assert_eq(json_number(session, "sample_rate"), Some(24000))
  })
}

///|
/// Text is appended with the `text` field, and `commit` triggers synthesis.
async test "send_text appends text and commit commits it" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  let appended = @aqueue.Queue(kind=Blocking(1))
  let committed = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_tts(
    headers~,
    update~,
    script=async fn(ws) {
      appended.put(ws.recv().text.read_all())
      committed.put(ws.recv().text.read_all())
    },
    body=async fn(tts) {
      tts.send_text("你好，世界。")
      tts.commit()
      let append_frame = parse_frame(appended.get())
      assert_eq(
        json_string(append_frame, "type"),
        Some("input_text_buffer.append"),
      )
      assert_eq(json_string(append_frame, "text"), Some("你好，世界。"))
      let commit_frame = parse_frame(committed.get())
      assert_eq(
        json_string(commit_frame, "type"),
        Some("input_text_buffer.commit"),
      )
    },
  )
}

///|
/// Audio deltas carry the base64 payload and 24 kHz pcm16 format; the
/// response's end reports Completed once.
async test "audio deltas reach next_event and the response ends with Completed" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_tts(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text("{\"type\":\"response.created\"}")
      ws.send_text("{\"type\":\"response.audio.delta\",\"delta\":\"AAECAwQ=\"}")
      ws.send_text("{\"type\":\"response.audio.done\"}")
      ws.send_text("{\"type\":\"response.done\"}")
    },
    body=async fn(tts) {
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => {
          assert_eq(chunk.data, "AAECAwQ=")
          assert_eq(chunk.format.sample_rate, 24000)
          assert_eq(chunk.format.channels, 1)
          assert_eq(chunk.format.encoding, "pcm16")
          assert_true(chunk.format.chunk_duration_ms is None)
        }
        _ => fail("the audio delta must arrive first")
      }
      match tts.next_event() {
        Some(@ports.TtsEvent::Completed) => ()
        _ => fail("response.done must report Completed")
      }
    },
  )
}

///|
/// Handshake acknowledgements, buffer lifecycle and item bookkeeping are
/// absorbed; the next audio delta is the first thing the caller sees.
async test "non-audio frames are absorbed" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_tts(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text("{\"type\":\"input_text_buffer.committed\"}")
      ws.send_text("{\"type\":\"input_text_buffer.cleared\"}")
      ws.send_text("{\"type\":\"response.created\"}")
      ws.send_text("{\"type\":\"response.output_item.added\"}")
      ws.send_text("{\"type\":\"response.audio.delta\",\"delta\":\"AAAA\"}")
    },
    body=async fn(tts) {
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => assert_eq(chunk.data, "AAAA")
        _ => fail("status frames must not surface as events")
      }
    },
  )
}

///|
/// A wire error becomes `Failed`; a non-auth error is retryable.
async test "an upstream error becomes a retryable failure" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_tts(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text(
        "{\"type\":\"error\",\"error\":{\"code\":\"invalid_value\",\"message\":\"bad text\"}}",
      )
    },
    body=async fn(tts) {
      match tts.next_event() {
        Some(@ports.TtsEvent::Failed(code~, message~, retryable~)) => {
          assert_eq(code, "tts_upstream_error")
          assert_eq(message, "bad text")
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
  with_dashscope_tts(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text(
        "{\"type\":\"error\",\"error\":{\"message\":\"Unauthorized\"}}",
      )
    },
    body=async fn(tts) {
      match tts.next_event() {
        Some(@ports.TtsEvent::Failed(code~, retryable~, ..)) => {
          assert_eq(code, "tts_auth_failed")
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
  with_dashscope_tts(
    headers~,
    update~,
    script=async fn(ws) { ws.send_close() },
    body=async fn(tts) { assert_eq(tts.next_event(), None) },
  )
}

///|
/// An abrupt socket close (no close frame) also ends the event stream.
async test "an abrupt upstream close ends the stream with None" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_tts(headers~, update~, script=fn(ws) { ws.close() }, body=async fn(
    tts,
  ) {
    assert_eq(tts.next_event(), None)
  })
}

///|
/// `interrupt` throws `input_text_buffer.clear` and drops late audio of the
/// response in flight through its `response.done`, then the next response is
/// reported normally on the same connection.
async test "interrupt clears text, drops in-flight audio, and resumes on the next response" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  let cleared = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_tts(
    headers~,
    update~,
    script=async fn(ws) {
      ws.send_text("{\"type\":\"response.created\"}")
      ws.send_text("{\"type\":\"response.audio.delta\",\"delta\":\"AAAA\"}")
      cleared.put(ws.recv().text.read_all())
      // Late audio of the interrupted response, then a new response.
      ws.send_text("{\"type\":\"response.audio.delta\",\"delta\":\"BBBB\"}")
      ws.send_text("{\"type\":\"response.done\"}")
      ws.send_text("{\"type\":\"response.created\"}")
      ws.send_text("{\"type\":\"response.audio.delta\",\"delta\":\"CCCC\"}")
      ws.send_text("{\"type\":\"response.done\"}")
    },
    body=async fn(tts) {
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => assert_eq(chunk.data, "AAAA")
        _ => fail("the first audio delta must arrive")
      }
      tts.interrupt()
      let frame = parse_frame(cleared.get())
      assert_eq(json_string(frame, "type"), Some("input_text_buffer.clear"))
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => assert_eq(chunk.data, "CCCC")
        _ => fail("late audio must be dropped and the next response resumed")
      }
      match tts.next_event() {
        Some(@ports.TtsEvent::Completed) => ()
        _ => fail("the next response must still report Completed")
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
  with_dashscope_tts(
    headers~,
    update~,
    script=async fn(ws) { finish.put(ws.recv().text.read_all()) },
    body=async fn(tts) {
      tts.close()
      tts.close()
      tts.send_text("ignored")
      let frame = parse_frame(finish.get())
      assert_eq(json_string(frame, "type"), Some("session.finish"))
    },
  )
}

///|
/// The capability declaration is the model capability domain of the TTS stage.
async test "capability declares the TTS capability domain" {
  let headers = @aqueue.Queue(kind=Blocking(1))
  let update = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_tts(headers~, update~, script=fn(_ws) {  }, body=tts => {
    let capability = tts.capability()
    assert_eq(capability.direction, @ports.Direction::Output)
    assert_eq(capability.modality, @ports.Modality::Voice)
    assert_true(capability.streaming.enabled)
    assert_true(capability.streaming.incremental)
    assert_false(capability.interim_results)
    assert_eq(capability.vad_owner, @ports.VadOwner::NoVad)
    assert_true(capability.vad_preset is None)
    assert_eq(capability.timestamps, @ports.TimestampGranularity::NoTimestamps)
    assert_false(capability.tools)
    assert_true(capability.interruptible)
    assert_true(capability.input_format is None)
    assert_false(capability.cumulative_replace)
    assert_false(capability.supports_subtitles)
    assert_eq(capability.output_shape, @ports.OutputShape::FreeText)
    assert_false(capability.supports_annotations)
    assert_false(capability.renderable)
    match capability.output_format {
      Some(@ports.MediaFormat::Audio(format)) => {
        assert_eq(format.sample_rate, 24000)
        assert_eq(format.channels, 1)
        assert_eq(format.encoding, "pcm16")
        assert_true(format.chunk_duration_ms is None)
      }
      _ => fail("the TTS output format must be declared as audio")
    }
  })
}
