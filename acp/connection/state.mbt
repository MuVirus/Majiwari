///|
using @jsonrpc {
  type RequestId,
  type JsonRpcId,
  type JsonRpcRequest,
  type JsonRpcNotification,
  type JsonRpcResponse,
  type JsonRpcError,
  type JsonRpcMessage,
}

///|
/// The lifecycle of a pure connection reducer.
#derive(Eq, Debug)
enum ConnectionPhase {
  ConnectionOpen
  ConnectionClosed(reason~ : String)
}

///|
pub extend ConnectionPhase with Eq::{not_equal, equal}

///|
pub extend ConnectionPhase with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// A request initiated by the local endpoint and awaiting its peer.
#derive(Eq, Debug)
struct PendingOutbound {
  id : RequestId
  method_name : String
  cancel_requested : Bool
}

///|
pub extend PendingOutbound with Eq::{not_equal, equal}

///|
pub extend PendingOutbound with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// A request initiated by the peer and awaiting local handler completion.
#derive(Eq, Debug)
struct PendingInbound {
  id : RequestId
  method_name : String
  cancel_requested : Bool
}

///|
pub extend PendingInbound with Eq::{not_equal, equal}

///|
pub extend PendingInbound with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// All mutable-looking connection data is carried explicitly in this value.
/// The reducer never mutates an input state's arrays; each transition copies
/// and updates its own arrays before returning a new state.
#derive(Eq, Debug)
struct ConnectionState {
  phase : ConnectionPhase
  outbound : Array[PendingOutbound]
  inbound : Array[PendingInbound]
  settled_outbound : Array[RequestId]
  settled_inbound : Array[RequestId]
}

///|
pub extend ConnectionState with Eq::{not_equal, equal}

///|
pub extend ConnectionState with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// The initial open state.
#warnings("-unused_value")
fn connection_state() -> ConnectionState {
  {
    phase: ConnectionOpen,
    outbound: [],
    inbound: [],
    settled_outbound: [],
    settled_inbound: [],
  }
}

///|
/// Events are data only.  Effects are represented by `ConnectionCommand` in
/// the reducer output and are interpreted by a runtime outside this package.
#derive(Eq, Debug)
#warnings("-unused_constructor")
enum ConnectionEvent {
  OutgoingRequest(JsonRpcRequest)
  OutgoingNotification(JsonRpcNotification)
  IncomingRequest(JsonRpcRequest)
  IncomingNotification(JsonRpcNotification)
  IncomingResponse(JsonRpcResponse)
  IncomingCompleted(id~ : RequestId, result~ : Json)
  IncomingFailed(id~ : RequestId, error~ : JsonRpcError)
  CancelOutbound(id~ : RequestId)
  CancelInbound(id~ : RequestId)
  Close(reason~ : String)
  Eof
}

///|
pub extend ConnectionEvent with Eq::{not_equal, equal}

///|
pub extend ConnectionEvent with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// The precise, closed reason set for one tolerated inbound wire
/// cancellation. An ACP `$/cancel_request` is best-effort by wire contract:
/// the receiver MAY cancel the matching activity, the only obligation is
/// that the original request still receives its response, and the contract
/// is silent on ids that were never seen or already settled. Real ACP
/// clients routinely send cancels that lose the race with an
/// already-delivered response, so every well-formed cancel of a non-live id
/// is a traced no-op instead of a connection failure.
#derive(Eq, Debug)
enum ConnectionCancelIgnoreReason {
  CancelUnknownRequest
  CancelAlreadySettled
  CancelAlreadyCancelled
}

///|
pub extend ConnectionCancelIgnoreReason with Eq::{not_equal, equal}

///|
pub extend ConnectionCancelIgnoreReason with @moonbitlang/core/debug.Debug::{
  to_repr,
}

///|
/// Intent-only commands.  No command owns an async task, queue, callback, or
/// dependency environment.
#derive(Eq, Debug)
enum ConnectionCommand {
  WriteMessage(JsonRpcMessage)
  DispatchRequest(JsonRpcRequest)
  DispatchNotification(JsonRpcNotification)
  CompleteOutbound(id~ : RequestId, response~ : JsonRpcResponse)
  FailOutbound(id~ : RequestId, reason~ : String)
  FailInbound(id~ : RequestId, reason~ : String, cancelled~ : Bool)
  CancelOutboundTask(id~ : RequestId)
  CancelInboundTask(id~ : RequestId)
  Trace(message~ : String)
  /// A tolerated inbound wire cancellation of a non-live id. This is a
  /// trace-only intent: no response, no state change, no native cancel.
  TraceCancelIgnored(id~ : RequestId, reason~ : ConnectionCancelIgnoreReason)
}

///|
pub extend ConnectionCommand with Eq::{not_equal, equal}

///|
pub extend ConnectionCommand with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// A pure transition result.
#derive(Eq, Debug)
struct ConnectionStep {
  state : ConnectionState
  commands : Array[ConnectionCommand]
}

///|
pub extend ConnectionStep with Eq::{not_equal, equal}

///|
pub extend ConnectionStep with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Reducer failures are structured and never converted into silent defaults.
#derive(Eq, Debug)
suberror ConnectionError {
  Closed(reason~ : String)
  AlreadyClosed(reason~ : String)
  DuplicateOutbound(id~ : RequestId)
  DuplicateInbound(id~ : RequestId)
  UnknownResponse(id~ : RequestId)
  DuplicateResponse(id~ : RequestId)
  LateResponse(id~ : RequestId)
  InvalidCancellation(reason~ : String)
  UnknownCancellation(id~ : RequestId)
  DuplicateCancellation(id~ : RequestId)
  UnknownInboundCompletion(id~ : RequestId)
  LateInboundCompletion(id~ : RequestId)
}

///|
pub extend ConnectionError with Eq::{not_equal, equal}

///|
pub extend ConnectionError with @moonbitlang/core/debug.Debug::{to_repr}
