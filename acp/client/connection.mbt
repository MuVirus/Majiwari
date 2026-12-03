///|
/// The closed set of typed results returned by stable Client-to-Agent
/// requests.  Constructor names are prefixed so this reply union cannot be
/// confused with the corresponding request constructors.
#derive(Eq, Debug)
pub(all) enum ClientReply {
  ClientReplyInitialize(InitializeResult)
  ClientReplyAuthenticate(AuthenticateResult)
  ClientReplyLogout(LogoutResult)
  ClientReplyNewSession(NewSessionResult)
  ClientReplyLoadSession(LoadSessionResult)
  ClientReplyResumeSession(ResumeSessionResult)
  ClientReplyForkSession(ForkSessionResult)
  ClientReplyListSessions(ListSessionsResult)
  ClientReplyDeleteSession(DeleteSessionResult)
  ClientReplyCloseSession(CloseSessionResult)
  ClientReplySetMode(SetSessionModeResult)
  ClientReplySetConfigOption(SetSessionConfigOptionResult)
  ClientReplyPrompt(PromptResult)
}

///|
pub extend ClientReply with Eq::{not_equal, equal}

///|
pub extend ClientReply with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Return the exact request method associated with a typed reply.
pub fn ClientReply::method_name(self : ClientReply) -> String {
  match self {
    ClientReplyInitialize(_) => "initialize"
    ClientReplyAuthenticate(_) => "authenticate"
    ClientReplyLogout(_) => "logout"
    ClientReplyNewSession(_) => "session/new"
    ClientReplyLoadSession(_) => "session/load"
    ClientReplyResumeSession(_) => "session/resume"
    ClientReplyForkSession(_) => "session/fork"
    ClientReplyListSessions(_) => "session/list"
    ClientReplyDeleteSession(_) => "session/delete"
    ClientReplyCloseSession(_) => "session/close"
    ClientReplySetMode(_) => "session/set_mode"
    ClientReplySetConfigOption(_) => "session/set_config_option"
    ClientReplyPrompt(_) => "session/prompt"
  }
}

///|
/// Explicit failures crossing the Client-to-Agent typed connection facade.
/// Runtime adapters may return these values from negotiated capability gates
/// or transport cancellation; the facade never converts them into success.
#derive(Eq, Debug)
pub(all) suberror ClientConnectionError {
  ClientConnectionUnsupportedVersion(method_name~ : String, version~ : Int32)
  ClientConnectionUnavailable(method_name~ : String)
  ClientConnectionCancelled(method_name~ : String)
  ClientConnectionTimeout(method_name~ : String, timeout_ms~ : Int32)
  ClientConnectionBrokerFailure(method_name~ : String)
  ClientConnectionReplyMismatch(
    method_name~ : String,
    expected~ : String,
    actual~ : String,
  )
}

///|
pub extend ClientConnectionError with Eq::{not_equal, equal}

///|
pub extend ClientConnectionError with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Stable v1 exposes only protocol version 1.  Reject an incompatible typed
/// request or broker result explicitly instead of silently negotiating a
/// version this facade cannot implement.
fn client_connection_require_v1(
  method_name : String,
  version : Int32,
) -> Unit raise ClientConnectionError {
  if version != @protocol_data.ACP_PROTOCOL_VERSION {
    raise ClientConnectionUnsupportedVersion(method_name~, version~)
  }
}

///|
/// A one-shot typed request transport.  It owns no request identifiers or
/// connection state; those remain with the runtime that implements it.
pub type ClientRequestBroker = async (AgentRequest) -> Result[
  ClientReply,
  ClientConnectionError,
]

///|
/// A one-shot typed notification transport.  Notifications have no reply,
/// and this facade deliberately keeps this port synchronous: a runtime may
/// accept the immutable notification intent into a bounded queue (or fail
/// fast); `Ok` does not claim that transport I/O has completed.
pub type ClientNotificationBroker = (AgentNotification) -> Result[
  Unit,
  ClientConnectionError,
]

///|
/// Opaque typed Client connection facade.  Only immutable broker closures are
/// retained; no mutable protocol state, request-id table, capability flags,
/// queue, task, global, or service locator is stored here.
pub struct ClientConnection {
  request_broker : ClientRequestBroker
  notification_broker : ClientNotificationBroker
}

///|
/// Construct one immutable Client connection around caller-owned typed
/// transport ports.  This is intentionally a one-shot constructor rather than
/// a builder or registration API.
pub fn client_connection(
  request_broker~ : ClientRequestBroker,
  notification_broker~ : ClientNotificationBroker,
) -> ClientConnection {
  { request_broker, notification_broker, }
}

///|
fn client_connection_exception(
  method_name~ : String,
  error : Error,
) -> ClientConnectionError {
  // `Task::wait` on a cancelled child raises this ordinary suberror; it is
  // the pre-0.22 `is_cancellation_error` cancellation shape. A signal aimed
  // at the current task is handled by `handle_cancellation` before this runs.
  if error is @async.WaitedTaskAlreadyCancelled {
    ClientConnectionCancelled(method_name~)
  } else {
    ClientConnectionBrokerFailure(method_name~)
  }
}

///|

///|
/// Recover the concrete connection error from the task-group `Error`
/// boundary, preserving the typed constructors the broker raises.
fn client_connection_error_of(
  error : Error,
  method_name : String,
) -> ClientConnectionError {
  match error {
    ClientConnectionError::ClientConnectionUnsupportedVersion(
      method_name~,
      version~,
    ) => ClientConnectionUnsupportedVersion(method_name~, version~)
    ClientConnectionError::ClientConnectionUnavailable(method_name~) =>
      ClientConnectionUnavailable(method_name~)
    ClientConnectionError::ClientConnectionCancelled(method_name~) =>
      ClientConnectionCancelled(method_name~)
    ClientConnectionError::ClientConnectionTimeout(method_name~, timeout_ms~) =>
      ClientConnectionTimeout(method_name~, timeout_ms~)
    ClientConnectionError::ClientConnectionBrokerFailure(method_name~) =>
      ClientConnectionBrokerFailure(method_name~)
    ClientConnectionError::ClientConnectionReplyMismatch(
      method_name~,
      expected~,
      actual~,
    ) => ClientConnectionReplyMismatch(method_name~, expected~, actual~)
    _ => ClientConnectionBrokerFailure(method_name~)
  }
}

///|
async fn client_connection_request(
  connection : ClientConnection,
  request : AgentRequest,
  method_name : String,
  timeout_ms? : Int32,
) -> ClientReply raise ClientConnectionError {
  let await_reply = async fn() -> ClientReply {
    // Cancellation is a runtime signal, not a catchable error since
    // `moonbitlang/async@0.22`; `handle_cancellation` turns it into `None` so
    // a cancelled broker still maps to `ClientConnectionCancelled`.
    let result = try
      @async.handle_cancellation(() => (connection.request_broker)(request))
    catch {
      error => raise client_connection_exception(method_name~, error)
    } noraise {
      value => value
    }
    match result {
      None => raise ClientConnectionCancelled(method_name~)
      Some(Ok(reply)) => reply
      Some(Err(error)) => raise error
    }
  }
  // The timeout path deliberately skips `handle_cancellation`: converting a
  // timeout-driven cancellation into `ClientConnectionCancelled` would fail
  // the task group and mask the deadline with the wrong typed error.
  let await_reply_raw = async fn() -> ClientReply {
    match (connection.request_broker)(request) {
      Ok(reply) => reply
      Err(error) => raise error
    }
  }
  match timeout_ms {
    Some(ms) if ms > 0 => {
      let outcome = try @async.with_timeout_opt(ms, await_reply_raw) catch {
        error => raise client_connection_error_of(error, method_name)
      } noraise {
        value => value
      }
      match outcome {
        Some(reply) => reply
        None => raise ClientConnectionTimeout(method_name~, timeout_ms=ms)
      }
    }
    _ =>
      try await_reply() catch {
        error => raise client_connection_error_of(error, method_name)
      } noraise {
        value => value
      }
  }
}

///|
fn client_connection_notification(
  connection : ClientConnection,
  notification : AgentNotification,
) -> Unit raise ClientConnectionError {
  match (connection.notification_broker)(notification) {
    Ok(_) => ()
    Err(error) => raise error
  }
}

///|
pub async fn ClientConnection::initialize(
  self : ClientConnection,
  params : InitializeParams,
  timeout_ms? : Int32,
) -> InitializeResult raise ClientConnectionError {
  client_connection_require_v1("initialize", params.protocol_version)
  match
    client_connection_request(
      self,
      Initialize(params),
      "initialize",
      timeout_ms?,
    ) {
    ClientReplyInitialize(result) => {
      client_connection_require_v1("initialize", result.protocol_version)
      result
    }
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="initialize",
        expected="initialize",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::authenticate(
  self : ClientConnection,
  params : AuthenticateParams,
  timeout_ms? : Int32,
) -> AuthenticateResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      Authenticate(params),
      "authenticate",
      timeout_ms?,
    ) {
    ClientReplyAuthenticate(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="authenticate",
        expected="authenticate",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::logout(
  self : ClientConnection,
  params : LogoutParams,
  timeout_ms? : Int32,
) -> LogoutResult raise ClientConnectionError {
  match client_connection_request(self, Logout(params), "logout", timeout_ms?) {
    ClientReplyLogout(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="logout",
        expected="logout",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::new_session(
  self : ClientConnection,
  params : NewSessionParams,
  timeout_ms? : Int32,
) -> NewSessionResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      SessionNew(params),
      "session/new",
      timeout_ms?,
    ) {
    ClientReplyNewSession(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="session/new",
        expected="session/new",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::load_session(
  self : ClientConnection,
  params : LoadSessionParams,
  timeout_ms? : Int32,
) -> LoadSessionResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      SessionLoad(params),
      "session/load",
      timeout_ms?,
    ) {
    ClientReplyLoadSession(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="session/load",
        expected="session/load",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::resume_session(
  self : ClientConnection,
  params : ResumeSessionParams,
  timeout_ms? : Int32,
) -> ResumeSessionResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      SessionResume(params),
      "session/resume",
      timeout_ms?,
    ) {
    ClientReplyResumeSession(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="session/resume",
        expected="session/resume",
        actual=reply.method_name(),
      )
  }
}

///|
/// Send `session/fork` and settle the forked session id.  Upstream unstable
/// (RFD session-fork, Draft); callers must first observe the `session.fork`
/// capability marker in the agent's initialize result.
pub async fn ClientConnection::fork_session(
  self : ClientConnection,
  params : ForkSessionParams,
  timeout_ms? : Int32,
) -> ForkSessionResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      SessionFork(params),
      "session/fork",
      timeout_ms?,
    ) {
    ClientReplyForkSession(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="session/fork",
        expected="session/fork",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::list_sessions(
  self : ClientConnection,
  params : ListSessionsParams,
  timeout_ms? : Int32,
) -> ListSessionsResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      SessionList(params),
      "session/list",
      timeout_ms?,
    ) {
    ClientReplyListSessions(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="session/list",
        expected="session/list",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::delete_session(
  self : ClientConnection,
  params : DeleteSessionParams,
  timeout_ms? : Int32,
) -> DeleteSessionResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      SessionDelete(params),
      "session/delete",
      timeout_ms?,
    ) {
    ClientReplyDeleteSession(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="session/delete",
        expected="session/delete",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::close_session(
  self : ClientConnection,
  params : CloseSessionParams,
  timeout_ms? : Int32,
) -> CloseSessionResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      SessionClose(params),
      "session/close",
      timeout_ms?,
    ) {
    ClientReplyCloseSession(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="session/close",
        expected="session/close",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::set_mode(
  self : ClientConnection,
  params : SetSessionModeParams,
  timeout_ms? : Int32,
) -> SetSessionModeResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      SessionSetMode(params),
      "session/set_mode",
      timeout_ms?,
    ) {
    ClientReplySetMode(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="session/set_mode",
        expected="session/set_mode",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::set_config_option(
  self : ClientConnection,
  params : SetSessionConfigOptionParams,
  timeout_ms? : Int32,
) -> SetSessionConfigOptionResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      SessionSetConfigOption(params),
      "session/set_config_option",
      timeout_ms?,
    ) {
    ClientReplySetConfigOption(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="session/set_config_option",
        expected="session/set_config_option",
        actual=reply.method_name(),
      )
  }
}

///|
pub async fn ClientConnection::prompt(
  self : ClientConnection,
  params : PromptParams,
  timeout_ms? : Int32,
) -> PromptResult raise ClientConnectionError {
  match
    client_connection_request(
      self,
      SessionPrompt(params),
      "session/prompt",
      timeout_ms?,
    ) {
    ClientReplyPrompt(result) => result
    reply =>
      raise ClientConnectionReplyMismatch(
        method_name="session/prompt",
        expected="session/prompt",
        actual=reply.method_name(),
      )
  }
}

///|
/// Emit the stable `session/cancel` notification.  No response is synthesized.
pub fn ClientConnection::cancel(
  self : ClientConnection,
  params : CancelParams,
) -> Unit raise ClientConnectionError {
  client_connection_notification(self, SessionCancel(params))
}

///|
/// Emit the bidirectional JSON-RPC cancellation notification.  Correlation
/// identifiers remain typed and are not converted through raw JSON.
pub fn ClientConnection::cancel_request(
  self : ClientConnection,
  request_id : RequestId,
) -> Unit raise ClientConnectionError {
  client_connection_notification(self, CancelRequest(request_id))
}
