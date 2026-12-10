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
