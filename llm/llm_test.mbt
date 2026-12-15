///|
/// Start a loopback chat server and run `body` with its port. The server is
/// cancelled when the body returns, so each test owns one endpoint.
async fn with_chat_server(
  handler : async (@http.RequestHeader, @http.ServerConnection) -> Unit,
  body : async (UInt16) -> Unit,
) -> Unit {
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => { server.run_forever(handler) }
    @async.sleep(50)
    body(port)
  }
}

///|
async fn send_json(
  conn : @http.ServerConnection,
  code : Int32,
  body : String,
) -> Unit {
  conn.send_response(
    code,
    "OK",
    extra_headers=Map([
      (@http.CaseInsensitiveString("Content-Type"), "application/json"),
      (
        @http.CaseInsensitiveString("Content-Length"),
        @utf8.encode(body).length().to_string(),
      ),
    ]),
  )
  conn.text.write(body) catch {
    _ => ()
  }
}

///|
fn chat_url(port : UInt16) -> String {
  "http://127.0.0.1:" + port.to_string() + "/v1"
}

///|
fn header_value(headers : @http.Headers, name : String) -> String {
  match headers.get(@http.CaseInsensitiveString(name)) {
    Some(value) => value
    None => ""
  }
}

///|
fn user_request() -> @ports.LlmRequest {
  {
    messages: [
      @ports.LlmMessage::{ role: @ports.LlmRole::System, content: "be brief", },
      @ports.LlmMessage::{ role: @ports.LlmRole::User, content: "hi", },
    ],
    model: None,
  }
}

///|
async test "chat client posts to the base URL and reads the first choice" {
  let seen_path : Ref[String] = Ref("")
  let seen_auth : Ref[String] = Ref("")
  with_chat_server(
    async fn(request, conn) {
      seen_path.val = request.path
      seen_auth.val = header_value(request.headers, "Authorization")
      send_json(
        conn, 200, "{\"model\":\"m-1\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"hello\"}}]}",
      )
    },
    async fn(port) {
      let client = @llm.ChatClient::new(
        base_url=chat_url(port),
        api_key="secret",
        model="default-model",
      )
      match @ports.LlmPort::complete(client, user_request()) {
        Ok(reply) => {
          assert_eq(reply.text, "hello")
          assert_eq(reply.model, Some("m-1"))
        }
        Err(failure) => fail("completion should succeed: " + failure.message)
      }
      assert_eq(seen_path.val, "/v1/chat/completions")
      assert_eq(seen_auth.val, "Bearer secret")
    },
  )
}

///|
async test "a trailing slash on the base URL still posts to chat completions" {
  let seen_path : Ref[String] = Ref("")
  with_chat_server(
    async fn(request, conn) {
      seen_path.val = request.path
      send_json(conn, 200, "{\"choices\":[{\"message\":{\"content\":\"ok\"}}]}")
    },
    async fn(port) {
      let client = @llm.ChatClient::new(
        base_url=chat_url(port) + "/",
        model="m",
      )
      match @ports.LlmPort::complete(client, user_request()) {
        Ok(reply) => assert_eq(reply.text, "ok")
        Err(failure) => fail("completion should succeed: " + failure.message)
      }
      assert_eq(seen_path.val, "/v1/chat/completions")
    },
  )
}

///|
async test "a 200 response with a non-JSON body is a malformed reply" {
  with_chat_server(
    async fn(_request, conn) { send_json(conn, 200, "not json at all") },
    async fn(port) {
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      match @ports.LlmPort::complete(client, user_request()) {
        Err(failure) => {
          assert_eq(failure.code, @ports.llm_code_malformed)
          assert_true(failure.message.contains("not valid JSON"))
        }
        Ok(_) => fail("a 200 with a non-JSON body must fail")
      }
    },
  )
}

///|
async test "an empty API key sends no authorization header" {
  let seen_auth : Ref[String] = Ref("missing")
  with_chat_server(
    async fn(request, conn) {
      seen_auth.val = header_value(request.headers, "Authorization")
      send_json(conn, 200, "{\"choices\":[{\"message\":{\"content\":\"ok\"}}]}")
    },
    async fn(port) {
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      match @ports.LlmPort::complete(client, user_request()) {
        Ok(reply) => assert_eq(reply.text, "ok")
        Err(failure) => fail("completion should succeed: " + failure.message)
      }
      assert_eq(seen_auth.val, "")
    },
  )
}

///|
async test "a non-2xx response becomes a retryable http_status failure" {
  with_chat_server(
    async fn(_request, conn) { send_json(conn, 500, "{\"error\":\"boom\"}") },
    async fn(port) {
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      match @ports.LlmPort::complete(client, user_request()) {
        Err(failure) => {
          assert_eq(failure.code, @ports.llm_code_http_status)
          assert_true(failure.retryable)
          assert_true(failure.message.contains("500"))
        }
        Ok(_) => fail("a 500 must not be treated as a reply")
      }
    },
  )
}

///|
async test "a body without choices is a malformed reply" {
  with_chat_server(
    async fn(_request, conn) { send_json(conn, 200, "{\"model\":\"m\"}") },
    async fn(port) {
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      match @ports.LlmPort::complete(client, user_request()) {
        Err(failure) => assert_eq(failure.code, @ports.llm_code_malformed)
        Ok(_) => fail("a reply without choices must fail")
      }
    },
  )
}

///|
async test "a slow endpoint becomes a timeout failure" {
  with_chat_server(
    async fn(_request, conn) {
      @async.sleep(300)
      send_json(
        conn, 200, "{\"choices\":[{\"message\":{\"content\":\"late\"}}]}",
      )
    },
    async fn(port) {
      let client = @llm.ChatClient::new(
        base_url=chat_url(port),
        model="m",
        timeout_ms=50,
      )
      match @ports.LlmPort::complete(client, user_request()) {
        Err(failure) => {
          assert_eq(failure.code, @ports.llm_code_timeout)
          assert_true(failure.retryable)
        }
        Ok(_) => fail("a timeout must not be treated as a reply")
      }
    },
  )
}

///|
fn stream_request() -> @ports.LlmStreamRequest {
  {
    turns: [
      @ports.LlmTurn::Text(role=@ports.LlmRole::System, content="be brief"),
      @ports.LlmTurn::Text(role=@ports.LlmRole::User, content="hi"),
    ],
    model: None,
    tools: [],
  }
}

///|
async fn send_sse_head(conn : @http.ServerConnection) -> Unit {
  conn.send_response(
    200,
    "OK",
    extra_headers=Map([
      (@http.CaseInsensitiveString("Content-Type"), "text/event-stream"),
    ]),
  )
}

///|
async fn write_sse(conn : @http.ServerConnection, data : String) -> Unit {
  conn.text.write(data) catch {
    _ => ()
  }
  conn.flush_partial_data()
}

///|
async test "stream delivers text deltas as they arrive and completes on DONE" {
  let second_sent = Ref(false)
  with_chat_server(
    async fn(_request, conn) {
      send_sse_head(conn)
      write_sse(
        conn, "data: {\"model\":\"m-stream\",\"choices\":[{\"delta\":{\"content\":\"hel\"}}]}\n\n",
      )
      @async.sleep(150)
      second_sent.val = true
      write_sse(
        conn, "data: {\"choices\":[{\"delta\":{\"content\":\"lo\"}}]}\n\n",
      )
      write_sse(conn, "data: [DONE]\n\n")
    },
    async fn(port) {
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      let stream = @ports.LlmPort::stream(client, stream_request())
      match stream.next_event() {
        Some(@ports.LlmStreamEvent::TextDelta(text~)) => {
          assert_eq(text, "hel")
          assert_true(!second_sent.val)
        }
        _ => fail("first event should be the first text delta")
      }
      match stream.next_event() {
        Some(@ports.LlmStreamEvent::TextDelta(text~)) => assert_eq(text, "lo")
        _ => fail("second event should be the second text delta")
      }
      match stream.next_event() {
        Some(@ports.LlmStreamEvent::Completed(model~)) =>
          assert_eq(model, Some("m-stream"))
        _ => fail("third event should be Completed")
      }
      assert_eq(stream.next_event(), None)
      stream.close()
    },
  )
}

///|
async test "stream assembles tool call id, name and argument deltas" {
  let seen_body = Ref("")
  with_chat_server(
    async fn(_request, conn) {
      seen_body.val = conn.text.read_all() catch { _ => "" }
      send_sse_head(conn)
      write_sse(
        conn, "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"search\",\"arguments\":\"\"}}]}}]}\n\n",
      )
      write_sse(
        conn, "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"{\\\"q\\\":\"}}]}}]}\n\n",
      )
      write_sse(
        conn, "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"cats\\\"}\"}}]}}]}\n\n",
      )
      write_sse(conn, "data: [DONE]\n\n")
    },
    async fn(port) {
      let request : @ports.LlmStreamRequest = {
        turns: [
          @ports.LlmTurn::Text(role=@ports.LlmRole::User, content="find cats"),
          @ports.LlmTurn::ToolCalls(calls=[
            @ports.LlmToolCall::{
              id: "call_1",
              name: "search",
              arguments: "{\"q\":\"cats\"}",
            },
          ]),
          @ports.LlmTurn::ToolResult(
            call_id="call_1",
            name="search",
            content="ok",
          ),
        ],
        model: None,
        tools: [
          @ports.LlmTool::{
            name: "search",
            description: "search the web",
            parameters: "{\"type\":\"object\",\"properties\":{\"q\":{\"type\":\"string\"}}}",
          },
        ],
      }
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      let stream = @ports.LlmPort::stream(client, request)
      let args = StringBuilder()
      let mut call_deltas = 0
      for ;; {
        match stream.next_event() {
          Some(
            @ports.LlmStreamEvent::ToolCallDelta(id~, name~, arguments_delta~),
          ) => {
            call_deltas = call_deltas + 1
            assert_eq(id, Some("call_1"))
            assert_eq(name, Some("search"))
            args.write_string(arguments_delta)
          }
          Some(@ports.LlmStreamEvent::Completed(_)) => break
          _ => fail("unexpected stream event")
        }
      }
      assert_true(call_deltas >= 2)
      assert_eq(args.to_string(), "{\"q\":\"cats\"}")
      assert_eq(stream.next_event(), None)
      stream.close()
      assert_true(seen_body.val.contains("\"stream\":true"))
      assert_true(seen_body.val.contains("\"tools\""))
      assert_true(seen_body.val.contains("\"search\""))
      assert_true(seen_body.val.contains("\"tool_calls\""))
      assert_true(seen_body.val.contains("\"tool_call_id\":\"call_1\""))
    },
  )
}

///|
async test "stream maps a non-2xx response to an http_status failure" {
  with_chat_server(
    async fn(_request, conn) { send_json(conn, 500, "{\"error\":\"boom\"}") },
    async fn(port) {
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      let stream = @ports.LlmPort::stream(client, stream_request())
      match stream.next_event() {
        Some(@ports.LlmStreamEvent::Failed(code~, message~, retryable~)) => {
          assert_eq(code, @ports.llm_code_http_status)
          assert_true(retryable)
          assert_true(message.contains("500"))
        }
        _ => fail("non-2xx must surface as Failed")
      }
      assert_eq(stream.next_event(), None)
      stream.close()
    },
  )
}

///|
async test "stream maps a malformed chunk to a non-retryable failure" {
  with_chat_server(
    async fn(_request, conn) {
      send_sse_head(conn)
      write_sse(conn, "data: not json at all\n\n")
      write_sse(conn, "data: [DONE]\n\n")
    },
    async fn(port) {
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      let stream = @ports.LlmPort::stream(client, stream_request())
      match stream.next_event() {
        Some(@ports.LlmStreamEvent::Failed(code~, message~, retryable~)) => {
          assert_eq(code, @ports.llm_code_malformed)
          assert_true(!retryable)
          assert_true(message.contains("not valid JSON"))
        }
        _ => fail("a bad chunk must surface as Failed")
      }
      assert_eq(stream.next_event(), None)
      stream.close()
    },
  )
}

///|
async test "stream treats a disconnect before DONE as a retryable failure" {
  with_chat_server(
    async fn(_request, conn) {
      send_sse_head(conn)
      write_sse(
        conn, "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n",
      )
    },
    async fn(port) {
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      let stream = @ports.LlmPort::stream(client, stream_request())
      match stream.next_event() {
        Some(@ports.LlmStreamEvent::TextDelta(text~)) =>
          assert_eq(text, "partial")
        _ => fail("the partial delta should arrive first")
      }
      match stream.next_event() {
        Some(@ports.LlmStreamEvent::Failed(code~, message~, retryable~)) => {
          assert_eq(code, @ports.llm_code_transport)
          assert_true(retryable)
          assert_true(message.contains("ended"))
        }
        _ => fail("EOF before DONE must surface as a transport failure")
      }
      assert_eq(stream.next_event(), None)
      stream.close()
    },
  )
}

///|
async test "cancelling a stream stops in-flight reads and drops late events" {
  with_chat_server(
    async fn(_request, conn) {
      send_sse_head(conn)
      write_sse(
        conn, "data: {\"choices\":[{\"delta\":{\"content\":\"first\"}}]}\n\n",
      )
      @async.sleep(150)
      write_sse(
        conn, "data: {\"choices\":[{\"delta\":{\"content\":\"late\"}}]}\n\n",
      )
      write_sse(conn, "data: [DONE]\n\n")
    },
    async fn(port) {
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      let stream = @ports.LlmPort::stream(client, stream_request())
      match stream.next_event() {
        Some(@ports.LlmStreamEvent::TextDelta(text~)) =>
          assert_eq(text, "first")
        _ => fail("the first delta should arrive")
      }
      @async.with_task_group() <| group => {
        let task = group.spawn(() => stream.next_event())
        @async.sleep(30)
        stream.cancel()
        let next = task.wait()
        assert_eq(next, None)
      }
      assert_eq(stream.next_event(), None)
      stream.close()
    },
  )
}

///|
async test "cancelling before response headers aborts the in-flight request" {
  with_chat_server(
    async fn(_request, conn) {
      @async.sleep(150)
      let _ = conn
    },
    async fn(port) {
      let client = @llm.ChatClient::new(base_url=chat_url(port), model="m")
      let stream = @ports.LlmPort::stream(client, stream_request())
      @async.with_task_group() <| group => {
        let task = group.spawn(() => stream.next_event())
        @async.sleep(30)
        stream.cancel()
        assert_eq(task.wait(), None)
      }
      assert_eq(stream.next_event(), None)
      stream.close()
    },
  )
}
