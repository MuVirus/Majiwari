///|
/// One message in a chat-completions request. The role is a closed set so a
/// caller cannot smuggle provider-specific fields through the port.
#derive(Eq, Debug)
pub(all) enum LlmRole {
  System
  User
  Assistant
}

///|
pub fn LlmRole::to_token(self : LlmRole) -> String {
  match self {
    System => "system"
    User => "user"
    Assistant => "assistant"
  }
}

///|
/// One chat message. Content is plain text: tools, images and multi-part
/// content are deliberately outside the first version of the port.
#derive(Eq, Debug)
pub(all) struct LlmMessage {
  role : LlmRole
  content : String
}

///|
/// A minimal chat-completions request. `model` is optional so the adapter can
/// fall back to its configured model; an empty array of messages is still a
/// valid request and is left for the adapter to reject.
#derive(Eq, Debug)
pub(all) struct LlmRequest {
  messages : Array[LlmMessage]
  model : String?
}

///|
/// A non-streaming reply. `model` is whatever the endpoint reported, when it
/// reports one; it is informational and never required.
#derive(Eq, Debug)
pub(all) struct LlmReply {
  text : String
  model : String?
}

///|
/// Why one completion failed. `code` is a stable internal token, not a
/// northbound error code; `timeout` is one of its values. `retryable` tells the
/// caller whether repeating the same request could succeed.
#derive(Eq, Debug)
pub(all) struct LlmFailure {
  code : String
  message : String
  retryable : Bool
}

///|
/// Stable `LlmFailure.code` values. They never cross the wire.
pub let llm_code_timeout : String = "timeout"

///|
pub let llm_code_http_status : String = "http_status"

///|
pub let llm_code_transport : String = "transport"

///|
pub let llm_code_malformed : String = "malformed"

///|
/// A vendor-neutral text-model port: one request in, one reply out.
///
/// The port describes only the OpenAI-compatible chat-completions shape. It
/// carries no endpoint, vendor name or authentication field; those live in a
/// concrete adapter and its deployment configuration. Tools, streaming and
/// multi-turn session state are outside this first version.
pub(open) trait LlmPort {
  async fn complete(Self, request : LlmRequest) -> Result[LlmReply, LlmFailure]
}
