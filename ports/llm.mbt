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
pub let llm_code_unsupported : String = "unsupported"

///|
/// A tool the model may call. `parameters` is the JSON Schema text for the
/// tool's arguments; the port keeps it opaque so no vendor wire type leaks in.
#derive(Eq, Debug)
pub(all) struct LlmTool {
  name : String
  description : String
  parameters : String
}

///|
/// One tool call with its complete argument text.
#derive(Eq, Debug)
pub(all) struct LlmToolCall {
  id : String
  name : String
  arguments : String
}

///|
/// One entry in a conversation that may include tool calls. Kept separate
/// from `LlmMessage` so existing message literals and `complete` stay
/// untouched.
#derive(Eq, Debug)
pub(all) enum LlmTurn {
  /// An ordinary chat message.
  Text(role~ : LlmRole, content~ : String)
  /// One assistant turn that requested one or more tools.
  ToolCalls(calls~ : Array[LlmToolCall])
  /// One tool result answering a call in the previous assistant turn.
  ToolResult(call_id~ : String, name~ : String, content~ : String)
}

///|
/// A streaming chat-completions request.
#derive(Eq, Debug)
pub(all) struct LlmStreamRequest {
  turns : Array[LlmTurn]
  model : String?
  tools : Array[LlmTool]
}

///|
/// One incremental event from a streaming completion.
#derive(Eq, Debug)
pub(all) enum LlmStreamEvent {
  /// Incremental assistant text.
  TextDelta(text~ : String)
  /// Incremental tool call. `id` and `name` identify the call once known and
  /// are repeated on subsequent deltas for the same call; `arguments_delta`
  /// is the next fragment of the argument JSON.
  ToolCallDelta(id~ : String?, name~ : String?, arguments_delta~ : String)
  /// The stream produced its terminal marker and finished normally.
  Completed(model~ : String?)
  /// The stream failed. `code` is a stable internal token and never a
  /// northbound error code.
  Failed(code~ : String, message~ : String, retryable~ : Bool)
}

///|
pub extend LlmStreamEvent with Eq::{not_equal, equal}

///|
pub extend LlmStreamEvent with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One in-flight streaming completion. The handle owns the upstream request;
/// `cancel` stops work in flight and discards events not yet read.
pub(open) trait LlmStreamPort {
  /// Block until the next event. `None` means the stream ended normally,
  /// failed, or was cancelled; normal completion emits `Completed` first.
  async fn next_event(Self) -> LlmStreamEvent?

  /// Cancel the request in flight. Idempotent; after this no further events
  /// are delivered.
  async fn cancel(Self) -> Unit

  /// Release resources. Safe to call more than once.
  async fn close(Self) -> Unit
}

///|
/// A vendor-neutral text-model port: one-shot completion for planning plus
/// incremental streaming with tool calls for conversation.
///
/// The port describes only the OpenAI-compatible chat-completions shape. It
/// carries no endpoint, vendor name or authentication field; those live in a
/// concrete adapter and its deployment configuration.
pub(open) trait LlmPort {
  /// One request in, one complete reply out.
  async fn complete(Self, request : LlmRequest) -> Result[LlmReply, LlmFailure]

  /// Start a streaming completion with optional tool declarations. The
  /// returned handle delivers text and tool call deltas as they arrive and
  /// can be cancelled while work is in flight.
  fn stream(Self, request : LlmStreamRequest) -> &LlmStreamPort
}
