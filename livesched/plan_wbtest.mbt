///|
test "register_task keeps the plan node id" {
  let store = TaskStore::new()
  store.register_task("t-1", "g-1", [], "", plan_step_id="api")
  match store.tasks.val.get("t-1") {
    Some(record) => assert_eq(record.plan_step_id, "api")
    None => fail("the task must be registered")
  }
}

///|
async test "a plan with two roots and a join is accepted atomically" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "api", instruction: "改接口", depends_on: [], target: "", },
      { step_id: "page", instruction: "改页面", depends_on: [], target: "", },
      {
        step_id: "test",
        instruction: "跑回归",
        depends_on: ["api", "page"],
        target: "",
      },
    ],
  }
  let ids = ["t-1", "t-2", "t-3"]
  match sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ids) {
    Ok(accepted) => assert_eq(accepted, ids)
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  assert_eq(sched.store.task_status("t-1"), Some("queued"))
  assert_eq(sched.store.task_status("t-2"), Some("queued"))
  assert_eq(sched.store.task_status("t-3"), Some("blocked"))
  match sched.store.tasks.val.get("t-3") {
    Some(record) => {
      assert_eq(record.plan_step_id, "test")
      assert_eq(record.depends_on, ["t-1", "t-2"])
    }
    None => fail("the join must be registered")
  }
  assert_eq(sched.store.plan_step_task("g-1", "test"), Some("t-3"))
  assert_eq(sched.store.plan_revision_count("g-1"), 1)
  match sched.store.current_plan("g-1") {
    Some(current) => assert_eq(current.steps.length(), 3)
    None => fail("the goal must keep its plan")
  }
  // The two roots reach the runner; the join does not.
  match sched.next_job() {
    Some(job) => assert_true(job.task_id == "t-1" || job.task_id == "t-2")
    None => fail("at least one root must be queued")
  }
  match sched.next_job() {
    Some(job) => assert_true(job.task_id == "t-1" || job.task_id == "t-2")
    None => fail("both roots must be queued")
  }
  match (sched.jobs.try_get() catch { _ => None }) {
    None => ()
    Some(_) => fail("a blocked join must not enter the runner queue")
  }
  // Only after both roots complete does the join become runnable.
  sched.task_updated(sink as &EventSink, "t-1", "completed", "接口完成", "")
  assert_eq(sched.store.task_status("t-3"), Some("blocked"))
  sched.task_updated(sink as &EventSink, "t-2", "completed", "页面完成", "")
  assert_eq(sched.store.task_status("t-3"), Some("queued"))
  match sched.next_job() {
    Some(job) => {
      assert_eq(job.task_id, "t-3")
      assert_true(job.instruction.contains("task:t-1"))
      assert_true(job.instruction.contains("task:t-2"))
    }
    None => fail("the join must be promoted")
  }
}

///|
async test "an illegal plan is rejected without residue" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let cases : Array[@ports.Plan] = [
    {
      goal_id: "g-1",
      revision: 1,
      steps: [
        { step_id: "a", instruction: "A", depends_on: [], target: "", },
        { step_id: "a", instruction: "B", depends_on: [], target: "", },
      ],
    },
    {
      goal_id: "g-1",
      revision: 1,
      steps: [{ step_id: "a", instruction: "  ", depends_on: [], target: "", }],
    },
    {
      goal_id: "g-1",
      revision: 1,
      steps: [
        { step_id: "a", instruction: "A", depends_on: ["missing"], target: "", },
      ],
    },
    {
      goal_id: "g-1",
      revision: 1,
      steps: [
        { step_id: "a", instruction: "A", depends_on: ["b"], target: "", },
        { step_id: "b", instruction: "B", depends_on: ["a"], target: "", },
      ],
    },
  ]
  for plan in cases {
    let ids : Array[String] = []
    for index in 0..<plan.steps.length() {
      ids.push("t-" + (index + 1).to_string())
    }
    match sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ids) {
      Err(_) => ()
      Ok(_) => fail("an illegal plan must be rejected")
    }
    assert_eq(sched.store.task_order.val.length(), 0)
    assert_eq(sched.store.goal_order.val.length(), 0)
    assert_eq(sched.queued_count.val, 0)
    assert_eq(sched.blocked.val.length(), 0)
  }
}

///|
async test "a failed goal is reported as stalled once" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "c", instruction: "C", depends_on: [], target: "", },
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: ["a"], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, [
      "t-1", "t-2", "t-3",
    ]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  sched.task_updated(sink as &EventSink, "t-1", "completed", "C done", "")
  sched.task_updated(sink as &EventSink, "t-2", "failed", "boom", "")
  assert_eq(sched.store.task_status("t-3"), Some("cancelled"))
  match sched.next_goal_stall() {
    Some(goal_id) => assert_eq(goal_id, "g-1")
    None => fail("the stalled goal must be reported")
  }
  sched.close_goal_stalls()
  assert_eq(sched.next_goal_stall(), None)
}

///|
async test "two delegations in one goal keep every task in current_plan" {
  let sched = Scheduler::new("s-1", 8, true)
  // The gateway registers both tasks the same way `delegate_task` does: a goal
  // record with no revision, then one task per delegation.
  sched.store.ensure_goal("g-1", "目标", "t-1")
  sched.store.register_task(
    "t-1",
    "g-1",
    [],
    "",
    plan_step_id="t-1",
    instruction="第一步",
  )
  sched.store.ensure_goal("g-1", "目标", "t-2")
  sched.store.register_task(
    "t-2",
    "g-1",
    ["t-1"],
    "",
    plan_step_id="t-2",
    instruction="第二步",
  )
  assert_eq(sched.store.plan_revision_count("g-1"), 0)
  match sched.store.current_plan("g-1") {
    Some(view) => {
      assert_eq(view.revision, 0)
      assert_eq(view.steps.length(), 2)
      assert_eq(view.steps[0].step_id, "t-1")
      assert_eq(view.steps[0].instruction, "第一步")
      assert_eq(view.steps[1].step_id, "t-2")
      assert_eq(view.steps[1].depends_on, ["t-1"])
    }
    None => fail("a goal with tasks must have a projected plan")
  }
}

///|
async test "a plan with duplicate task ids is rejected without residue" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: [], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1", "t-1"]) {
    Err(message) => assert_true(message.contains("duplicate task id"))
    Ok(_) => fail("duplicate task ids must be rejected")
  }
  assert_eq(sched.store.task_order.val.length(), 0)
  assert_eq(sched.store.goal_order.val.length(), 0)
  assert_eq(sched.queued_count.val, 0)
  assert_eq(sched.blocked.val.length(), 0)
}

///|
async test "a task id that already exists is rejected without residue" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  sched.store.register_task("t-1", "g-1", [], "", plan_step_id="a")
  let plan : @ports.Plan = {
    goal_id: "g-2",
    revision: 1,
    steps: [{ step_id: "b", instruction: "B", depends_on: [], target: "", }],
  }
  match sched.accept_plan(sink as &EventSink, "g-2", "目标", plan, ["t-1"]) {
    Err(message) => assert_true(message.contains("already exists"))
    Ok(_) => fail("an existing task id must be rejected")
  }
  assert_eq(sched.store.task_status("t-1"), Some("queued"))
  assert_eq(sched.store.goal_exists("g-2"), false)
  assert_eq(sched.queued_count.val, 0)
}

///|
async test "roots over the admission quota reject the whole plan" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 2, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: [], target: "", },
      { step_id: "c", instruction: "C", depends_on: [], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, [
      "t-1", "t-2", "t-3",
    ]) {
    Err(message) => assert_true(message.contains("too many queued tasks"))
    Ok(_) => fail("a plan over the quota must be rejected")
  }
  assert_eq(sched.store.task_order.val.length(), 0)
  assert_eq(sched.store.goal_order.val.length(), 0)
  assert_eq(sched.queued_count.val, 0)
  assert_eq(sched.blocked.val.length(), 0)
}

///|
async test "a dependency on another goal is rejected" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let first : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [{ step_id: "a", instruction: "A", depends_on: [], target: "", }],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标一", first, ["t-1"]) {
    Ok(_) => ()
    Err(message) => fail("the first goal must be accepted: " + message)
  }
  let second : @ports.Plan = {
    goal_id: "g-2",
    revision: 1,
    steps: [{ step_id: "b", instruction: "B", depends_on: ["a"], target: "", }],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-2", "目标二", second, ["t-2"]) {
    Err(message) => assert_true(message.contains("unknown step a"))
    Ok(_) => fail("a cross-goal dependency must be rejected")
  }
  assert_eq(sched.store.task_status("t-2"), None)
}

///|
async test "a revision cannot reuse or depend on a failed step" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "c", instruction: "C", depends_on: [], target: "", },
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1", "t-2"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  sched.task_updated(sink as &EventSink, "t-1", "completed", "C done", "")
  sched.task_updated(sink as &EventSink, "t-2", "failed", "boom", "")
  // Reusing the failed step as a skipped node is rejected.
  let reuse : @ports.Plan = {
    goal_id: "g-1",
    revision: 2,
    steps: [
      { step_id: "c", instruction: "C", depends_on: [], target: "", },
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "d", instruction: "D", depends_on: ["a"], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", reuse, [
      "", "", "t-4",
    ]) {
    Err(message) => assert_true(message.contains("failure or cancellation"))
    Ok(_) => fail("a failed step must not be reused")
  }
  // Depending on the failed step without listing it is also rejected.
  let depend : @ports.Plan = {
    goal_id: "g-1",
    revision: 2,
    steps: [
      { step_id: "c", instruction: "C", depends_on: [], target: "", },
      { step_id: "d", instruction: "D", depends_on: ["a"], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", depend, ["", "t-4"]) {
    Err(message) => assert_true(message.contains("failed or was cancelled"))
    Ok(_) => fail("a step depending on a failed step must be rejected")
  }
  assert_eq(sched.store.plan_revision_count("g-1"), 1)
  assert_eq(sched.store.task_status("t-4"), None)
}

///|
async test "a purely completed goal is not reported as stalled" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [{ step_id: "a", instruction: "A", depends_on: [], target: "", }],
  }
  match sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  sched.task_updated(sink as &EventSink, "t-1", "completed", "done", "")
  match (sched.goal_stalls.try_get() catch { _ => None }) {
    Some(_) => fail("a completed goal must not be reported as stalled")
    None => ()
  }
}

///|
async test "a user cancel does not stall the goal" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: ["a"], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1", "t-2"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  ignore(sched.cancel_json(sink as &EventSink, None, "{\"task_id\":\"t-1\"}"))
  // t-2 was cascaded from a user cancel, so the goal is stopped but not
  // stalled: a replanner must not resurrect work the user cancelled.
  assert_eq(sched.store.task_status("t-2"), Some("cancelled"))
  match (sched.goal_stalls.try_get() catch { _ => None }) {
    Some(_) => fail("a user cancel must not be reported as stalled")
    None => ()
  }
}

///|
/// A goal with one failed task and one running task: the user cancels all, so
/// the goal is now all-terminal with a failure. It must not be reported as
/// stalled, or the gateway would replan and resurrect the cancelled work.
async test "cancel all does not replan a goal that also has a failed task" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: [], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1", "t-2"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  sched.task_updated(sink as &EventSink, "t-1", "failed", "boom", "")
  sched.task_updated(sink as &EventSink, "t-2", "running", "", "")
  ignore(sched.cancel_json(sink as &EventSink, None, "{\"all\":true}"))
  assert_eq(sched.store.task_status("t-2"), Some("cancelled"))
  assert_eq(sched.store.task_status("t-1"), Some("failed"))
  match (sched.goal_stalls.try_get() catch { _ => None }) {
    Some(_) => fail("a user cancel all must not be reported as stalled")
    None => ()
  }
}

///|
/// Even without any failure, cancel all is a user stop: no stall signal.
async test "cancel all on running tasks does not stall the goal" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: [], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1", "t-2"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  sched.task_updated(sink as &EventSink, "t-1", "running", "", "")
  sched.task_updated(sink as &EventSink, "t-2", "running", "", "")
  ignore(sched.cancel_json(sink as &EventSink, None, "{\"all\":true}"))
  assert_eq(sched.store.task_status("t-1"), Some("cancelled"))
  assert_eq(sched.store.task_status("t-2"), Some("cancelled"))
  match (sched.goal_stalls.try_get() catch { _ => None }) {
    Some(_) => fail("cancel all must not be reported as stalled")
    None => ()
  }
}

///|
/// The goal-level stop survives a later failure in the same goal: once the
/// user stopped it, no terminal transition may report it as stalled again.
async test "a user-stopped goal stays out of replan after another failure" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: [], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1", "t-2"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  sched.task_updated(sink as &EventSink, "t-1", "running", "", "")
  ignore(sched.cancel_json(sink as &EventSink, None, "{\"task_id\":\"t-1\"}"))
  sched.task_updated(sink as &EventSink, "t-2", "failed", "boom", "")
  match (sched.goal_stalls.try_get() catch { _ => None }) {
    Some(_) => fail("a user-stopped goal must never be reported as stalled")
    None => ()
  }
}

///|
/// A goal already holding a failure must not stall when the user cancels a
/// different task whose dependent is cascade-cancelled: the goal-level stop
/// wins over the failure, so the gateway never replans the stopped goal.
async test "a cascade cancel after a sibling failure does not replan the goal" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: [], target: "", },
      { step_id: "c", instruction: "C", depends_on: ["b"], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, [
      "t-1", "t-2", "t-3",
    ]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  sched.task_updated(sink as &EventSink, "t-1", "failed", "boom", "")
  assert_eq(sched.store.task_status("t-3"), Some("blocked"))
  ignore(sched.cancel_json(sink as &EventSink, None, "{\"task_id\":\"t-2\"}"))
  // Cancelling B cascades into C, so the goal is all-terminal with a failure.
  assert_eq(sched.store.task_status("t-2"), Some("cancelled"))
  assert_eq(sched.store.task_status("t-3"), Some("cancelled"))
  match (sched.goal_stalls.try_get() catch { _ => None }) {
    Some(_) => fail("a user cancel must not replan a goal it stopped")
    None => ()
  }
}

///|
/// A stall is an internal signal, not a retry: it must survive an already
/// queued backlog without any further terminal event, and only once.
async test "a stalled goal is queued behind a backlog exactly once" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [{ step_id: "a", instruction: "A", depends_on: [], target: "", }],
  }
  match sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  // A backlog no longer drops the signal: the channel is unbounded.
  for _ in 0..<64 {
    sched.goal_stalls.put(Some("noise"))
  }
  sched.task_updated(sink as &EventSink, "t-1", "failed", "boom", "")
  let mut reported = 0
  for _ in 0..<65 {
    match (sched.goal_stalls.try_get() catch { _ => None }) {
      Some(Some(goal_id)) => if goal_id == "g-1" { reported = reported + 1 }
      _ => fail("the backlog and the stall must both be queued")
    }
  }
  assert_eq(reported, 1)
  // A repeated terminal transition must not enqueue a second report.
  sched.task_updated(sink as &EventSink, "t-1", "failed", "boom", "")
  match (sched.goal_stalls.try_get() catch { _ => None }) {
    Some(_) => fail("a goal must be reported only once per revision")
    None => ()
  }
}

///|
/// A revision 0 would collide with the implicit view, so it is rejected before
/// any goal or task record is created.
async test "a zero revision is rejected without residue" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 0,
    steps: [{ step_id: "a", instruction: "A", depends_on: [], target: "", }],
  }
  match sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1"]) {
    Err(message) => assert_true(message.contains("positive"))
    Ok(_) => fail("revision 0 must be rejected")
  }
  assert_eq(sched.store.task_order.val.length(), 0)
  assert_eq(sched.store.goal_order.val.length(), 0)
  assert_eq(sched.store.plan_revision_count("g-1"), 0)
  assert_eq(sched.store.current_plan("g-1"), None)
}

///|
/// A duplicate or regressing revision must not overwrite the stored plan.
async test "a duplicate or regressing revision is rejected" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: [], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1", "t-2"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  // Same revision, a new step: rejected.
  let duplicate : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [{ step_id: "c", instruction: "C", depends_on: [], target: "", }],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", duplicate, ["t-3"]) {
    Err(message) => assert_true(message.contains("must exceed"))
    Ok(_) => fail("a duplicate revision must be rejected")
  }
  // Regressing revision: rejected.
  let regressing : @ports.Plan = {
    goal_id: "g-1",
    revision: 0,
    steps: [{ step_id: "d", instruction: "D", depends_on: [], target: "", }],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", regressing, ["t-4"]) {
    Err(message) => assert_true(message.contains("positive"))
    Ok(_) => fail("a regressing revision must be rejected")
  }
  assert_eq(sched.store.plan_revision_count("g-1"), 1)
  assert_eq(sched.store.task_order.val.length(), 2)
  match sched.store.current_plan("g-1") {
    Some(current) => {
      assert_eq(current.revision, 1)
      assert_eq(current.steps.length(), 2)
    }
    None => fail("the accepted revision must stay current")
  }
}

///|
/// On a goal with an explicit revision, `current_plan` and the status list
/// handed to `replan` name the same steps.
async test "replan input matches current_plan on an explicit revision" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: ["a"], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1", "t-2"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  let current = match sched.store.current_plan("g-1") {
    Some(current) => current
    None => fail("an accepted revision must be current")
  }
  let statuses = sched.store.goal_step_statuses("g-1")
  assert_eq(statuses.length(), current.steps.length())
  for index in 0..<current.steps.length() {
    assert_eq(statuses[index].step_id, current.steps[index].step_id)
  }
}

///|
/// A goal stops taking revisions at the cap, so a replan that keeps failing
/// cannot loop. The rejected revision must not be stored and the current plan
/// must stay the last accepted one.
async test "a revision past the per-goal cap is rejected without residue" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 64, true)
  for revision in 1..<=max_plan_revisions {
    let plan : @ports.Plan = {
      goal_id: "g-1",
      revision,
      steps: [
        {
          step_id: "s" + revision.to_string(),
          instruction: "R",
          depends_on: [],
          target: "",
        },
      ],
    }
    match
      sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, [
        "t" + revision.to_string(),
      ]) {
      Ok(_) => ()
      Err(message) =>
        fail("revision within the cap must be accepted: " + message)
    }
  }
  let over : @ports.Plan = {
    goal_id: "g-1",
    revision: max_plan_revisions + 1,
    steps: [{ step_id: "over", instruction: "O", depends_on: [], target: "", }],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", over, ["t-over"]) {
    Err(message) => assert_true(message.contains("per-goal limit"))
    Ok(_) => fail("a revision past the cap must be rejected")
  }
  assert_eq(sched.store.plan_revision_count("g-1"), max_plan_revisions)
  assert_eq(sched.store.task_status("t-over"), None)
  match sched.store.current_plan("g-1") {
    Some(current) => {
      assert_eq(current.revision, max_plan_revisions)
      assert_eq(current.steps.length(), 1)
      assert_eq(current.steps[0].step_id, "s" + max_plan_revisions.to_string())
    }
    None => fail("the last accepted revision must stay current")
  }
}

///|
async test "a stalled goal is reported only once" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [{ step_id: "a", instruction: "A", depends_on: [], target: "", }],
  }
  match sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  sched.task_updated(sink as &EventSink, "t-1", "failed", "boom", "")
  match sched.next_goal_stall() {
    Some(goal_id) => assert_eq(goal_id, "g-1")
    None => fail("the stalled goal must be reported")
  }
  sched.task_updated(sink as &EventSink, "t-1", "failed", "boom", "")
  match (sched.goal_stalls.try_get() catch { _ => None }) {
    Some(_) => fail("a goal must be reported only once per revision")
    None => ()
  }
}

///|
async test "a replan revision skips terminal steps and keeps the rest" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "c", instruction: "C", depends_on: [], target: "", },
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "b", instruction: "B", depends_on: ["a"], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, [
      "t-1", "t-2", "t-3",
    ]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  sched.task_updated(sink as &EventSink, "t-1", "completed", "C done", "")
  sched.task_updated(sink as &EventSink, "t-2", "failed", "boom", "")
  // A revision keeps the completed step `c` and adds one new step `d`.
  let revised : @ports.Plan = {
    goal_id: "g-1",
    revision: 2,
    steps: [
      { step_id: "c", instruction: "C", depends_on: [], target: "", },
      { step_id: "d", instruction: "D", depends_on: ["c"], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", revised, ["", "t-4"]) {
    Ok(accepted) => assert_eq(accepted, ["t-1", "t-4"])
    Err(message) => fail("a valid revision must be accepted: " + message)
  }
  assert_eq(sched.store.plan_revision_count("g-1"), 2)
  assert_eq(sched.store.task_status("t-1"), Some("completed"))
  assert_eq(sched.store.task_status("t-4"), Some("queued"))
  match sched.store.tasks.val.get("t-4") {
    Some(record) => {
      assert_eq(record.plan_step_id, "d")
      assert_eq(record.depends_on, ["t-1"])
    }
    None => fail("the new step must be registered")
  }
  // The latest snapshot replaces the whole outline with revision 2: the old
  // three-step view is gone, the reused step keeps its task, and the new step
  // carries the freshly allocated one.
  let mut latest_version = -1
  let mut latest_steps : Array[@protocol.GoalStep] = []
  for event in sink.events.val {
    match event {
      @protocol.ServerEvent::GoalUpdated(plan_version~, steps~, ..) => {
        latest_version = plan_version
        latest_steps = steps
      }
      _ => ()
    }
  }
  assert_eq(latest_version, 2)
  assert_eq(latest_steps.length(), 2)
  assert_eq(latest_steps[0].step_id, "c")
  assert_eq(latest_steps[0].task_id, "t-1")
  assert_eq(latest_steps[0].status, "completed")
  assert_eq(latest_steps[1].step_id, "d")
  assert_eq(latest_steps[1].task_id, "t-4")
  assert_eq(latest_steps[1].status, "queued")
}

///|
/// The northbound goal view starts empty while planning, then repeats the full
/// outline as steps change and aggregates the terminal state.
async test "goal.updated covers planning, outline, and failed aggregation" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  sched.store.begin_planning("g-1", "先改接口，再改页面")
  sched.emit_goal_updated(sink as &EventSink, "g-1")
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "s1", instruction: "改接口", depends_on: [], target: "", },
      { step_id: "s2", instruction: "改页面", depends_on: [], target: "", },
    ],
  }
  match
    sched.accept_plan(
      sink as &EventSink,
      "g-1",
      "先改接口，再改页面",
      plan,
      ["t-1", "t-2"],
    ) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  let mut planning = false
  let mut planned = false
  for event in sink.events.val {
    match event {
      @protocol.ServerEvent::GoalUpdated(state~, plan_version~, steps~, ..) =>
        match state {
          "planning" => {
            planning = true
            assert_eq(steps.length(), 0)
          }
          "planned" => {
            planned = true
            assert_eq(plan_version, 1)
            assert_eq(steps.length(), 2)
            assert_eq(steps[1].task_id, "t-2")
          }
          _ => ()
        }
      _ => ()
    }
  }
  assert_true(planning)
  assert_true(planned)
  sched.task_updated(sink as &EventSink, "t-1", "failed", "boom", "")
  sched.task_updated(sink as &EventSink, "t-2", "completed", "done", "")
  let mut failed = false
  for event in sink.events.val {
    match event {
      @protocol.ServerEvent::GoalUpdated(state~, steps~, ..) =>
        if state == "failed" {
          failed = true
          assert_eq(steps.length(), 2)
          assert_eq(steps[0].status, "failed")
          assert_eq(steps[1].status, "completed")
        }
      _ => ()
    }
  }
  assert_true(failed)
}

///|
/// `cancelled` outranks `failed` when both appear: a user stop must not be
/// reported as a failure, even if a sibling already failed.
async test "goal.updated aggregates cancelled over failed" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 8, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "s1", instruction: "改接口", depends_on: [], target: "", },
      { step_id: "s2", instruction: "改页面", depends_on: [], target: "", },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1", "t-2"]) {
    Ok(_) => ()
    Err(message) => fail("a valid plan must be accepted: " + message)
  }
  sched.task_updated(sink as &EventSink, "t-1", "failed", "boom", "")
  sched.task_updated(sink as &EventSink, "t-2", "cancelled", "", "")
  let mut aggregated = false
  for event in sink.events.val {
    match event {
      @protocol.ServerEvent::GoalUpdated(state~, steps~, ..) =>
        if state == "cancelled" {
          aggregated = true
          assert_eq(steps[0].status, "failed")
          assert_eq(steps[1].status, "cancelled")
        }
      _ => ()
    }
  }
  assert_true(aggregated)
}

///|
/// A routed plan keeps each step's target through projection, gating and
/// result injection. Livesched only carries the value; the gateway registers
/// the task/target pair on its routing facade.
async test "routed steps keep their targets while gating and injection still work" {
  let sink = RecordingSink::new()
  let sched = Scheduler::new("s-1", 4, true)
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      {
        step_id: "api",
        instruction: "改接口",
        depends_on: [],
        target: "opencode",
      },
      {
        step_id: "page",
        instruction: "改页面",
        depends_on: ["api"],
        target: "codebuddy",
      },
    ],
  }
  match
    sched.accept_plan(sink as &EventSink, "g-1", "目标", plan, ["t-1", "t-2"]) {
    Err(message) => fail("a routed plan must be accepted: " + message)
    Ok(_) => ()
  }
  assert_eq(sched.store.task_target("t-1"), "opencode")
  assert_eq(sched.store.task_target("t-2"), "codebuddy")
  assert_eq(sched.store.task_status("t-1"), Some("queued"))
  assert_eq(sched.store.task_status("t-2"), Some("blocked"))
  match sched.next_job() {
    Some(job) => {
      assert_eq(job.task_id, "t-1")
      assert_eq(job.target, "opencode")
    }
    None => fail("the root step must be queued")
  }
  sched.task_updated(sink as &EventSink, "t-1", "completed", "接口结论", "")
  match sched.next_job() {
    Some(job) => {
      assert_eq(job.task_id, "t-2")
      assert_eq(job.target, "codebuddy")
      assert_true(job.instruction.contains("接口结论"))
      assert_true(job.instruction.contains("task:t-1"))
    }
    None => fail("the dependent step must be promoted")
  }
}
