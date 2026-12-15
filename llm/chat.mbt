///|
/// An OpenAI-compatible chat-completions client.
///
/// The type is intentionally vendor-neutral: the endpoint, key and model are
/// deployment parameters, so OpenRouter, a DashScope-compatible endpoint and
/// any other compatible server are the same code path. There is no default
/// base URL.
pub struct ChatClient {
  base_url : String
  /// Empty means the endpoint needs no authentication; no header is sent.
  api_key : String
  /// Default model used when a request does not name one.
  model : String
  timeout_ms : Int32
}

///|
pub fn ChatClient::new(
  base_url~ : String,
  api_key~ : String = "",
  model~ : String,
  timeout_ms~ : Int32 = 10000,
) -> ChatClient {
  { base_url: base_url.trim().to_owned(), api_key, model, timeout_ms, }
}

///|
/// The chat-completions endpoint under the configured base URL. A trailing
/// slash is tolerated so both `.../v1` and `.../v1/` work.
fn ChatClient::endpoint(self : ChatClient) -> String {
  let base = self.base_url
  if base.has_suffix("/") {
    base[:base.length() - 1].to_owned() + "/chat/completions"
  } else {
    base + "/chat/completions"
  }
}

///|
fn ChatClient::request_body(
  self : ChatClient,
  request : @ports.LlmRequest,
) -> Json {
  let messages : Array[Json] = []
  for message in request.messages {
    messages.push(
      Json::object({
        "role": Json::string(message.role.to_token()),
        "content": Json::string(message.content),
      }),
    )
  }
  let model = match request.model {
    Some(value) if value != "" => value
    _ => self.model
  }
  Json::object({
    "model": Json::string(model),
    "messages": Json::array(messages),
  })
}

///|
/// Keep an error message bounded: an endpoint can echo a long body, and the
/// failure text is meant for logs and degradation decisions, not display.
fn truncate(text : String, limit : Int32) -> String {
  if text.length() <= limit {
    text
  } else if limit <= 0 {
    ""
  } else {
    text[:limit - 1].to_owned() + "…"
  }
}

///|
fn malformed(message : String) -> @ports.LlmFailure {
  { code: @ports.llm_code_malformed, message, retryable: false, }
}

///|
/// Read the first choice's text out of a chat-completions response. Missing
/// fields are a malformed reply rather than an empty answer, so a planner never
/// treats a broken response as a valid one-step plan.
fn parse_reply(
  response : @http.ResponseHeader,
  body : @http.MessageBody,
) -> Result[@ports.LlmReply, @ports.LlmFailure] {
  if response.code < 200 || response.code >= 300 {
    let detail = body.text() catch { _ => "" }
    return Err(@ports.LlmFailure::{
      code: @ports.llm_code_http_status,
      message: "HTTP " +
      response.code.to_string() +
      ": " +
      truncate(detail, 200),
      retryable: response.code >= 500 || response.code == 429,
    })
  }
  let text = body.text() catch {
    _ => return Err(malformed("response body is not valid UTF-8"))
  }
  let parsed = @json.parse(text) catch {
    _ => return Err(malformed("response body is not valid JSON"))
  }
  let root = match parsed {
    Json::Object(map) => map
    _ => return Err(malformed("response body is not a JSON object"))
  }
  let choices = match root.get("choices") {
    Some(Json::Array(items)) => items
    _ => return Err(malformed("response has no choices"))
  }
  if choices.is_empty() {
    return Err(malformed("response has no choices"))
  }
  let message = match choices[0] {
    Json::Object(choice) =>
      match choice.get("message") {
        Some(Json::Object(message)) => message
        _ => return Err(malformed("choice has no message"))
      }
    _ => return Err(malformed("choice is not an object"))
  }
  let content = match message.get("content") {
    Some(Json::String(value)) => value
    _ => return Err(malformed("message has no text content"))
  }
  let model = match root.get("model") {
    Some(Json::String(value)) => Some(value)
    _ => None
  }
  Ok(@ports.LlmReply::{ text: content, model, })
}

///|
fn ChatClient::headers(
  self : ChatClient,
) -> Map[@http.CaseInsensitiveString, String] {
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers.set(@http.CaseInsensitiveString("Content-Type"), "application/json")
  if self.api_key != "" {
    headers.set(
      @http.CaseInsensitiveString("Authorization"),
      "Bearer " + self.api_key,
    )
  }
  headers
}

///|
fn ChatClient::stream_request_body(
  self : ChatClient,
  request : @ports.LlmStreamRequest,
) -> Result[Json, @ports.LlmFailure] {
  let messages : Array[Json] = []
  for turn in request.turns {
    match turn {
      @ports.LlmTurn::Text(role~, content~) =>
        messages.push(
          Json::object({
            "role": Json::string(role.to_token()),
            "content": Json::string(content),
          }),
        )
      @ports.LlmTurn::ToolCalls(calls~) => {
        let tool_calls : Array[Json] = []
        for call in calls {
          tool_calls.push(
            Json::object({
              "id": Json::string(call.id),
              "type": Json::string("function"),
              "function": Json::object({
                "name": Json::string(call.name),
                "arguments": Json::string(call.arguments),
              }),
            }),
          )
        }
        messages.push(
          Json::object({
            "role": Json::string("assistant"),
            "content": Json::null(),
            "tool_calls": Json::array(tool_calls),
          }),
        )
      }
      @ports.LlmTurn::ToolResult(call_id~, name~, content~) => {
        let fields : Map[String, Json] = {
          "role": Json::string("tool"),
          "tool_call_id": Json::string(call_id),
          "content": Json::string(content),
        }
        if name != "" {
          fields.set("name", Json::string(name))
        }
        messages.push(Json::object(fields))
      }
    }
  }
  let model = match request.model {
    Some(value) if value != "" => value
    _ => self.model
  }
  let fields : Map[String, Json] = {
    "model": Json::string(model),
    "messages": Json::array(messages),
    "stream": Json::boolean(true),
  }
  if !request.tools.is_empty() {
    let tools : Array[Json] = []
    for tool in request.tools {
      let schema = @json.parse(tool.parameters) catch {
        _ =>
          return Err(
            malformed("tool " + tool.name + " has invalid JSON parameters"),
          )
      }
      tools.push(
        Json::object({
          "type": Json::string("function"),
          "function": Json::object({
            "name": Json::string(tool.name),
            "description": Json::string(tool.description),
            "parameters": schema,
          }),
        }),
      )
    }
    fields.set("tools", Json::array(tools))
  }
  Ok(Json::object(fields))
}

///|
priv struct ToolCallState {
  mut id : String
  mut name : String
}

///|
priv enum LineOutcome {
  Line(String?)
  Cancelled
  TimedOut
  ReadFailed(String)
}

///|
priv enum StartOutcome {
  Response(response~ : @http.ResponseHeader, conn~ : @http.ClientConnection)
  StartCancelled
}

///|
priv struct ChatStream {
  client : ChatClient
  request : @ports.LlmStreamRequest
  mut conn : @http.ClientConnection?
  mut started : Bool
  mut finished : Bool
  mut cancelled : Bool
  pending : Array[@ports.LlmStreamEvent]
  mut model : String?
  tracked : Map[Int32, ToolCallState]
  cancel_signal : @async.Cond
  mut reading : Bool
}

///|
fn ChatStream::new(
  client : ChatClient,
  request : @ports.LlmStreamRequest,
) -> ChatStream {
  {
    client,
    request,
    conn: None,
    started: false,
    finished: false,
    cancelled: false,
    pending: [],
    model: None,
    tracked: Map([]),
    cancel_signal: @async.Cond(),
    reading: false,
  }
}

///|
fn ChatStream::close_connection(self : ChatStream) -> Unit {
  match self.conn {
    Some(conn) => {
      conn.close()
      self.conn = None
    }
    None => ()
  }
}

///|
fn ChatStream::fail(self : ChatStream, failure : @ports.LlmFailure) -> Unit {
  if self.finished {
    return
  }
  self.pending.push(
    @ports.LlmStreamEvent::Failed(
      code=failure.code,
      message=failure.message,
      retryable=failure.retryable,
    ),
  )
  self.finished = true
  self.close_connection()
}

///|
async fn ChatStream::start(self : ChatStream) -> Unit {
  self.started = true
  if self.cancelled {
    self.finished = true
    return
  }
  let body = match self.client.stream_request_body(self.request) {
    Ok(body) => body
    Err(failure) => {
      self.fail(failure)
      return
    }
  }
  let headers = self.client.headers()
  self.reading = true
  let outcome = try
    @async.with_timeout_opt(self.client.timeout_ms) <| () => {
      @async.any([
        () => {
          let conn = @http.post_stream(self.client.endpoint(), headers~)
          let response = {
            errdefer conn.close()
            conn.text.write(body.stringify())
            conn.end_request()
          }
          StartOutcome::Response(response~, conn~)
        },
        () => {
          if self.cancelled {
            StartOutcome::StartCancelled
          } else {
            self.cancel_signal.wait()
            StartOutcome::StartCancelled
          }
        },
      ])
    }
  catch {
    error => {
      self.reading = false
      self.fail(@ports.LlmFailure::{
        code: @ports.llm_code_transport,
        message: error.to_string(),
        retryable: true,
      })
      return
    }
  }
  self.reading = false
  match outcome {
    None =>
      self.fail(@ports.LlmFailure::{
        code: @ports.llm_code_timeout,
        message: "chat completion timed out after " +
        self.client.timeout_ms.to_string() +
        " ms",
        retryable: true,
      })
    Some(StartOutcome::StartCancelled) => {
      self.cancelled = true
      self.finished = true
    }
    Some(StartOutcome::Response(response~, conn~)) =>
      if response.code < 200 || response.code >= 300 {
        let detail = conn.text.read_all() catch { _ => "" }
        conn.close()
        self.fail(@ports.LlmFailure::{
          code: @ports.llm_code_http_status,
          message: "HTTP " +
          response.code.to_string() +
          ": " +
          truncate(detail, 200),
          retryable: response.code >= 500 || response.code == 429,
        })
      } else {
        self.conn = Some(conn)
      }
  }
}

///|
/// Read one line while racing it against cancellation and the request timeout.
/// The loser task is cancelled by `@async.any`, which unwinds the socket read.
async fn ChatStream::read_line(self : ChatStream) -> LineOutcome {
  let conn = match self.conn {
    Some(conn) => conn
    None => return ReadFailed("stream has no connection")
  }
  self.reading = true
  let outcome = try
    @async.with_timeout_opt(self.client.timeout_ms) <| () => {
      @async.any([
        () => {
          let line = conn.text.read_line()
          LineOutcome::Line(line)
        },
        () => {
          if self.cancelled {
            LineOutcome::Cancelled
          } else {
            self.cancel_signal.wait()
            LineOutcome::Cancelled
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
    None => TimedOut
    Some(outcome) => outcome
  }
}

///|
fn ChatStream::handle_chunk(self : ChatStream, data : String) -> Unit {
  let parsed = @json.parse(data) catch {
    _ => {
      self.fail(malformed("stream chunk is not valid JSON"))
      return
    }
  }
  let root = match parsed {
    Json::Object(map) => map
    _ => {
      self.fail(malformed("stream chunk is not a JSON object"))
      return
    }
  }
  match root.get("model") {
    Some(Json::String(value)) => self.model = Some(value)
    _ => ()
  }
  let choices = match root.get("choices") {
    Some(Json::Array(items)) => items
    _ => {
      self.fail(malformed("stream chunk has no choices"))
      return
    }
  }
  if choices.is_empty() {
    return
  }
  let choice = match choices[0] {
    Json::Object(map) => map
    _ => {
      self.fail(malformed("stream choice is not an object"))
      return
    }
  }
  let delta = match choice.get("delta") {
    Some(Json::Object(map)) => map
    _ => {
      self.fail(malformed("stream choice has no delta"))
      return
    }
  }
  match delta.get("content") {
    Some(Json::String(text)) =>
      if text != "" {
        self.pending.push(@ports.LlmStreamEvent::TextDelta(text~))
      }
    Some(Json::Null) | None => ()
    Some(_) => {
      self.fail(malformed("stream delta content is not a string"))
      return
    }
  }
  match delta.get("tool_calls") {
    Some(Json::Array(calls)) =>
      for pos, item in calls {
        let fields = match item {
          Json::Object(map) => map
          _ => {
            self.fail(malformed("stream tool call is not an object"))
            return
          }
        }
        let index = match fields.get("index") {
          Some(Json::Number(value, ..)) => value.to_int()
          Some(_) => {
            self.fail(malformed("stream tool call index is not a number"))
            return
          }
          None => pos
        }
        let new_id = match fields.get("id") {
          Some(Json::String(value)) if value != "" => Some(value)
          Some(Json::Null) | None => None
          Some(_) => {
            self.fail(malformed("stream tool call id is not a string"))
            return
          }
        }
        let function_fields = match fields.get("function") {
          Some(Json::Object(map)) => map
          Some(_) => {
            self.fail(malformed("stream tool call function is not an object"))
            return
          }
          None => Map([])
        }
        let new_name = match function_fields.get("name") {
          Some(Json::String(value)) if value != "" => Some(value)
          Some(Json::Null) | None => None
          Some(_) => {
            self.fail(malformed("stream tool call name is not a string"))
            return
          }
        }
        let arguments_delta = match function_fields.get("arguments") {
          Some(Json::String(value)) => value
          Some(Json::Null) | None => ""
          Some(_) => {
            self.fail(malformed("stream tool call arguments are not a string"))
            return
          }
        }
        let state = match self.tracked.get(index) {
          Some(state) => state
          None => {
            let state = ToolCallState::{ id: "", name: "", }
            self.tracked.set(index, state)
            state
          }
        }
        if new_id is Some(value) {
          state.id = value
        }
        if new_name is Some(value) {
          state.name = value
        }
        self.tracked.set(index, state)
        let id_changed = new_id is Some(_)
        let name_changed = new_name is Some(_)
        if id_changed || name_changed || arguments_delta != "" {
          self.pending.push(
            @ports.LlmStreamEvent::ToolCallDelta(
              id=if state.id == "" { None } else { Some(state.id) },
              name=if state.name == "" { None } else { Some(state.name) },
              arguments_delta~,
            ),
          )
        }
      }
    Some(Json::Null) | None => ()
    Some(_) => {
      self.fail(malformed("stream delta tool_calls is not an array"))
      return
    }
  }
}

///|
fn ChatStream::handle_sse_line(self : ChatStream, line : String) -> Unit {
  let trimmed = line.trim()
  if trimmed == "" || trimmed.has_prefix(":") {
    return
  }
  guard trimmed.has_prefix("data:") else { return }
  let data = trimmed[5:].trim().to_owned()
  if data == "[DONE]" {
    if !self.finished {
      self.pending.push(@ports.LlmStreamEvent::Completed(model=self.model))
      self.finished = true
      self.close_connection()
    }
  } else if data != "" {
    self.handle_chunk(data)
  }
}

///|
/// What the OpenAI-compatible chat client can do.
///
/// It is a text-modality dialogue part: it streams incrementally, calls
/// tools, and cancels work in flight. It reads and writes no media, so both
/// media formats are absent. Declared without naming a vendor so the assembly
/// layer can read it.
pub fn chat_model_capability() -> @ports.Capability {
  {
    direction: @ports.Direction::Duplex,
    modality: @ports.Modality::Text,
    streaming: { enabled: true, incremental: true, },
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
}

///|
pub impl @ports.LlmPort for ChatClient with fn stream(self, request) {
  ChatStream::new(self, request) as &@ports.LlmStreamPort
}

///|
impl @ports.LlmStreamPort for ChatStream with fn next_event(self) {
  if self.cancelled {
    return None
  }
  if !self.started {
    self.start()
  }
  for ;; {
    if self.cancelled {
      return None
    }
    if !self.pending.is_empty() {
      return Some(self.pending.remove(0))
    }
    if self.finished || self.conn is None {
      return None
    }
    match self.read_line() {
      Line(Some(line)) => self.handle_sse_line(line)
      Line(None) =>
        self.fail(@ports.LlmFailure::{
          code: @ports.llm_code_transport,
          message: "stream ended before completion",
          retryable: true,
        })
      Cancelled => {
        self.cancelled = true
        self.finished = true
        self.close_connection()
        return None
      }
      TimedOut =>
        self.fail(@ports.LlmFailure::{
          code: @ports.llm_code_timeout,
          message: "chat completion timed out after " +
          self.client.timeout_ms.to_string() +
          " ms",
          retryable: true,
        })
      ReadFailed(message) =>
        self.fail(@ports.LlmFailure::{
          code: @ports.llm_code_transport,
          message,
          retryable: true,
        })
    }
  }
}

///|
impl @ports.LlmStreamPort for ChatStream with fn cancel(self) {
  if self.cancelled {
    return ()
  }
  self.cancelled = true
  self.finished = true
  self.pending.clear()
  self.cancel_signal.broadcast()
  if !self.reading {
    self.close_connection()
  }
}

///|
impl @ports.LlmStreamPort for ChatStream with fn close(self) {
  self.cancelled = true
  self.finished = true
  self.pending.clear()
  self.cancel_signal.broadcast()
  if !self.reading {
    self.close_connection()
  }
}

///|
pub impl @ports.LlmPort for ChatClient with fn complete(self, request) {
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers.set(@http.CaseInsensitiveString("Content-Type"), "application/json")
  if self.api_key != "" {
    headers.set(
      @http.CaseInsensitiveString("Authorization"),
      "Bearer " + self.api_key,
    )
  }
  let outcome = try
    @async.with_timeout_opt(self.timeout_ms) <| () => {
      @http.post_json(self.endpoint(), self.request_body(request), headers~)
    }
  catch {
    error =>
      return Err(@ports.LlmFailure::{
        code: @ports.llm_code_transport,
        message: error.to_string(),
        retryable: true,
      })
  }
  match outcome {
    None =>
      Err(@ports.LlmFailure::{
        code: @ports.llm_code_timeout,
        message: "chat completion timed out after " +
        self.timeout_ms.to_string() +
        " ms",
        retryable: true,
      })
    Some((response, body)) => parse_reply(response, body)
  }
}
