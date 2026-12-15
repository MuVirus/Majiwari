///|
/// A scripted LlmPort double: one reply, an optional delay and the requests it
/// saw, so a test can assert both the outcome and the prompt.
struct FakeLlm {
  reply : Result[@ports.LlmReply, @ports.LlmFailure]
  mut delay_ms : Int32
  mut calls : Int32
  requests : Array[@ports.LlmRequest]
}

///|
fn FakeLlm::new(reply : Result[@ports.LlmReply, @ports.LlmFailure]) -> FakeLlm {
  { reply, delay_ms: 0, calls: 0, requests: [], }
}

///|
priv struct FakeLlmStream {
  mut emitted : Bool
  mut cancelled : Bool
}

///|
impl @ports.LlmStreamPort for FakeLlmStream with fn next_event(self) {
  if self.cancelled || self.emitted {
    return None
  }
  self.emitted = true
  Some(
    @ports.LlmStreamEvent::Failed(
      code=@ports.llm_code_unsupported,
      message="FakeLlm does not implement streaming",
      retryable=false,
    ),
  )
}

///|
impl @ports.LlmStreamPort for FakeLlmStream with fn cancel(self) {
  self.cancelled = true
  ()
}

///|
impl @ports.LlmStreamPort for FakeLlmStream with fn close(self) {
  self.cancelled = true
  ()
}

///|
pub impl @ports.LlmPort for FakeLlm with fn stream(self, _request) {
  let _ = self
  FakeLlmStream::{ emitted: false, cancelled: false, } as &@ports.LlmStreamPort
}

///|
pub impl @ports.LlmPort for FakeLlm with fn complete(self, request) {
  self.calls = self.calls + 1
  self.requests.push(request)
  if self.delay_ms > 0 {
    @async.sleep(self.delay_ms)
  }
  self.reply
}

///|
fn text_reply(text : String) -> Result[@ports.LlmReply, @ports.LlmFailure] {
  Ok(@ports.LlmReply::{ text, model: Some("fake"), })
}

///|
fn test_goal() -> @ports.Goal {
  { goal_id: "g-1", instruction: "先改接口再改页面", }
}

///|
async test "text planner turns a JSON reply into a normalized plan" {
  let fake = FakeLlm::new(
    text_reply(
      "{\"steps\":[{\"step_id\":\"s1\",\"instruction\":\"改接口\",\"depends_on\":[]},{\"step_id\":\"s2\",\"instruction\":\"改页面\",\"depends_on\":[\"s1\"]}]}",
    ),
  )
  let planner = @planner.TextPlanner::new(fake as &@ports.LlmPort)
  match @ports.PlannerPort::plan(planner, test_goal()) {
    Ok(plan) => {
      assert_eq(plan.goal_id, "g-1")
      assert_eq(plan.revision, 1)
      assert_eq(plan.steps.length(), 2)
      assert_eq(plan.steps[1].step_id, "s2")
      assert_eq(plan.steps[1].depends_on, ["s1"])
    }
    Err(message) => fail("a valid plan must pass: " + message)
  }
  assert_eq(fake.calls, 1)
  assert_true(fake.requests[0].messages[0].content.contains("JSON"))
  assert_eq(fake.requests[0].messages[1].content, "先改接口再改页面")
}

///|
async test "text planner accepts a fenced JSON reply" {
  let fake = FakeLlm::new(
    text_reply(
      "```json\n{\"steps\":[{\"step_id\":\"s1\",\"instruction\":\"一步\"}]}\n```",
    ),
  )
  let planner = @planner.TextPlanner::new(fake as &@ports.LlmPort)
  match @ports.PlannerPort::plan(planner, test_goal()) {
    Ok(plan) => assert_eq(plan.steps.length(), 1)
    Err(message) => fail("a fenced plan must pass: " + message)
  }
}

///|
async test "text planner extracts fenced JSON after leading prose" {
  let fake = FakeLlm::new(
    text_reply(
      "好的，计划如下：\n```json\n{\"steps\":[{\"step_id\":\"s1\",\"instruction\":\"一步\"}]}\n```\n如需调整请告诉我。",
    ),
  )
  let planner = @planner.TextPlanner::new(fake as &@ports.LlmPort)
  match @ports.PlannerPort::plan(planner, test_goal()) {
    Ok(plan) => assert_eq(plan.steps[0].instruction, "一步")
    Err(message) => fail("prose around a fence must not fail: " + message)
  }
}

///|
async test "text planner extracts a bare JSON object after prose" {
  let fake = FakeLlm::new(
    text_reply(
      "Sure! Here is the plan {\"steps\":[{\"step_id\":\"s1\",\"instruction\":\"一步\"}]} — done.",
    ),
  )
  let planner = @planner.TextPlanner::new(fake as &@ports.LlmPort)
  match @ports.PlannerPort::plan(planner, test_goal()) {
    Ok(plan) => assert_eq(plan.steps.length(), 1)
    Err(message) => fail("prose around bare JSON must not fail: " + message)
  }
}

///|
async test "text planner rejects a 200 reply whose JSON is broken" {
  let fake = FakeLlm::new(
    text_reply("Here you go: {\"steps\":[{\"step_id\":\"s1\",\"instruction\":}"),
  )
  let planner = @planner.TextPlanner::new(fake as &@ports.LlmPort)
  match @ports.PlannerPort::plan(planner, test_goal()) {
    Err(message) => assert_true(message.contains("not valid JSON"))
    Ok(_) => fail("broken JSON must be rejected")
  }
}

///|
async test "text planner rejects invalid JSON and illegal graphs" {
  let invalid = FakeLlm::new(text_reply("not json"))
  match
    @ports.PlannerPort::plan(
      @planner.TextPlanner::new(invalid as &@ports.LlmPort),
      test_goal(),
    ) {
    Err(message) => assert_true(message.contains("not valid JSON"))
    Ok(_) => fail("invalid JSON must be rejected")
  }
  let cycle = FakeLlm::new(
    text_reply(
      "{\"steps\":[{\"step_id\":\"a\",\"instruction\":\"A\",\"depends_on\":[\"b\"]},{\"step_id\":\"b\",\"instruction\":\"B\",\"depends_on\":[\"a\"]}]}",
    ),
  )
  match
    @ports.PlannerPort::plan(
      @planner.TextPlanner::new(cycle as &@ports.LlmPort),
      test_goal(),
    ) {
    Err(message) => assert_true(message.contains("cycle"))
    Ok(_) => fail("a cycle must be rejected")
  }
  let unknown = FakeLlm::new(
    text_reply(
      "{\"steps\":[{\"step_id\":\"a\",\"instruction\":\"A\",\"depends_on\":[\"missing\"]}]}",
    ),
  )
  match
    @ports.PlannerPort::plan(
      @planner.TextPlanner::new(unknown as &@ports.LlmPort),
      test_goal(),
    ) {
    Err(message) => assert_true(message.contains("unknown step"))
    Ok(_) => fail("an unknown dependency must be rejected")
  }
  let empty = FakeLlm::new(text_reply("{\"steps\":[]}"))
  match
    @ports.PlannerPort::plan(
      @planner.TextPlanner::new(empty as &@ports.LlmPort),
      test_goal(),
    ) {
    Err(message) => assert_true(message.contains("no steps"))
    Ok(_) => fail("an empty plan must be rejected")
  }
}

///|
async test "text planner reports an LLM failure as an error" {
  let fake = FakeLlm::new(
    Err(@ports.LlmFailure::{
      code: @ports.llm_code_http_status,
      message: "HTTP 500",
      retryable: true,
    }),
  )
  match
    @ports.PlannerPort::plan(
      @planner.TextPlanner::new(fake as &@ports.LlmPort),
      test_goal(),
    ) {
    Err(message) => assert_true(message.contains("http_status"))
    Ok(_) => fail("an LLM failure must propagate")
  }
}

///|
async test "text planner times out a slow model call" {
  let fake = FakeLlm::new(text_reply("{\"steps\":[]}"))
  fake.delay_ms = 300
  let planner = @planner.TextPlanner::new(
    fake as &@ports.LlmPort,
    timeout_ms=50,
  )
  match @ports.PlannerPort::plan(planner, test_goal()) {
    Err(message) => assert_true(message.contains("timed out"))
    Ok(_) => fail("a slow model call must time out")
  }
}
