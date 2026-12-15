///|
/// One live synthesis stream against a DashScope realtime TTS model.
///
/// Owns exactly one upstream WebSocket. One instance serves one session: the
/// caller opens it, appends text, commits, reads events, and closes it.
pub struct DashScopeTts {
  ws : @websocket.Conn
  config : TtsConfig
  mut closed : Bool
  /// The upstream ended the stream; every further read returns `None`.
  mut peer_closed : Bool
  /// True between `response.created` and `response.done`.
  mut response_active : Bool
  /// After `interrupt`, audio of the cancelled response is dropped until that
  /// response ends.
  mut dropping : Bool
  /// Serializes frame writes; text and control frames come from one task
  /// today, but the port does not forbid another caller.
  send_lock : @async.Mutex
}

///|
/// One read from the socket.
priv enum Incoming {
  Frame(String)
  /// The read timed out with no frame; it is not a failure.
  TimedOut
  /// The peer closed the stream.
  PeerClosed
}

///|
/// DashScope selects the model with a query parameter.
fn connect_url(config : TtsConfig) -> String {
  let separator = if config.endpoint.contains("?") { "&" } else { "?" }
  config.endpoint + separator + "model=" + config.model
}

///|
/// The header set the TTS endpoint requires: bearer auth only. Unlike ASR,
/// TTS does not take the realtime protocol opt-in header.
fn connect_headers(
  config : TtsConfig,
) -> Map[@http.CaseInsensitiveString, String] {
  Map([
    (@http.CaseInsensitiveString("Authorization"), "Bearer " + config.api_key),
  ])
}

///|
fn DashScopeTts::new(ws : @websocket.Conn, config : TtsConfig) -> DashScopeTts {
  {
    ws,
    config,
    closed: false,
    peer_closed: false,
    response_active: false,
    dropping: false,
    send_lock: @async.Mutex(),
  }
}

///|
/// Read one frame with a deadline. A timeout is not an error; a broken socket
/// is. A normal close (a close frame or EOF) is reported as `PeerClosed` so the
/// port can distinguish "no more events" from "the upstream failed".
async fn DashScopeTts::recv_frame(
  self : DashScopeTts,
  timeout_ms : Int32,
) -> Incoming raise TtsError {
  let frame = (@async.with_timeout_opt(timeout_ms) <| () => {
    self.ws.recv().text.read_all()
  }) catch {
    @websocket.ConnectionClosed(_, _) => return Incoming::PeerClosed
    @io.UnexpectedEof => return Incoming::PeerClosed
    error => raise Transport(error.to_string())
  }
  match frame {
    None => Incoming::TimedOut
    Some(text) => Incoming::Frame(text)
  }
}

///|
/// Translate one frame into zero or one port event, updating stream state.
///
/// `None` means the frame was absorbed (handshake, buffer lifecycle, item
/// bookkeeping) or the read timed out; `next_event` waits again.
async fn DashScopeTts::recv_event(
  self : DashScopeTts,
  timeout_ms : Int32,
) -> @ports.TtsEvent? raise TtsError {
  match self.recv_frame(timeout_ms) {
    TimedOut => None
    PeerClosed => {
      self.peer_closed = true
      None
    }
    Frame(text) =>
      match classify_frame(text) {
        Ignored => None
        ResponseStarted => {
          self.response_active = true
          None
        }
        Audio(data) =>
          if self.dropping {
            // Audio of the interrupted response; `response.done` closes the
            // dropping window.
            None
          } else if data == "" {
            None
          } else {
            Some(@ports.TtsEvent::Audio({ data, format: tts_output_format(), }))
          }
        ResponseDone => {
          self.response_active = false
          if self.dropping {
            // The boundary of the cancelled response: do not report Completed
            // for work the caller interrupted, and resume with the next one.
            self.dropping = false
            None
          } else {
            Some(@ports.TtsEvent::Completed)
          }
        }
        Failure(code~, message~, retryable~) =>
          Some(@ports.TtsEvent::Failed(code~, message~, retryable~))
      }
  }
}

///|
/// Open a stream and configure it.
///
/// Fails with `ConnectFailed` when the socket or TLS handshake fails and with
/// `SessionRejected` when the upstream answers the handshake with an error.
pub async fn DashScopeTts::open(
  config : TtsConfig,
) -> DashScopeTts raise TtsError {
  let ws = @websocket.connect(
    connect_url(config),
    headers=connect_headers(config),
  ) catch {
    error => raise ConnectFailed(error.to_string())
  }
  // Every failure from here on must drop the socket before propagating.
  errdefer ws.close()
  let tts = DashScopeTts::new(ws, config)
  // The upstream announces `session.created` before it accepts commands.
  let created = tts.recv_event(config.open_timeout_ms) catch {
    error => raise ConnectFailed(error.message())
  }
  match created {
    Some(@ports.TtsEvent::Failed(code~, message~, ..)) =>
      raise SessionRejected(code + ": " + message)
    _ => ()
  }
  tts.write(
    encode_session_update(
      voice=config.voice,
      language_type=config.language_type,
    ).stringify(),
  )
  // `session.updated` is absorbed, so acceptance is "the next frame is not an
  // error". A rejected `session.update` answers with `error` first.
  let accepted = tts.recv_event(config.open_timeout_ms) catch {
    error => raise ConnectFailed(error.message())
  }
  match accepted {
    Some(@ports.TtsEvent::Failed(code~, message~, ..)) =>
      raise SessionRejected(code + ": " + message)
    None =>
      if tts.peer_closed {
        raise ConnectFailed("upstream closed during the handshake")
      }
    _ => ()
  }
  tts
}

///|
async fn DashScopeTts::write(
  self : DashScopeTts,
  frame : String,
) -> Unit raise TtsError {
  self.send_lock.acquire()
  defer self.send_lock.release()
  self.ws.send_text(frame) catch {
    error => raise Transport(error.to_string())
  }
}

///|
/// Append text to the synthesis buffer.
pub async fn DashScopeTts::send_text(
  self : DashScopeTts,
  text : String,
) -> Unit {
  if self.closed || self.peer_closed {
    return
  }
  self.write(encode_text_append(text).stringify()) catch {
    _ => ()
  }
}

///|
/// Ask the upstream to synthesize what is buffered now.
pub async fn DashScopeTts::commit(self : DashScopeTts) -> Unit {
  if self.closed || self.peer_closed {
    return
  }
  self.write(encode_text_commit().stringify()) catch {
    _ => ()
  }
}

///|
/// Drop buffered text and stop the audio in flight.
///
/// The upstream documents no cancel event for TTS: `input_text_buffer.clear`
/// only drops text that has not started synthesizing, and a response already
/// in flight keeps sending `response.audio.delta`. So the adapter sends clear
/// and stops feeding the caller locally — it drops the audio of the cancelled
/// response up to and including its `response.done` (and suppresses its
/// `Completed`), then resumes with the next response on the same connection.
/// The upstream may keep synthesizing and billing the cancelled response; a
/// true upstream stop would require reconnecting, which this version does not
/// do.
///
/// An interrupt while no response is in flight still clears text buffered for
/// synthesis, but nothing is dropping, so the next response is not swallowed.
pub async fn DashScopeTts::interrupt(self : DashScopeTts) -> Unit {
  if self.closed || self.peer_closed {
    return
  }
  if self.response_active {
    self.dropping = true
  }
  self.write(encode_text_clear().stringify()) catch {
    _ => ()
  }
}

///|
/// End the session and close the socket. Safe to call more than once.
///
/// `session.finish` is the documented wrap-up; the close frame follows it so
/// the upstream flushes the current response instead of losing it to a dead
/// socket.
pub async fn DashScopeTts::close(self : DashScopeTts) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  if !self.peer_closed {
    self.write(encode_session_finish().stringify()) catch {
      _ => ()
    }
    let _ = self.ws.send_close() catch { _ => () }
  }
  self.ws.close()
}

///|
/// Block until the next audio chunk, completion, or failure. `None` means the
/// upstream closed.
pub async fn DashScopeTts::next_event(self : DashScopeTts) -> @ports.TtsEvent? {
  while true {
    if self.closed || self.peer_closed {
      return None
    }
    let event = self.recv_event(self.config.read_timeout_ms) catch {
      error =>
        return Some(
          @ports.TtsEvent::Failed(
            code=error.code(),
            message=error.message(),
            retryable=error.retryable(),
          ),
        )
    }
    match event {
      Some(value) => return Some(value)
      None => ()
    }
  }
  None
}

///|
/// What this stream reads and writes.
pub fn DashScopeTts::capability(_self : DashScopeTts) -> @ports.Capability {
  dashscope_tts_capability()
}

///|
pub impl @ports.TtsPort for DashScopeTts with fn send_text(self, text) {
  self.send_text(text)
}

///|
pub impl @ports.TtsPort for DashScopeTts with fn commit(self) {
  self.commit()
}

///|
pub impl @ports.TtsPort for DashScopeTts with fn interrupt(self) {
  self.interrupt()
}

///|
pub impl @ports.TtsPort for DashScopeTts with fn close(self) {
  self.close()
}

///|
pub impl @ports.TtsPort for DashScopeTts with fn next_event(self) {
  self.next_event()
}

///|
pub impl @ports.TtsPort for DashScopeTts with fn capability(self) {
  self.capability()
}
