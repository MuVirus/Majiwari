///|
test "root facade exposes stable wire, message, runtime, and manifest APIs" {
  let request : @acp.RequestId = String("facade")
  let envelope = @acp.JsonRpcRequest::new(
    id=request,
    method_name="initialize",
    params=Json::object({ "protocolVersion": Json::number(1.0) }),
  )
  assert_eq(envelope.method_name, "initialize")
  let message = @acp.JsonRpcMessage::request(envelope)
  assert_eq(@acp.jsonrpc_decode(@acp.jsonrpc_encode(message)), message)

  let implementation : @acp.Implementation = {
    name: "facade",
    title: Omitted,
    version: "test",
    meta: Omitted,
  }
  assert_eq(
    @acp.implementation_from_json(@acp.implementation_to_json(implementation)),
    implementation,
  )

  let methods = @acp.acp_v1_method_manifest()
  assert_true(methods.length() == 25)
  assert_eq(methods[0].method_name, "initialize")

  let agent_request = @acp.decode_agent_request(
    "initialize",
    Some(Json::object({ "protocolVersion": Json::number(1.0) })),
  )
  assert_true(agent_request is Initialize(_))
  let client_notification = @acp.decode_client_notification(
    "$/cancel_request",
    Some(Json::object({ "requestId": Json::string("facade") })),
  )
  assert_true(client_notification is CancelRequest(_))

  let options = @acp.runtime_default_options()
  @acp.runtime_validate_options(options)
  let framed = @acp.framing_feed(
    @acp.framing_state(max_frame_bytes=128),
    b"{\"jsonrpc\":\"2.0\",\"method\":\"m\"}\n",
  )
  assert_eq(framed.frames.length(), 1)

  let error = @acp.JsonRpcError::auth_required()
  let response_id : @acp.ResponseId = String("response")
  let error_response = @acp.JsonRpcResponse::error(id=response_id, error~)
  assert_true(error_response is Error(_))
}

///|
/// A facade-only consumer can construct the initial runner states and the
/// session-update consumer fold through `@MuVirus/acp` alone, without
/// importing the agent, client, or protocol implementation packages.
test "root facade exposes initial runner states and the session-update fold" {
  let config : @acp.AgentProtocolConfig = {
    agent_capabilities: Omitted,
    auth_methods: Omitted,
    agent_info: Omitted,
  }
  let protocol = @acp.agent_protocol_state_new(config~)
  assert_eq(protocol.protocol_version, Omitted)
  let initial = @acp.agent_adapter_state_new(protocol~)
  assert_eq(
    initial,
    @acp.agent_adapter_state_new(
      protocol=@acp.agent_protocol_state_new(config~),
    ),
  )

  let awaiting = @acp.client_protocol_state_new(capabilities=Omitted)
  let ready = @acp.client_protocol_state_ready(capabilities=Omitted)
  assert_eq(awaiting.capabilities, Omitted)
  assert_true(awaiting != ready)
  let client_initial = @acp.client_adapter_state_new(protocol=awaiting)
  assert_eq(client_initial, @acp.client_adapter_state_new(protocol=awaiting))

  let fold = @acp.session_update_fold(known_modes=[])
  assert_eq(fold.known_modes.length(), 0)
  assert_eq(fold.user_messages.length(), 0)
  assert_eq(fold.agent_messages.length(), 0)
  assert_eq(fold.agent_thoughts.length(), 0)
  assert_eq(fold.tool_calls.length(), 0)
  assert_true(fold.plan is None)
  assert_true(fold.current_mode_id is None)
  assert_true(fold.usage is None)
}

///|
async test "root facade exposes the generic owner runner seam" {
  let owner_port : @acp.RuntimeOwnerPort[Unit, Unit, Unit, Unit] = {
    initial_state: (),
    admit_request: (_state, _id, _request) => {
      RuntimeOwnerRequestImmediate(completion={
        state: (),
        response: HandlerSuccess(Json::null()),
        effects: [],
      })
    },
    admit_notification: (_state, _notification) => {
      RuntimeOwnerNotificationImmediate(completion={ state: (), effects: [], })
    },
    execute: async fn(_invocation) {
      @async.pause()
      ()
    },
    execute_failure: (_state, _invocation) => (),
    execute_cancel: (_state, _invocation) => (),
    complete_request: (_state, _id, _invocation, _completion) => {
      state: (),
      response: HandlerSuccess(Json::null()),
      effects: [],
    },
    complete_notification: (_state, _invocation, _completion) => {
      state: (),
      effects: [],
    },
    plan_local_effect: _effect => RuntimeOwnerNoCommands,
    cancel_request: (_state, _id, _invocation) => ((), ()),
    abort: (_state, _task) => (),
  }
  let ports : @acp.RuntimePorts = {
    reader: {
      read: async fn(_size) {
        @async.pause()
        None
      },
    },
    writer: {
      write: async fn(_frame) {
        @async.pause()
        ()
      },
    },
    handlers: {
      request: async fn(_request) {
        @async.pause()
        HandlerSuccess(Json::null())
      },
      notification: async fn(_notification) {
        @async.pause()
        ()
      },
      response: async fn(_response) {
        @async.pause()
        ()
      },
      outbound_failure: None,
    },
    cancel_outbound: None,
    trace: _event => (),
  }
  @acp.connection_runtime_run_owner(
    ports,
    @acp.runtime_default_options(),
    owner_port,
  )
}
