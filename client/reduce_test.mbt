// Behaviour-level checks: drive the reducer with decoded events and read the
// state a shell would render.

///|
fn feed(state : @client.ClientState, frame : String) -> Unit {
  @client.apply_event(state, @client.decode_server_event(frame))
}

///|
test "text deltas update the open line and a final closes it" {
  let state = @client.initial_state()
  feed(
    state, "{\"type\":\"transcript.partial\",\"role\":\"assistant\",\"text\":\"你\"}",
  )
  feed(
    state, "{\"type\":\"transcript.partial\",\"role\":\"assistant\",\"text\":\"你好\"}",
  )
  assert_eq(state.transcript.length(), 1)
  assert_eq(state.transcript[0].text, "你好")
  feed(
    state, "{\"type\":\"transcript.final\",\"role\":\"assistant\",\"text\":\"你好。\"}",
  )
  assert_eq(state.transcript[0].text, "你好。")
  feed(
    state, "{\"type\":\"transcript.partial\",\"role\":\"user\",\"text\":\"在\"}",
  )
  assert_eq(state.transcript.length(), 2)
  assert_eq(state.transcript[1].role, "user")
}

///|
test "user ASR partials update one open line until final" {
  let state = @client.initial_state()
  feed(
    state, "{\"type\":\"transcript.partial\",\"role\":\"user\",\"text\":\"你\"}",
  )
  feed(
    state, "{\"type\":\"transcript.partial\",\"role\":\"user\",\"text\":\"你好\"}",
  )
  assert_eq(state.transcript.length(), 1)
  assert_eq(state.transcript[0].role, "user")
  assert_eq(state.transcript[0].text, "你好")
  assert_false(state.transcript[0].closed)
  feed(
    state, "{\"type\":\"transcript.final\",\"role\":\"user\",\"text\":\"你好。\"}",
  )
  assert_eq(state.transcript.length(), 1)
  assert_eq(state.transcript[0].text, "你好。")
  assert_true(state.transcript[0].closed)
  // A closed user line is not rewritten by the assistant reply.
  feed(
    state, "{\"type\":\"transcript.partial\",\"role\":\"assistant\",\"text\":\"在\"}",
  )
  assert_eq(state.transcript.length(), 2)
  assert_eq(state.transcript[0].text, "你好。")
  assert_eq(state.transcript[1].role, "assistant")
}

///|
test "task progress upserts one entry per task id" {
  let state = @client.initial_state()
  feed(
    state, "{\"type\":\"task.updated\",\"taskId\":\"t-1\",\"status\":\"queued\",\"text\":\"\",\"step\":\"\"}",
  )
  feed(
    state, "{\"type\":\"task.updated\",\"taskId\":\"t-1\",\"status\":\"running\",\"text\":\"abc\",\"step\":\"git status\"}",
  )
  assert_eq(state.tasks.length(), 1)
  assert_eq(@client.find_task(state, "t-1").unwrap().status, "running")
  assert_eq(@client.find_task(state, "t-1").unwrap().step, "git status")
  feed(
    state, "{\"type\":\"task.updated\",\"taskId\":\"t-1\",\"status\":\"completed\",\"text\":\"abcdef\"}",
  )
  assert_eq(@client.find_task(state, "t-1").unwrap().status, "completed")
  assert_eq(@client.find_task(state, "t-1").unwrap().step, "git status")
  assert_eq(@client.find_task(state, "t-1").unwrap().text, "abcdef")
}

///|
test "goal snapshots replace the whole goal and link tasks by plan step" {
  let state = @client.initial_state()
  feed(
    state, "{\"type\":\"goal.updated\",\"goalId\":\"g-1\",\"state\":\"planning\",\"text\":\"改登录\",\"planVersion\":1,\"steps\":[]}",
  )
  let goal = @client.find_goal(state, "g-1").unwrap()
  assert_eq(goal.state, "planning")
  assert_eq(goal.steps.length(), 0)
  feed(
    state, "{\"type\":\"goal.updated\",\"goalId\":\"g-1\",\"state\":\"planned\",\"text\":\"改登录\",\"planVersion\":1,\"steps\":[{\"stepId\":\"s1\",\"taskId\":\"t-1\",\"instruction\":\"改接口\",\"status\":\"queued\",\"dependsOn\":[]},{\"stepId\":\"s2\",\"taskId\":\"t-2\",\"instruction\":\"改页面\",\"status\":\"blocked\",\"dependsOn\":[\"s1\"]}]}",
  )
  let goal = @client.find_goal(state, "g-1").unwrap()
  assert_eq(goal.state, "planned")
  assert_eq(goal.steps.length(), 2)
  assert_eq(goal.steps[1].status, "blocked")
  assert_eq(goal.steps[1].depends_on, ["s1"])
  feed(
    state, "{\"type\":\"task.updated\",\"taskId\":\"t-2\",\"status\":\"running\",\"text\":\"\",\"goalId\":\"g-1\",\"planStepId\":\"s2\"}",
  )
  assert_eq(@client.find_task(state, "t-2").unwrap().plan_step_id, "s2")
  feed(
    state, "{\"type\":\"goal.updated\",\"goalId\":\"g-1\",\"state\":\"planned\",\"text\":\"改登录\",\"planVersion\":0,\"steps\":[{\"stepId\":\"t-9\",\"taskId\":\"t-9\",\"instruction\":\"整包\",\"status\":\"queued\",\"dependsOn\":[]}]}",
  )
  let goal = @client.find_goal(state, "g-1").unwrap()
  assert_eq(goal.plan_version, 0)
  assert_eq(goal.steps.length(), 1)
  assert_eq(goal.steps[0].step_id, "t-9")
}

///|
test "permission request sets a pending prompt and resolve clears it" {
  let state = @client.initial_state()
  feed(
    state, "{\"type\":\"permission.request\",\"requestId\":\"p-1\",\"operation\":\"read\",\"description\":\"read a file\",\"timeoutMs\":3000}",
  )
  let pending = state.permission.unwrap()
  assert_eq(pending.id, "p-1")
  assert_eq(pending.text, "read · read a file")
  assert_eq(pending.timeout_ms, 3000)
  assert_eq(pending.options.length(), 4)
  feed(
    state, "{\"type\":\"permission.resolved\",\"requestId\":\"p-1\",\"decision\":\"allow_once\",\"source\":\"client\"}",
  )
  assert_eq(state.permission, None)
}

///|
test "a different resolve does not clear the pending prompt" {
  let state = @client.initial_state()
  feed(
    state, "{\"type\":\"permission.request\",\"requestId\":\"p-1\",\"operation\":\"read\",\"description\":\"read\",\"timeoutMs\":3000}",
  )
  feed(
    state, "{\"type\":\"permission.resolved\",\"requestId\":\"p-2\",\"decision\":\"deny\",\"source\":\"timeout\"}",
  )
  assert_eq(state.permission.unwrap().id, "p-1")
}

///|
test "a non-retryable error fails the state and logs it" {
  let state = @client.initial_state()
  @client.mark_connected(state)
  feed(
    state, "{\"type\":\"error\",\"code\":\"provider_auth_failed\",\"message\":\"bad key\",\"retryable\":false}",
  )
  assert_eq(state.connection, @client.ConnectionStatus::Failed)
  assert_true(state.fatal)
  assert_true(state.events[0].contains("bad key"))
}

///|
test "a retryable error keeps the connection recoverable" {
  let state = @client.initial_state()
  @client.mark_connected(state)
  feed(
    state, "{\"type\":\"error\",\"code\":\"provider_unavailable\",\"message\":\"again\",\"retryable\":true}",
  )
  assert_eq(state.connection, @client.ConnectionStatus::Connected)
  assert_false(state.fatal)
}

///|
test "ready transitions to connected and adopts the resolved session" {
  let state = @client.initial_state()
  @client.start_connecting(state)
  feed(
    state, "{\"type\":\"session.ready\",\"sessionId\":\"s-1\",\"capabilities\":[],\"backend\":\"acp\",\"workspace\":\"/work\"}",
  )
  assert_eq(state.connection, @client.ConnectionStatus::Connected)
  assert_eq(state.session_id, "s-1")
  assert_eq(state.backend, "acp")
  assert_eq(state.workspace, "/work")
}

///|
test "starting a new session drops the previous goals and session views" {
  let state = @client.initial_state()
  feed(
    state, "{\"type\":\"goal.updated\",\"goalId\":\"g-1\",\"state\":\"planned\",\"text\":\"改登录\",\"planVersion\":1,\"steps\":[{\"stepId\":\"s1\",\"taskId\":\"t-1\",\"instruction\":\"改接口\",\"status\":\"queued\",\"dependsOn\":[]}]}",
  )
  feed(
    state, "{\"type\":\"task.updated\",\"taskId\":\"t-1\",\"status\":\"running\",\"text\":\"\",\"goalId\":\"g-1\",\"planStepId\":\"s1\"}",
  )
  feed(
    state, "{\"type\":\"transcript.final\",\"role\":\"assistant\",\"text\":\"好\"}",
  )
  feed(
    state, "{\"type\":\"permission.request\",\"requestId\":\"p-1\",\"operation\":\"read\",\"description\":\"read\",\"timeoutMs\":3000}",
  )
  assert_eq(state.goals.length(), 1)
  assert_eq(state.tasks.length(), 1)
  assert_eq(state.transcript.length(), 1)
  assert_true(state.permission is Some(_))
  @client.start_connecting(state)
  assert_eq(state.goals.length(), 0)
  assert_eq(@client.find_goal(state, "g-1"), None)
  assert_eq(state.tasks.length(), 0)
  assert_eq(state.transcript.length(), 0)
  assert_eq(state.permission, None)
}

///|
test "event log is bounded and newest first" {
  let state = @client.initial_state()
  for index = 0; index < @client.max_event_log + 20; index = index + 1 {
    @client.add_event_log(state, "line \{index}")
  }
  assert_eq(state.events.length(), @client.max_event_log)
  assert_eq(state.events[0], "line \{@client.max_event_log + 19}")
}
