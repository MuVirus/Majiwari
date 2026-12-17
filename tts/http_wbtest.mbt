///|
/// Start a loopback HTTP server and run `body` with its port. The server is
/// cancelled when the body returns, so each test owns one endpoint.
async fn with_http_tts_server(
  handler : async (@http.RequestHeader, @http.ServerConnection) -> Unit,
  body : async (UInt16) -> Unit,
) -> Unit {
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => { server.run_forever(handler) }
    @async.sleep(50)
    body(port)
  }
}

///|
async fn send_tts_json(
  conn : @http.ServerConnection,
  code : Int32,
  body : String,
) -> Unit {
  conn.send_response(
    code,
    "OK",
    extra_headers=Map([
      (@http.CaseInsensitiveString("Content-Type"), "application/json"),
      (
        @http.CaseInsensitiveString("Content-Length"),
        @utf8.encode(body).length().to_string(),
      ),
    ]),
  )
  conn.text.write(body) catch {
    _ => ()
  }
}

///|
async fn send_tts_sse_head(conn : @http.ServerConnection) -> Unit {
  conn.send_response(
    200,
    "OK",
    extra_headers=Map([
      (@http.CaseInsensitiveString("Content-Type"), "text/event-stream"),
    ]),
  )
}

///|
async fn write_tts_sse(conn : @http.ServerConnection, data : String) -> Unit {
  conn.text.write(data) catch {
    _ => ()
  }
  conn.flush_partial_data()
}

///|
fn tts_header_value(headers : @http.Headers, name : String) -> String {
  match headers.get(@http.CaseInsensitiveString(name)) {
    Some(value) => value
    None => ""
  }
}

///|
fn http_tts_url(port : UInt16) -> String {
  "http://127.0.0.1:" +
  port.to_string() +
  "/api/v1/services/aigc/multimodal-generation/generation"
}

///|
fn http_tts(port : UInt16) -> DashScopeHttpTts {
  DashScopeHttpTts::new(
    HttpTtsConfig::new(
      api_key="test-key",
      endpoint=http_tts_url(port),
      model="qwen3-tts-flash",
      open_timeout_ms=2000,
      read_timeout_ms=2000,
    ),
  )
}

///|
/// One commit is one POST: the request carries bearer auth, the SSE opt-in
/// header, and the buffered text; the reply streams audio chunks and ends
/// with `Completed`, after which the reader blocks idle until `close`.
async test "http tts posts one request per commit and streams audio" {
  let seen_auth = Ref("")
  let seen_sse = Ref("")
  let seen_body = Ref("")
  with_http_tts_server(
    async fn(request, conn) {
      seen_auth.val = tts_header_value(request.headers, "Authorization")
      seen_sse.val = tts_header_value(request.headers, "X-DashScope-SSE")
      seen_body.val = conn.text.read_all() catch { _ => "" }
      send_tts_sse_head(conn)
      write_tts_sse(
        conn, "data: {\"output\":{\"audio\":{\"data\":\"AAAA\"},\"finish_reason\":null}}\n\n",
      )
      write_tts_sse(
        conn, "data: {\"output\":{\"audio\":{\"data\":\"BBBB\"},\"finish_reason\":null}}\n\n",
      )
      write_tts_sse(
        conn, "data: {\"output\":{\"audio\":{\"data\":\"\",\"url\":\"https://example/full.wav\"},\"finish_reason\":\"stop\"}}\n\n",
      )
    },
    async fn(port) {
      let tts = http_tts(port)
      tts.send_text("你好")
      tts.send_text("，世界")
      tts.commit()
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => {
          assert_eq(chunk.data, "AAAA")
          assert_eq(chunk.format.sample_rate, tts_sample_rate)
          assert_eq(chunk.format.channels, 1)
        }
        _ => fail("first event should be the first audio chunk")
      }
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => assert_eq(chunk.data, "BBBB")
        _ => fail("second event should be the second audio chunk")
      }
      match tts.next_event() {
        Some(@ports.TtsEvent::Completed) => ()
        _ => fail("the final chunk should complete the request")
      }
      // Idle: the reader blocks instead of spinning, and close wakes it.
      @async.with_task_group() <| group => {
        let task = group.spawn(() => tts.next_event())
        @async.sleep(50)
        tts.close()
        assert_eq(task.wait(), None)
      }
      assert_eq(tts.next_event(), None)
      assert_eq(seen_auth.val, "Bearer test-key")
      assert_eq(seen_sse.val, "enable")
      assert_true(seen_body.val.contains("\"model\":\"qwen3-tts-flash\""))
      assert_true(seen_body.val.contains("你好，世界"))
      assert_true(seen_body.val.contains("\"voice\":\"Cherry\""))
    },
  )
}

///|
/// `interrupt` drops the chunks and the completion of the response in flight;
/// the next commit synthesizes fresh text on a new request.
async test "interrupt drops the in-flight response and the next commit works" {
  let served = Ref(0)
  with_http_tts_server(
    async fn(_request, conn) {
      let _ = conn.text.read_all() catch { _ => "" }
      served.val = served.val + 1
      send_tts_sse_head(conn)
      if served.val == 1 {
        write_tts_sse(
          conn, "data: {\"output\":{\"audio\":{\"data\":\"FIRST\"},\"finish_reason\":null}}\n\n",
        )
        @async.sleep(300)
        write_tts_sse(
          conn, "data: {\"output\":{\"audio\":{\"data\":\"DROPPED\"},\"finish_reason\":\"stop\"}}\n\n",
        )
      } else {
        write_tts_sse(
          conn, "data: {\"output\":{\"audio\":{\"data\":\"SECOND\"},\"finish_reason\":null}}\n\n",
        )
        write_tts_sse(
          conn, "data: {\"output\":{\"audio\":{\"data\":\"\"},\"finish_reason\":\"stop\"}}\n\n",
        )
      }
    },
    async fn(port) {
      let tts = http_tts(port)
      tts.send_text("one")
      tts.commit()
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => assert_eq(chunk.data, "FIRST")
        _ => fail("the first chunk should arrive")
      }
      tts.interrupt()
      tts.send_text("two")
      tts.commit()
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => assert_eq(chunk.data, "SECOND")
        _ => fail("after an interrupt the next request should stream")
      }
      match tts.next_event() {
        Some(@ports.TtsEvent::Completed) => ()
        _ => fail("the second request should complete")
      }
      tts.close()
      assert_eq(tts.next_event(), None)
    },
  )
}

///|
/// A non-2xx synthesis response surfaces as a retryable failure and the port
/// stays usable: the next commit starts a fresh request.
async test "a non-2xx synthesis response fails and the port stays usable" {
  let served = Ref(0)
  with_http_tts_server(
    async fn(_request, conn) {
      let _ = conn.text.read_all() catch { _ => "" }
      served.val = served.val + 1
      if served.val == 1 {
        send_tts_json(
          conn, 500, "{\"code\":\"InternalError\",\"message\":\"boom\"}",
        )
      } else {
        send_tts_sse_head(conn)
        write_tts_sse(
          conn, "data: {\"output\":{\"audio\":{\"data\":\"OKAY\"},\"finish_reason\":\"stop\"}}\n\n",
        )
      }
    },
    async fn(port) {
      let tts = http_tts(port)
      tts.send_text("one")
      tts.commit()
      match tts.next_event() {
        Some(@ports.TtsEvent::Failed(code~, message~, retryable~)) => {
          assert_eq(code, "tts_upstream_error")
          assert_true(retryable)
          assert_true(message.contains("500"))
        }
        _ => fail("a non-2xx response must surface as Failed")
      }
      tts.send_text("two")
      tts.commit()
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => assert_eq(chunk.data, "OKAY")
        _ => fail("the port must stay usable after a failure")
      }
      match tts.next_event() {
        Some(@ports.TtsEvent::Completed) => ()
        _ => fail("the retried request should complete")
      }
      tts.close()
    },
  )
}

///|
/// An auth rejection is not retryable.
async test "an auth rejection becomes a non-retryable failure" {
  with_http_tts_server(
    async fn(_request, conn) {
      let _ = conn.text.read_all() catch { _ => "" }
      send_tts_json(
        conn, 401, "{\"code\":\"InvalidApiKey\",\"message\":\"Invalid API key\"}",
      )
    },
    async fn(port) {
      let tts = http_tts(port)
      tts.send_text("hi")
      tts.commit()
      match tts.next_event() {
        Some(@ports.TtsEvent::Failed(code~, retryable~, ..)) => {
          assert_eq(code, "tts_auth_failed")
          assert_false(retryable)
        }
        _ => fail("a 401 must surface as an auth failure")
      }
      tts.close()
    },
  )
}

///|
/// An error object inside the SSE stream fails the request.
async test "a stream error object surfaces as a failure" {
  with_http_tts_server(
    async fn(_request, conn) {
      let _ = conn.text.read_all() catch { _ => "" }
      send_tts_sse_head(conn)
      write_tts_sse(
        conn, "data: {\"code\":\"InvalidApiKey\",\"message\":\"Invalid API key\",\"request_id\":\"r\"}\n\n",
      )
    },
    async fn(port) {
      let tts = http_tts(port)
      tts.send_text("hi")
      tts.commit()
      match tts.next_event() {
        Some(@ports.TtsEvent::Failed(code~, retryable~, ..)) => {
          assert_eq(code, "tts_auth_failed")
          assert_false(retryable)
        }
        _ => fail("an in-stream error object must surface as Failed")
      }
      tts.close()
    },
  )
}

///|
/// A data line that is not JSON fails the request without retry.
async test "a malformed data line becomes a non-retryable failure" {
  with_http_tts_server(
    async fn(_request, conn) {
      let _ = conn.text.read_all() catch { _ => "" }
      send_tts_sse_head(conn)
      write_tts_sse(conn, "data: not json at all\n\n")
    },
    async fn(port) {
      let tts = http_tts(port)
      tts.send_text("hi")
      tts.commit()
      match tts.next_event() {
        Some(@ports.TtsEvent::Failed(code~, retryable~, ..)) => {
          assert_eq(code, "tts_invalid_frame")
          assert_false(retryable)
        }
        _ => fail("a bad data line must surface as Failed")
      }
      tts.close()
    },
  )
}

///|
/// A disconnect before the completion marker is a transport failure.
async test "a disconnect before completion is a transport failure" {
  with_http_tts_server(
    async fn(_request, conn) {
      let _ = conn.text.read_all() catch { _ => "" }
      send_tts_sse_head(conn)
      write_tts_sse(
        conn, "data: {\"output\":{\"audio\":{\"data\":\"PARTIAL\"},\"finish_reason\":null}}\n\n",
      )
    },
    async fn(port) {
      let tts = http_tts(port)
      tts.send_text("hi")
      tts.commit()
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => assert_eq(chunk.data, "PARTIAL")
        _ => fail("the partial chunk should arrive first")
      }
      match tts.next_event() {
        Some(@ports.TtsEvent::Failed(code~, retryable~, ..)) => {
          assert_eq(code, "tts_transport_error")
          assert_true(retryable)
        }
        _ => fail("EOF before completion must surface as a transport failure")
      }
      tts.close()
    },
  )
}

///|
/// `send_text` without `commit` sends nothing, and a commit of an empty
/// buffer starts no request.
async test "text is buffered until commit and an empty commit is a no-op" {
  let requests = Ref(0)
  with_http_tts_server(
    async fn(_request, conn) {
      let _ = conn.text.read_all() catch { _ => "" }
      requests.val = requests.val + 1
      send_tts_sse_head(conn)
      write_tts_sse(
        conn, "data: {\"output\":{\"audio\":{\"data\":\"ONCE\"},\"finish_reason\":\"stop\"}}\n\n",
      )
    },
    async fn(port) {
      let tts = http_tts(port)
      tts.send_text("buffered only")
      @async.sleep(100)
      assert_eq(requests.val, 0)
      tts.commit()
      match tts.next_event() {
        Some(@ports.TtsEvent::Audio(chunk)) => assert_eq(chunk.data, "ONCE")
        _ => fail("the committed text should synthesize")
      }
      match tts.next_event() {
        Some(@ports.TtsEvent::Completed) => ()
        _ => fail("the request should complete")
      }
      tts.commit()
      @async.sleep(100)
      assert_eq(requests.val, 1)
      tts.close()
    },
  )
}

///|
async test "the request body names the model, text, voice and language" {
  let body = encode_http_tts_request(
    model="qwen3-tts-flash",
    text="你好",
    voice="Cherry",
    language_type="Chinese",
  ).stringify()
  assert_true(body.contains("\"model\":\"qwen3-tts-flash\""))
  assert_true(body.contains("\"text\":\"你好\""))
  assert_true(body.contains("\"voice\":\"Cherry\""))
  assert_true(body.contains("\"language_type\":\"Chinese\""))
}

///|
async test "the capability matches the realtime tts shape" {
  let capability = DashScopeHttpTts::capability(
    DashScopeHttpTts::new(HttpTtsConfig::new(api_key="k", model="m")),
  )
  assert_eq(capability.output_format, dashscope_tts_capability().output_format)
  assert_eq(capability.interruptible, true)
}
