///|
/// Run `body` against a live DashScope session backed by a scripted WebSocket
/// server. The server answers the open handshake (`session.created` plus an
/// accepted `session.updated`), then hands its side to `script`.
async fn with_dashscope_session(
  script~ : async (@websocket.Conn) -> Unit,
  body~ : async (DashScopeSession) -> Unit,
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
      ws.send_text("{\"type\":\"session.created\"}")
      let _ = ws.recv().text.read_all()
      ws.send_text("{\"type\":\"session.updated\"}")
      script(ws)
    }
    let config : ProviderConfig = {
      api_key: "test",
      model: "qwen-audio-3.1-realtime-plus",
      endpoint: "ws://127.0.0.1:" + port.to_string() + "/",
      voice: "",
    }
    let session = DashScopeSession::open(config, "s-1", "")
    body(session)
    session.close()
  }
}

///|
/// An upstream speech-start must clear playback through the real read path,
/// not just through the event mapper.
async test "an upstream interruption becomes playback.clear in recv_event" {
  with_dashscope_session(
    script=async fn(ws) {
      ws.send_text(
        "{\"type\":\"input_audio_buffer.speech_started\",\"response_id\":\"r-1\"}",
      )
    },
    body=async fn(session) {
      match session.recv_event(1000) {
        Some(
          @ports.RealtimeEvent::Forward(
            event=@protocol.ServerEvent::PlaybackClear(reason~, ..),
          ),
        ) => assert_eq(reason, "user_interruption")
        _ => fail("speech_started must become playback.clear")
      }
    },
  )
}

///|
/// An empty audio partial must not own the response: the text channel still
/// supplies the one final the client sees.
async test "an empty audio partial does not swallow the text final" {
  with_dashscope_session(
    script=async fn(ws) {
      ws.send_text("{\"type\":\"response.created\",\"response_id\":\"r-1\"}")
      ws.send_text(
        "{\"type\":\"response.audio_transcript.delta\",\"delta\":\"\",\"response_id\":\"r-1\"}",
      )
      ws.send_text(
        "{\"type\":\"response.text.done\",\"text\":\"答案\",\"response_id\":\"r-1\"}",
      )
    },
    body=async fn(session) {
      assert_eq(session.recv_event(1000), None)
      assert_eq(session.recv_event(1000), None)
      match session.recv_event(1000) {
        Some(
          @ports.RealtimeEvent::Forward(
            event=@protocol.ServerEvent::TranscriptFinal(text~, ..),
          ),
        ) => assert_eq(text, "答案")
        _ => fail("the text final must reach the client")
      }
    },
  )
}

///|
/// A locked audio channel that never sends a final must not block the text
/// final; otherwise the client stays on the partial forever.
async test "audio partials do not block the only text final" {
  with_dashscope_session(
    script=async fn(ws) {
      ws.send_text("{\"type\":\"response.created\",\"response_id\":\"r-1\"}")
      ws.send_text(
        "{\"type\":\"response.audio_transcript.delta\",\"delta\":\"你\",\"response_id\":\"r-1\"}",
      )
      ws.send_text(
        "{\"type\":\"response.text.done\",\"text\":\"答案\",\"response_id\":\"r-1\"}",
      )
    },
    body=async fn(session) {
      assert_eq(session.recv_event(1000), None)
      match session.recv_event(1000) {
        Some(
          @ports.RealtimeEvent::Forward(
            event=@protocol.ServerEvent::TranscriptPartial(text~, ..),
          ),
        ) => assert_eq(text, "你")
        _ => fail("the audio partial should still stream")
      }
      match session.recv_event(1000) {
        Some(
          @ports.RealtimeEvent::Forward(
            event=@protocol.ServerEvent::TranscriptFinal(text~, ..),
          ),
        ) => assert_eq(text, "答案")
        _ => fail("the text final must reach the client")
      }
    },
  )
}

///|
/// Two `done` frames with no response id must collapse to one final; the second
/// read has nothing left to deliver.
async test "a double done without an id yields one final in recv_event" {
  with_dashscope_session(
    script=async fn(ws) {
      ws.send_text("{\"type\":\"response.created\"}")
      ws.send_text(
        "{\"type\":\"response.audio_transcript.done\",\"transcript\":\"答案\"}",
      )
      ws.send_text("{\"type\":\"response.text.done\",\"text\":\"答案\"}")
    },
    body=async fn(session) {
      assert_eq(session.recv_event(1000), None)
      match session.recv_event(1000) {
        Some(
          @ports.RealtimeEvent::Forward(
            event=@protocol.ServerEvent::TranscriptFinal(text~, ..),
          ),
        ) => assert_eq(text, "答案")
        _ => fail("the first done must reach the client")
      }
      assert_eq(session.recv_event(1000), None)
    },
  )
}

///|
/// A client interrupt must mark the transcript guard like an upstream VAD
/// interruption: a late final from the cancelled response is dropped, and the
/// next response is delivered normally.
async test "a client interrupt drops a late final until the next response" {
  let started = @aqueue.Queue(kind=Blocking(1))
  with_dashscope_session(
    script=async fn(ws) {
      ws.send_text("{\"type\":\"response.created\",\"response_id\":\"r-1\"}")
      started.put(())
      // Wait for the interrupt's `response.cancel` before emitting the late
      // `done`, so the test really exercises the client path.
      let _ = ws.recv().text.read_all()
      ws.send_text(
        "{\"type\":\"response.audio_transcript.done\",\"transcript\":\"迟到的回答\",\"response_id\":\"r-1\"}",
      )
      ws.send_text("{\"type\":\"response.created\",\"response_id\":\"r-2\"}")
      ws.send_text(
        "{\"type\":\"response.text.done\",\"text\":\"新的回答\",\"response_id\":\"r-2\"}",
      )
    },
    body=async fn(session) {
      started.get()
      assert_eq(session.recv_event(1000), None)
      session.interrupt()
      // The late final from r-1 belongs to the interrupted response.
      assert_eq(session.recv_event(1000), None)
      assert_eq(session.recv_event(1000), None)
      match session.recv_event(1000) {
        Some(
          @ports.RealtimeEvent::Forward(
            event=@protocol.ServerEvent::TranscriptFinal(text~, ..),
          ),
        ) => assert_eq(text, "新的回答")
        _ => fail("the next response's final must reach the client")
      }
    },
  )
}

///|
/// Two independent responses that say the same short answer without a response
/// id must both reach the client; only a double `done` in one response is
/// deduplicated.
async test "two id-less responses with the same answer are both delivered" {
  with_dashscope_session(
    script=async fn(ws) {
      ws.send_text("{\"type\":\"response.created\"}")
      ws.send_text(
        "{\"type\":\"response.audio_transcript.done\",\"transcript\":\"好的\"}",
      )
      ws.send_text("{\"type\":\"response.created\"}")
      ws.send_text("{\"type\":\"response.text.done\",\"text\":\"好的\"}")
    },
    body=async fn(session) {
      assert_eq(session.recv_event(1000), None)
      match session.recv_event(1000) {
        Some(
          @ports.RealtimeEvent::Forward(
            event=@protocol.ServerEvent::TranscriptFinal(text~, ..),
          ),
        ) => assert_eq(text, "好的")
        _ => fail("the first response's final must reach the client")
      }
      assert_eq(session.recv_event(1000), None)
      match session.recv_event(1000) {
        Some(
          @ports.RealtimeEvent::Forward(
            event=@protocol.ServerEvent::TranscriptFinal(text~, ..),
          ),
        ) => assert_eq(text, "好的")
        _ => fail("the second response's final must reach the client")
      }
    },
  )
}

///|
/// A plan note requested while a response streams waits for `response.done`,
/// then writes exactly one `conversation.item.create` and no `response.create`.
async test "context injection waits for the active response" {
  let created = @aqueue.Queue(kind=Blocking(1))
  let finished = @aqueue.Queue(kind=Blocking(1))
  let frames = @aqueue.Queue(kind=Blocking(2))
  with_dashscope_session(
    script=async fn(ws) {
      ws.send_text("{\"type\":\"response.created\",\"response_id\":\"r-1\"}")
      created.put(())
      finished.get()
      ws.send_text("{\"type\":\"response.done\",\"response_id\":\"r-1\"}")
      frames.put(ws.recv().text.read_all())
      let next = try
        @async.with_timeout_opt(300) <| () => { ws.recv().text.read_all() }
      catch {
        _ => None
      }
      match next {
        Some(text) => frames.put(text)
        None => ()
      }
    },
    body=async fn(session) {
      created.get()
      assert_eq(session.recv_event(1000), None)
      @async.with_task_group() <| group => {
        let injected = @aqueue.Queue(kind=Blocking(1))
        group.spawn_bg() <| () => {
          session.inject_context("计划")
          injected.put(())
        }
        @async.sleep(200)
        let early = injected.try_get() catch { _ => None }
        assert_true(early is None)
        finished.put(())
        assert_eq(session.recv_event(1000), None)
        injected.get()
      }
      let frame = frames.get()
      assert_true(frame.contains("\"conversation.item.create\""))
      assert_false(frame.contains("\"response.create\""))
      let extra = frames.try_get() catch { _ => None }
      assert_true(extra is None)
    },
  )
}
