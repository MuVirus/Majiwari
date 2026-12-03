///|
/// One immutable typed Agent-to-Client operation admitted by the v2 Client
/// adapter.  The invocation carries protocol data only; connection state
/// remains with the owner loop that supplied the admission state.  Envelope
/// correlation reuses `@jsonrpc.RequestId` because the invocation crosses the
/// shared JSON-RPC engine boundary.
#derive(Eq, Debug)
pub(all) enum ExperimentalV2ClientInvocation {
  RequestPermissionInvocation(
    id~ : @jsonrpc.RequestId,
    params~ : ExperimentalV2RequestPermissionRequest,
  )
  ElicitationCreateInvocation(
    id~ : @jsonrpc.RequestId,
    params~ : ExperimentalV2ElicitationCreateRequest,
  )
  SessionUpdateInvocation(params~ : ExperimentalV2UpdateSessionNotification)
  ElicitationCompleteInvocation(
    params~ : ExperimentalV2CompleteElicitationNotification,
  )
}

///|
pub extend ExperimentalV2ClientInvocation with Eq::{not_equal, equal}

///|
pub extend ExperimentalV2ClientInvocation with @moonbitlang/core/debug.Debug::{
  to_repr,
}

///|
/// The typed result of one executed invocation.  No wire response is produced
/// here; the owner loop serializes this completion through
/// `experimental_v2_client_adapter_complete`.
#derive(Eq, Debug)
pub(all) enum ExperimentalV2ClientCompletion {
  RequestPermissionCompleted(
    id~ : @jsonrpc.RequestId,
    result~ : Result[
      ExperimentalV2RequestPermissionResponse,
      ExperimentalV2ClientHandlerError,
    ],
  )
  ElicitationCreateCompleted(
    id~ : @jsonrpc.RequestId,
    result~ : Result[
      ExperimentalV2ElicitationCreateResponse,
      ExperimentalV2ClientHandlerError,
    ],
  )
  SessionUpdateCompleted(
    result~ : Result[Unit, ExperimentalV2ClientHandlerError],
  )
  ElicitationCompleteCompleted(
    result~ : Result[Unit, ExperimentalV2ClientHandlerError],
  )
}

///|
pub extend ExperimentalV2ClientCompletion with Eq::{not_equal, equal}

///|
pub extend ExperimentalV2ClientCompletion with @moonbitlang/core/debug.Debug::{
  to_repr,
}

///|
/// The stable wire method name of one typed invocation.  Runtime bridges use
/// it for trace intents only; it never replaces the typed completion.
pub fn experimental_v2_client_invocation_method_name(
  invocation : ExperimentalV2ClientInvocation,
) -> String {
  match invocation {
    RequestPermissionInvocation(id=_, params=_) => "session/request_permission"
    ElicitationCreateInvocation(id=_, params=_) => "elicitation/create"
    SessionUpdateInvocation(params=_) => "session/update"
    ElicitationCompleteInvocation(params=_) => "elicitation/complete"
  }
}

///|
/// Convert one executed handler's outcome into the typed completion result
/// without re-normalizing: the endpoint seam has already prefixed typed
/// failures with their method name, so they pass through unchanged and only a
/// foreign exception gets the generic application message.
async fn[T] experimental_v2_client_execute_call(
  handler : async () -> T,
) -> T raise ExperimentalV2ClientHandlerError {
  // Cancellation is a runtime signal, not a catchable error since
  // `moonbitlang/async@0.22`; `handle_cancellation` turns it into `None` so a
  // cancelled handler still completes as `Cancelled`.
  let result = try @async.handle_cancellation(() => handler()) catch {
    error =>
      raise match error {
        // `Task::wait` on a cancelled child raises this ordinary suberror;
        // it is the pre-0.22 `is_cancellation_error` cancellation shape.
        @async.WaitedTaskAlreadyCancelled =>
          ExperimentalV2ClientHandlerError::Cancelled
        ExperimentalV2ClientHandlerError::Application(message~) =>
          ExperimentalV2ClientHandlerError::Application(message~)
        ExperimentalV2ClientHandlerError::InvalidParams(message~) =>
          ExperimentalV2ClientHandlerError::InvalidParams(message~)
        ExperimentalV2ClientHandlerError::Cancelled =>
          ExperimentalV2ClientHandlerError::Cancelled
        ExperimentalV2ClientHandlerError::UnavailableOperation(method_name~) =>
          ExperimentalV2ClientHandlerError::UnavailableOperation(method_name~)
        _ =>
          ExperimentalV2ClientHandlerError::Application(
            message="client handler failed: " + error.to_string(),
          )
      }
  } noraise {
    value => value
  }
  match result {
    None => raise ExperimentalV2ClientHandlerError::Cancelled
    Some(value) => value
  }
}

///|
/// Execute one already-admitted typed operation against the endpoint.  This
/// function owns no protocol state and cannot emit stdout; it returns exactly
/// one typed completion for the owner loop, with service failures normalized
/// to the v2 Client handler error.
pub async fn experimental_v2_client_execute(
  invocation : ExperimentalV2ClientInvocation,
  endpoint : ExperimentalV2ClientEndpoint,
) -> ExperimentalV2ClientCompletion noraise {
  match invocation {
    RequestPermissionInvocation(id~, params~) =>
      RequestPermissionCompleted(
        id~,
        result=Ok(
          experimental_v2_client_execute_call(async fn() {
            endpoint.request_permission(params)
          }),
        ) catch {
          error => Err(error)
        },
      )
    ElicitationCreateInvocation(id~, params~) =>
      ElicitationCreateCompleted(
        id~,
        result=Ok(
          experimental_v2_client_execute_call(async fn() {
            endpoint.elicitation_create(params)
          }),
        ) catch {
          error => Err(error)
        },
      )
    SessionUpdateInvocation(params~) =>
      SessionUpdateCompleted(
        result=Ok(
          experimental_v2_client_execute_call(async fn() {
            endpoint.session_update(params)
          }),
        ) catch {
          error => Err(error)
        },
      )
    ElicitationCompleteInvocation(params~) =>
      ElicitationCompleteCompleted(
        result=Ok(
          experimental_v2_client_execute_call(async fn() {
            endpoint.elicitation_complete(params)
          }),
        ) catch {
          error => Err(error)
        },
      )
  }
}

///|
fn experimental_v2_client_failed_completion(
  invocation : ExperimentalV2ClientInvocation,
  error~ : ExperimentalV2ClientHandlerError,
) -> ExperimentalV2ClientCompletion {
  match invocation {
    RequestPermissionInvocation(id~, params=_) =>
      RequestPermissionCompleted(id~, result=Err(error))
    ElicitationCreateInvocation(id~, params=_) =>
      ElicitationCreateCompleted(id~, result=Err(error))
    SessionUpdateInvocation(params=_) =>
      SessionUpdateCompleted(result=Err(error))
    ElicitationCompleteInvocation(params=_) =>
      ElicitationCompleteCompleted(result=Err(error))
  }
}

///|
/// Synthesize the redacted typed failure completion for one invocation.  The
/// owner task boundary uses this when async execution itself fails before a
/// typed completion exists.
pub fn experimental_v2_client_failure_completion(
  invocation : ExperimentalV2ClientInvocation,
) -> ExperimentalV2ClientCompletion {
  experimental_v2_client_failed_completion(
    invocation,
    error=Application(message="client handler failed"),
  )
}

///|
/// Synthesize the typed cancellation completion for one invocation.  The
/// owner loop uses this when it grants an inbound cancellation so the wire id
/// settles through the normal completion path.
pub fn experimental_v2_client_cancel_completion(
  invocation : ExperimentalV2ClientInvocation,
) -> ExperimentalV2ClientCompletion {
  experimental_v2_client_failed_completion(invocation, error=Cancelled)
}
