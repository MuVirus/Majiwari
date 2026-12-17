///|
/// The non-realtime Qwen-TTS HTTP endpoint. One POST per synthesis request;
/// the reply is an SSE stream whose `data:` lines carry base64 PCM chunks and
/// a final `finish_reason: "stop"`.
///
/// See
/// [0018](../../docs/decisions/0018-http-tts-adapter.md).
pub let dashscope_http_tts_endpoint : String = "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation"

///|
/// Configuration for one HTTP synthesis stream.
///
/// Everything a deployment may vary is here: the endpoint can point at a
/// compatible server, and the model id stays out of the port types.
pub(all) struct HttpTtsConfig {
  api_key : String
  endpoint : String
  model : String
  voice : String
  /// Language hint sent with the text; the upstream default is `Auto`.
  language_type : String
  /// Deadline for one synthesis POST: connect, write, and response headers.
  open_timeout_ms : Int32
  /// How long one SSE line read waits before `next_event` starts a new one.
  read_timeout_ms : Int32
}

///|
pub fn HttpTtsConfig::new(
  api_key~ : String,
  endpoint~ : String = dashscope_http_tts_endpoint,
  model~ : String,
  voice~ : String = tts_default_voice,
  language_type~ : String = tts_default_language,
  open_timeout_ms~ : Int32 = 10000,
  read_timeout_ms~ : Int32 = 60000,
) -> HttpTtsConfig {
  {
    api_key,
    endpoint,
    model,
    voice,
    language_type,
    open_timeout_ms,
    read_timeout_ms,
  }
}

///|
/// The body of one synthesis POST. The upstream picks the audio format
/// itself; the documented streaming chunks are PCM 24 kHz 16-bit mono, which
/// is exactly what the gateway downlink declares, so the adapter never
/// negotiates a format.
pub fn encode_http_tts_request(
  model~ : String,
  text~ : String,
  voice~ : String = tts_default_voice,
  language_type~ : String = tts_default_language,
) -> Json {
  Json::object({
    "model": Json::string(model),
    "input": Json::object({
      "text": Json::string(text),
      "voice": Json::string(voice),
      "language_type": Json::string(language_type),
    }),
  })
}

///|
/// Keep a diagnostic string bounded: a failure text is meant for logs, not
/// display, and an endpoint can echo a long body.
fn bounded(text : String, limit : Int32) -> String {
  if text.length() <= limit {
    text
  } else if limit <= 0 {
    ""
  } else {
    text[:limit - 1].to_owned() + "…"
  }
}

///|
/// What the reader takes from the inbox: a synthesis request tagged with the
/// epoch it was queued at, or a wakeup from `close`.
priv enum InboxMessage {
  Synthesize(text~ : String, epoch~ : Int32)
  Wake
}

///|
/// One outcome of racing an SSE line read against interrupt and close.
priv enum HttpReadOutcome {
  ReadLine(String?)
  ReadInterrupted
  ReadTimedOut
  ReadFailed(String)
}

///|
/// One outcome of racing a synthesis POST against interrupt and close.
priv enum HttpStartOutcome {
  StartResponse(
    response~ : @http.ResponseHeader,
    conn~ : @http.ClientConnection,
  )
  StartCancelled
}

///|
/// One live synthesis stream against a non-realtime Qwen-TTS HTTP model.
///
/// One instance serves one session. The single reader task (`next_event`)
/// owns every upstream connection: producers only buffer text, bump an epoch,
/// or enqueue a request, so no producer holds a lock across upstream I/O. One
/// `commit` is one POST; the SSE reply is drained into `Audio` chunks and one
/// `Completed`. `interrupt` bumps the epoch, which invalidates the response
/// in flight (its chunks and completion are dropped locally) and the requests
/// still queued; the next `commit` starts fresh.
pub struct DashScopeHttpTts {
  config : HttpTtsConfig
  /// Serializes `buffered` and `epoch` updates across producers.
  send_lock : @async.Mutex
  mut closed : Bool
  mut buffered : String
  /// The response currently being drained; `None` while idle.
  mut conn : @http.ClientConnection?
  /// The epoch the in-flight response was started at.
  mut response_epoch : Int32
  /// Bumped by `interrupt` and `close`; stale requests and chunks are
  /// dropped by comparing against it.
  mut epoch : Int32
  /// Events decoded but not yet delivered, in order.
  ready : Array[@ports.TtsEvent]
  priv inbox : @aqueue.Queue[InboxMessage]
  wake : @async.Cond
  /// True while the reader is inside a cancellable upstream read; `close`
  /// must not close the socket underneath it.
  mut reading : Bool
}

///|
pub fn DashScopeHttpTts::new(config : HttpTtsConfig) -> DashScopeHttpTts {
  {
    config,
    send_lock: @async.Mutex(),
    closed: false,
    buffered: "",
    conn: None,
    response_epoch: 0,
    epoch: 0,
    ready: [],
    inbox: @aqueue.Queue(kind=Unbounded),
    wake: @async.Cond(),
    reading: false,
  }
}

///|
fn DashScopeHttpTts::push_failure(
  self : DashScopeHttpTts,
  code : String,
  message : String,
  retryable : Bool,
) -> Unit {
  self.ready.push(@ports.TtsEvent::Failed(code~, message~, retryable~))
}

///|
/// Drop the in-flight response. Only the reader calls this, and only when it
/// is not inside a read on that connection.
fn DashScopeHttpTts::end_request(self : DashScopeHttpTts) -> Unit {
  match self.conn {
    Some(conn) => {
      conn.close()
      self.conn = None
    }
    None => ()
  }
}

///|
/// Read one SSE line, racing it against interrupt, close, and the read
/// deadline. The loser branch of `@async.any` is cancelled, which unwinds the
/// socket read, so the winner may close the connection afterwards.
async fn DashScopeHttpTts::read_sse_line(
  self : DashScopeHttpTts,
) -> HttpReadOutcome {
  let conn = match self.conn {
    Some(conn) => conn
    None => return ReadFailed("no connection")
  }
  let entry_epoch = self.epoch
  self.reading = true
  let outcome = try
    @async.with_timeout_opt(self.config.read_timeout_ms) <| () => {
      @async.any([
        () => {
          let line = conn.text.read_line()
          HttpReadOutcome::ReadLine(line)
        },
        () => {
          if self.closed || self.epoch != entry_epoch {
            HttpReadOutcome::ReadInterrupted
          } else {
            self.wake.wait()
            HttpReadOutcome::ReadInterrupted
          }
        },
      ])
    }
  catch {
    error => {
      self.reading = false
      return ReadFailed(error.to_string())
    }
  }
  self.reading = false
  match outcome {
    None => ReadTimedOut
    Some(value) => value
  }
}

///|
/// Start one synthesis POST. On success the connection is stored for the
/// reader to drain; on failure a `Failed` event is queued and the adapter
/// goes back to idle, so the port stays usable for the next commit.
async fn DashScopeHttpTts::start_request(
  self : DashScopeHttpTts,
  text : String,
) -> Unit {
  let entry_epoch = self.epoch
  let headers : Map[@http.CaseInsensitiveString, String] = Map([
    (
      @http.CaseInsensitiveString("Authorization"),
      "Bearer " + self.config.api_key,
    ),
    (@http.CaseInsensitiveString("Content-Type"), "application/json"),
    (@http.CaseInsensitiveString("X-DashScope-SSE"), "enable"),
  ])
  let body = encode_http_tts_request(
    model=self.config.model,
    text~,
    voice=self.config.voice,
    language_type=self.config.language_type,
  ).stringify()
  self.reading = true
  let outcome = try
    @async.with_timeout_opt(self.config.open_timeout_ms) <| () => {
      @async.any([
        () => {
          let conn = @http.post_stream(self.config.endpoint, headers~)
          let response = {
            errdefer conn.close()
            conn.text.write(body)
            conn.end_request()
          }
          HttpStartOutcome::StartResponse(response~, conn~)
        },
        () => {
          if self.closed || self.epoch != entry_epoch {
            HttpStartOutcome::StartCancelled
          } else {
            self.wake.wait()
            HttpStartOutcome::StartCancelled
          }
        },
      ])
    }
  catch {
    error => {
      self.reading = false
      self.push_failure(
        "tts_connect_failed",
        "tts request failed: " + bounded(error.to_string(), 200),
        true,
      )
      return
    }
  }
  self.reading = false
  match outcome {
    None =>
      self.push_failure(
        "tts_connect_failed",
        "tts request timed out after " +
        self.config.open_timeout_ms.to_string() +
        " ms",
        true,
      )
    Some(StartCancelled) => ()
    Some(StartResponse(response~, conn~)) => {
      if self.closed || self.epoch != entry_epoch {
        conn.close()
        return
      }
      if response.code < 200 || response.code >= 300 {
        let detail = conn.text.read_all() catch { _ => "" }
        conn.close()
        let message = "HTTP " +
          response.code.to_string() +
          ": " +
          bounded(detail, 200)
        if response.code == 401 || response.code == 403 {
          self.push_failure("tts_auth_failed", message, false)
        } else {
          self.push_failure(
            "tts_upstream_error",
            message,
            response.code >= 500 || response.code == 429,
          )
        }
      } else {
        self.response_epoch = entry_epoch
        self.conn = Some(conn)
      }
    }
  }
}

///|
/// Translate one SSE line into zero, one, or two queued events. Blank lines,
/// comments, and the `event:`/`id:` framing are absorbed; a `data:` line
/// carries either an audio chunk, the completion marker, or an upstream
/// error object.
fn DashScopeHttpTts::handle_sse_line(
  self : DashScopeHttpTts,
  line : String,
) -> Unit {
  let stale = self.conn is Some(_) && self.epoch != self.response_epoch
  let trimmed = line.trim()
  if trimmed == "" ||
    trimmed.has_prefix(":") ||
    trimmed.has_prefix("event:") ||
    trimmed.has_prefix("id:") {
    return
  }
  guard trimmed.has_prefix("data:") else { return }
  let data = trimmed[5:].trim().to_owned()
  if data == "" {
    return
  }
  let parsed = @json.parse(data) catch {
    _ => {
      self.end_request()
      if !stale {
        self.push_failure(
          "tts_invalid_frame",
          "tts data line is not valid JSON: " + bounded(data, 120),
          false,
        )
      }
      return
    }
  }
  let map = match parsed {
    Json::Object(map) => map
    _ => {
      self.end_request()
      if !stale {
        self.push_failure(
          "tts_invalid_frame", "tts data line is not a JSON object", false,
        )
      }
      return
    }
  }
  // DashScope error objects carry a non-empty root `code`; success lines
  // carry an empty one.
  match map.get("code") {
    Some(Json::String(code)) =>
      if code != "" {
        let message = string_field(map, "message")
        let message = if message == "" { code } else { message }
        self.end_request()
        if !stale {
          if looks_like_auth(message) || looks_like_auth(code) {
            self.push_failure("tts_auth_failed", message, false)
          } else {
            self.push_failure("tts_upstream_error", message, true)
          }
        }
        return
      }
    _ => ()
  }
  let output = match map.get("output") {
    Some(Json::Object(output)) => output
    _ => return
  }
  let mut audio_data = ""
  match output.get("audio") {
    Some(Json::Object(audio)) =>
      match audio.get("data") {
        Some(Json::String(value)) => audio_data = value
        _ => ()
      }
    _ => ()
  }
  if audio_data != "" && !stale {
    self.ready.push(
      @ports.TtsEvent::Audio({ data: audio_data, format: tts_output_format(), }),
    )
  }
  match output.get("finish_reason") {
    Some(Json::String("stop")) => {
      self.end_request()
      if !stale {
        self.ready.push(@ports.TtsEvent::Completed)
      }
    }
    _ => ()
  }
}

///|
/// Drain one step of the in-flight response: read a line, decode it, and
/// queue the resulting events.
async fn DashScopeHttpTts::read_response_step(self : DashScopeHttpTts) -> Unit {
  match self.read_sse_line() {
    ReadLine(Some(line)) => self.handle_sse_line(line)
    ReadLine(None) => {
      // EOF before the completion marker.
      let stale = self.epoch != self.response_epoch
      self.end_request()
      if !stale {
        self.push_failure(
          "tts_transport_error", "upstream closed the synthesis stream before completion",
          true,
        )
      }
    }
    ReadInterrupted =>
      // Close or interrupt cancelled the read; the socket read is unwound,
      // so the connection can be dropped here.
      self.end_request()
    ReadTimedOut => ()
    ReadFailed(message) => {
      let stale = self.epoch != self.response_epoch
      self.end_request()
      if !stale {
        self.push_failure("tts_transport_error", message, true)
      }
    }
  }
}

///|
/// Block until the next audio chunk, completion, or failure. `None` means
/// the stream is closed.
pub async fn DashScopeHttpTts::next_event(
  self : DashScopeHttpTts,
) -> @ports.TtsEvent? {
  for ;; {
    if self.closed {
      return None
    }
    if !self.ready.is_empty() {
      return Some(self.ready.remove(0))
    }
    match self.conn {
      Some(_) => self.read_response_step()
      None =>
        match self.inbox.get() {
          Wake => ()
          Synthesize(text~, epoch~) =>
            if text != "" && epoch == self.epoch {
              self.start_request(text)
            }
        }
    }
  }
}

///|
/// Append text to the synthesis buffer. Nothing is sent until `commit`.
pub async fn DashScopeHttpTts::send_text(
  self : DashScopeHttpTts,
  text : String,
) -> Unit {
  self.send_lock.acquire()
  defer self.send_lock.release()
  if self.closed {
    return
  }
  self.buffered = self.buffered + text
}

///|
/// Ask the upstream to synthesize what is buffered now: one POST whose reply
/// the reader drains into `Audio` chunks and one `Completed`.
pub async fn DashScopeHttpTts::commit(self : DashScopeHttpTts) -> Unit {
  self.send_lock.acquire()
  defer self.send_lock.release()
  if self.closed || self.buffered == "" {
    return
  }
  let text = self.buffered
  self.buffered = ""
  self.inbox.put(Synthesize(text~, epoch=self.epoch))
}

///|
/// Drop buffered text and stop the response in flight: its remaining chunks
/// and its completion are dropped locally, and the next commit starts fresh.
pub async fn DashScopeHttpTts::interrupt(self : DashScopeHttpTts) -> Unit {
  self.send_lock.acquire()
  defer self.send_lock.release()
  if self.closed {
    return
  }
  self.buffered = ""
  self.epoch = self.epoch + 1
  self.wake.broadcast()
}

///|
/// End the stream. Safe to call more than once; a blocked reader is woken
/// and returns `None`.
pub async fn DashScopeHttpTts::close(self : DashScopeHttpTts) -> Unit {
  self.send_lock.acquire()
  defer self.send_lock.release()
  if self.closed {
    return
  }
  self.closed = true
  self.epoch = self.epoch + 1
  self.wake.broadcast()
  if !self.reading {
    self.end_request()
  }
  ignore(self.inbox.try_put(Wake) catch { _ => false })
}

///|
/// What this stream reads and writes: the same shape as the realtime TTS
/// adapter, because the documented HTTP chunks are PCM 24 kHz 16-bit mono.
pub fn DashScopeHttpTts::capability(
  _self : DashScopeHttpTts,
) -> @ports.Capability {
  dashscope_tts_capability()
}

///|
pub impl @ports.TtsPort for DashScopeHttpTts with fn send_text(self, text) {
  self.send_text(text)
}

///|
pub impl @ports.TtsPort for DashScopeHttpTts with fn commit(self) {
  self.commit()
}

///|
pub impl @ports.TtsPort for DashScopeHttpTts with fn interrupt(self) {
  self.interrupt()
}

///|
pub impl @ports.TtsPort for DashScopeHttpTts with fn close(self) {
  self.close()
}

///|
pub impl @ports.TtsPort for DashScopeHttpTts with fn next_event(self) {
  self.next_event()
}

///|
pub impl @ports.TtsPort for DashScopeHttpTts with fn capability(self) {
  self.capability()
}
