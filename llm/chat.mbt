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
