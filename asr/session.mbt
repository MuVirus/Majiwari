///|
/// One live recognition stream against a DashScope realtime ASR model.
///
/// Owns exactly one upstream WebSocket. One instance serves one session: the
/// caller opens it, appends audio, reads events, and closes it.
pub struct DashScopeAsr {
  ws : @websocket.Conn
  config : AsrConfig
  mut closed : Bool
  /// The upstream ended the stream; every further read returns `None`.
  mut peer_closed : Bool
  /// True between the start of an utterance and its final transcript.
  mut utterance_active : Bool
  /// After `interrupt`, results of the cancelled utterance are dropped up to
  /// and including its final transcript.
  mut dropping : Bool
  /// Cumulative partial of the utterance being recognized. The final frame
  /// does not always repeat the text, so it is the fallback.
  mut last_partial : String
  /// Serializes frame writes; audio and control frames come from one task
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
fn connect_url(config : AsrConfig) -> String {
  let separator = if config.endpoint.contains("?") { "&" } else { "?" }
  config.endpoint + separator + "model=" + config.model
}

///|
/// The header set the ASR endpoint requires: bearer auth plus the realtime
/// protocol opt-in.
fn connect_headers(
  config : AsrConfig,
) -> Map[@http.CaseInsensitiveString, String] {
  Map([
    (@http.CaseInsensitiveString("Authorization"), "Bearer " + config.api_key),
    (@http.CaseInsensitiveString("OpenAI-Beta"), "realtime=v1"),
  ])
}

///|
fn DashScopeAsr::new(ws : @websocket.Conn, config : AsrConfig) -> DashScopeAsr {
  {
    ws,
    config,
    closed: false,
    peer_closed: false,
    utterance_active: false,
    dropping: false,
    last_partial: "",
    send_lock: @async.Mutex(),
  }
}

///|
/// Read one frame with a deadline. A timeout is not an error; a broken socket
/// is. A normal close (a close frame or EOF) is reported as `PeerClosed` so the
/// port can distinguish "no more events" from "the upstream failed".
async fn DashScopeAsr::recv_frame(
  self : DashScopeAsr,
  timeout_ms : Int32,
) -> Incoming raise AsrError {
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
async fn DashScopeAsr::recv_event(
  self : DashScopeAsr,
  timeout_ms : Int32,
) -> @ports.AsrEvent? raise AsrError {
  match self.recv_frame(timeout_ms) {
    TimedOut => None
    PeerClosed => {
      self.peer_closed = true
      None
    }
    Frame(text) =>
      match classify_frame(text) {
        Ignored => None
        SpeechStart => {
          self.utterance_active = true
          Some(@ports.AsrEvent::SpeechStarted)
        }
        Partial(fragment) =>
          if self.dropping {
            // A result of the interrupted utterance; its final clears the
            // dropping window.
            None
          } else if fragment == "" {
            None
          } else {
            self.utterance_active = true
            self.last_partial = fragment
            Some(
              @ports.AsrEvent::Transcript({
                text: fragment,
                is_final: false,
                start_ms: None,
                end_ms: None,
                confidence: None,
              }),
            )
          }
        Final(transcript) => {
          self.utterance_active = false
          if self.dropping {
            // The boundary of the cancelled utterance: drop its final and
            // resume with whatever the next utterance produces.
            self.dropping = false
            self.last_partial = ""
            None
          } else {
            let text = if transcript == "" {
              self.last_partial
            } else {
              transcript
            }
            self.last_partial = ""
            if text == "" {
              None
            } else {
              Some(
                @ports.AsrEvent::Transcript({
                  text,
                  is_final: true,
                  start_ms: None,
                  end_ms: None,
                  confidence: None,
                }),
              )
            }
          }
        }
        Failure(code~, message~, retryable~) =>
          Some(@ports.AsrEvent::Failed(code~, message~, retryable~))
      }
  }
}

///|
/// Open a stream and configure it.
///
/// Fails with `ConnectFailed` when the socket or TLS handshake fails and with
/// `SessionRejected` when the upstream answers the handshake with an error.
pub async fn DashScopeAsr::open(
  config : AsrConfig,
) -> DashScopeAsr raise AsrError {
  let ws = @websocket.connect(
    connect_url(config),
    headers=connect_headers(config),
  ) catch {
    error => raise ConnectFailed(error.to_string())
  }
  // Every failure from here on must drop the socket before propagating.
  errdefer ws.close()
  let asr = DashScopeAsr::new(ws, config)
  // The upstream announces `session.created` before it accepts commands.
  let created = asr.recv_event(config.open_timeout_ms) catch {
    error => raise ConnectFailed(error.message())
  }
  match created {
    Some(@ports.AsrEvent::Failed(code~, message~, ..)) =>
      raise SessionRejected(code + ": " + message)
    _ => ()
  }
  asr.write(encode_session_update().stringify())
  // `session.updated` is absorbed, so acceptance is "the next frame is not an
  // error". A rejected `session.update` answers with `error` first.
  let accepted = asr.recv_event(config.open_timeout_ms) catch {
    error => raise ConnectFailed(error.message())
  }
  match accepted {
    Some(@ports.AsrEvent::Failed(code~, message~, ..)) =>
      raise SessionRejected(code + ": " + message)
    None =>
      if asr.peer_closed {
        raise ConnectFailed("upstream closed during the handshake")
      }
    _ => ()
  }
  asr
}

///|
async fn DashScopeAsr::write(
  self : DashScopeAsr,
  frame : String,
) -> Unit raise AsrError {
  self.send_lock.acquire()
  defer self.send_lock.release()
  self.ws.send_text(frame) catch {
    error => raise Transport(error.to_string())
  }
}

///|
/// Append one base64 chunk of audio. The data is already base64 on the wire,
/// so it is forwarded unchanged.
pub async fn DashScopeAsr::send_audio(
  self : DashScopeAsr,
  data : String,
) -> Unit {
  if self.closed || self.peer_closed {
    return
  }
  self.write(encode_audio_append(data).stringify()) catch {
    _ => ()
  }
}

///|
/// Drop the current utterance locally.
///
/// The upstream documents no cancel event for ASR: only `session.finish` ends
/// the session, and that would kill the stream. So the adapter stops feeding
/// the caller instead — it drops the partials and the final of the utterance
/// that was in flight, then resumes with the next utterance on the same
/// connection. Audio already appended keeps being recognized; that result is
/// discarded exactly like a late final after `playback.clear`.
///
/// An interrupt while no utterance is in flight has nothing to drop, so the
/// next utterance is not swallowed.
pub fn DashScopeAsr::interrupt(self : DashScopeAsr) -> Unit {
  if self.utterance_active {
    self.dropping = true
    self.utterance_active = false
  }
  self.last_partial = ""
}

///|
/// End the session and close the socket. Safe to call more than once.
///
/// `session.finish` is the documented wrap-up; the close frame follows it so
/// the upstream flushes the utterance instead of losing it to a dead socket.
pub async fn DashScopeAsr::close(self : DashScopeAsr) -> Unit {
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
/// Block until the next transcript or failure. `None` means the upstream
/// closed.
pub async fn DashScopeAsr::next_event(self : DashScopeAsr) -> @ports.AsrEvent? {
  while true {
    if self.closed || self.peer_closed {
      return None
    }
    let event = self.recv_event(self.config.read_timeout_ms) catch {
      error =>
        return Some(
          @ports.AsrEvent::Failed(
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
/// What this stream reads and reports.
pub fn DashScopeAsr::capability(_self : DashScopeAsr) -> @ports.Capability {
  dashscope_asr_capability()
}

///|
pub impl @ports.AsrPort for DashScopeAsr with fn send_audio(self, data) {
  self.send_audio(data)
}

///|
pub impl @ports.AsrPort for DashScopeAsr with fn interrupt(self) {
  self.interrupt()
}

///|
pub impl @ports.AsrPort for DashScopeAsr with fn close(self) {
  self.close()
}

///|
pub impl @ports.AsrPort for DashScopeAsr with fn next_event(self) {
  self.next_event()
}

///|
pub impl @ports.AsrPort for DashScopeAsr with fn capability(self) {
  self.capability()
}
