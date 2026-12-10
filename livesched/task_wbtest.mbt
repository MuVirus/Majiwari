///|
test "task_store rejects updates after cancellation" {
  let store = TaskStore::new()
  match store.task_store("t1", "running", "", "") {
    Some(_) => ()
    None => fail("first store should succeed")
  }
  match store.task_store("t1", "cancelled", "", "") {
    Some(_) => ()
    None => fail("cancellation should succeed")
  }
  match store.task_store("t1", "completed", "late answer", "") {
    None => ()
    Some(_) => fail("a cancelled task must reject late updates")
  }
  assert_eq(store.task_status("t1"), Some("cancelled"))
  assert_true(store.is_cancelled("t1"))
  assert_eq(store.latest_task_id(), Some("t1"))
}

///|
test "status_json keeps the tool result shape" {
  let store = TaskStore::new()
  let _ = store.task_store("t1", "completed", "answer", "")
  match @json.parse(store.status_json("{\"task_id\":\"t1\"}")) {
    Json::Object(map) => {
      assert_eq(map.get("status"), Some(Json::string("ok")))
      match map.get("task") {
        Some(Json::Object(task)) =>
          assert_eq(task.get("state"), Some(Json::string("completed")))
        _ => fail("task should be an object")
      }
      assert_eq(
        map.get("message"),
        Some(Json::string("任务 t1 已完成。结果：answer")),
      )
    }
    _ => fail("status_json must return an object")
  }
}

///|
test "status_json reports a planning goal and picks the addressed goal" {
  let store = TaskStore::new()
  store.begin_planning("g-1", "先改接口")
  store.begin_planning("g-2", "再改页面")
  // No task exists yet, so the latest goal answers a no-argument query.
  match @json.parse(store.status_json("{}")) {
    Json::Object(map) => {
      assert_eq(map.get("status"), Some(Json::string("ok")))
      match map.get("goal") {
        Some(Json::Object(goal)) => {
          assert_eq(goal.get("goalId"), Some(Json::string("g-2")))
          assert_eq(goal.get("status"), Some(Json::string("planning")))
          assert_eq(goal.get("steps"), Some(Json::array([])))
        }
        _ => fail("goal should be an object")
      }
      match map.get("message") {
        Some(Json::String(message)) =>
          assert_true(message.contains("正在规划"))
        _ => fail("message should be a string")
      }
    }
    _ => fail("status_json must return an object")
  }
  // A goal id selects that goal among several, even while planning.
  match @json.parse(store.status_json("{\"task_id\":\"g-1\"}")) {
    Json::Object(map) =>
      match map.get("goal") {
        Some(Json::Object(goal)) => {
          assert_eq(goal.get("goalId"), Some(Json::string("g-1")))
          assert_eq(goal.get("text"), Some(Json::string("先改接口")))
        }
        _ => fail("goal should be an object")
      }
    _ => fail("status_json must return an object")
  }
}

///|
test "blockedBy is empty unless the task is blocked" {
  let store = TaskStore::new()
  store.register_task("t-1", "g-1", [], "")
  let _ = store.task_store("t-1", "failed", "boom", "")
  store.register_task("t-2", "g-1", ["t-1"], "", status="cancelled")
  store.register_task("t-3", "g-1", ["t-1"], "", status="completed")
  for task_id in ["t-2", "t-3"] {
    match @json.parse(store.status_json("{\"task_id\":\"" + task_id + "\"}")) {
      Json::Object(map) =>
        match map.get("task") {
          Some(Json::Object(task)) =>
            assert_eq(task.get("blockedBy"), Some(Json::array([])))
          _ => fail("task must be an object")
        }
      _ => fail("status_json must return an object")
    }
  }
}

///|
test "dependency validation rejects unknown and cross-goal prerequisites" {
  let store = TaskStore::new()
  store.register_task("t-1", "g-1", [], "")
  match store.validate_dependency("t-2", "g-1", ["t-1"]) {
    Ok(_) => ()
    Err(message) => fail("a known same-goal prerequisite must pass: " + message)
  }
  match store.validate_dependency("t-3", "g-1", ["t-9"]) {
    Err(message) => assert_true(message.contains("unknown prerequisite"))
    Ok(_) => fail("an unknown prerequisite must be rejected")
  }
  match store.validate_dependency("t-3", "g-2", ["t-1"]) {
    Err(message) => assert_true(message.contains("another goal"))
    Ok(_) => fail("a cross-goal prerequisite must be rejected")
  }
  match store.validate_dependency("t-4", "", ["t-1"]) {
    Err(message) => assert_true(message.contains("requires goal_id"))
    Ok(_) => fail("a goal-less task cannot declare a dependency")
  }
}

///|
test "goal-less tasks cannot depend on each other" {
  let store = TaskStore::new()
  store.register_task("t-1", "", [], "")
  match store.validate_dependency("t-2", "", ["t-1"]) {
    Err(message) => assert_eq(message, "depends_on requires goal_id")
    Ok(_) => fail("two standalone tasks must not form a dependency")
  }
}

///|
test "dependency validation rejects cycles" {
  let store = TaskStore::new()
  // A forward edge can only exist because register_task bypasses validation;
  // it is the shape the cycle walk must catch if batch acceptance ever lands.
  store.register_task("t-1", "g-1", ["t-2"], "")
  match store.validate_dependency("t-2", "g-1", ["t-1"]) {
    Err(message) => assert_true(message.contains("cycle"))
    Ok(_) => fail("a reachable cycle must be rejected")
  }
  match store.validate_dependency("t-3", "g-1", ["t-3"]) {
    Err(message) => assert_true(message.contains("cycle"))
    Ok(_) => fail("a self dependency must be rejected")
  }
}

///|
test "a task without dependencies keeps the standalone record" {
  let store = TaskStore::new()
  let _ = store.task_store("t1", "queued", "", "")
  match store.tasks.val.get("t1") {
    Some(record) => {
      assert_eq(record.goal_id, "")
      assert_eq(record.depends_on, [])
      assert_eq(record.result_ref, "")
      // Step four exposes goal, dependencies, and the result reference.
      match task_record_json(store, record) {
        Json::Object(map) => {
          assert_true(map.contains("goalId"))
          assert_true(map.contains("dependsOn"))
          assert_true(map.contains("dependencies"))
          assert_true(map.contains("blockedBy"))
          assert_true(map.contains("resultRef"))
        }
        _ => fail("task_record_json must return an object")
      }
    }
    None => fail("the standalone task must be stored")
  }
}

///|
test "acceptance metadata survives later lifecycle updates" {
  let store = TaskStore::new()
  store.register_task("t1", "g-1", [], "")
  match store.task_store("t1", "running", "partial", "step") {
    Some(record) => {
      assert_eq(record.goal_id, "g-1")
      assert_eq(record.result_ref, "")
    }
    None => fail("the registered task must accept a state update")
  }
  // A second registration must not rewrite the accepted metadata.
  store.register_task("t1", "g-2", ["t-9"], "ref")
  match store.tasks.val.get("t1") {
    Some(record) => {
      assert_eq(record.goal_id, "g-1")
      assert_eq(record.depends_on, [])
    }
    None => fail("the task must stay registered")
  }
}

///|
test "status_json exposes goal, dependency satisfaction, and the result" {
  let store = TaskStore::new()
  store.register_task("t-1", "g-1", [], "")
  let _ = store.task_store("t-1", "completed", "upstream result", "")
  store.set_result_ref("t-1", "task:t-1")
  store.register_task("t-2", "g-1", ["t-1"], "", status="blocked")
  store.register_task("t-3", "g-1", ["t-2"], "", status="blocked")
  match @json.parse(store.status_json("{\"task_id\":\"t-2\"}")) {
    Json::Object(map) =>
      match map.get("task") {
        Some(Json::Object(task)) => {
          assert_eq(task.get("goalId"), Some(Json::string("g-1")))
          assert_eq(
            task.get("dependsOn"),
            Some(Json::array([Json::string("t-1")])),
          )
          assert_eq(task.get("resultRef"), Some(Json::string("")))
          match task.get("dependencies") {
            Some(Json::Array(items)) =>
              match items[0] {
                Json::Object(dep) => {
                  assert_eq(dep.get("taskId"), Some(Json::string("t-1")))
                  assert_eq(dep.get("state"), Some(Json::string("completed")))
                  match dep.get("satisfied") {
                    Some(Json::True) => ()
                    _ => fail("a completed prerequisite must be satisfied")
                  }
                }
                _ => fail("dependency must be an object")
              }
            _ => fail("dependencies must be an array")
          }
          assert_eq(task.get("blockedBy"), Some(Json::array([])))
        }
        _ => fail("task must be an object")
      }
    _ => fail("status_json must return an object")
  }
  // t-3 is blocked by t-2, which is itself still blocked.
  match @json.parse(store.status_json("{\"task_id\":\"t-3\"}")) {
    Json::Object(map) =>
      match map.get("task") {
        Some(Json::Object(task)) =>
          assert_eq(
            task.get("blockedBy"),
            Some(Json::array([Json::string("t-2")])),
          )
        _ => fail("task must be an object")
      }
    _ => fail("status_json must return an object")
  }
}

///|
test "no-id status prefers a newer active goal over an older task" {
  let store = TaskStore::new()
  store.ensure_goal("g-old", "旧目标", "t-old")
  store.register_task(
    "t-old",
    "g-old",
    [],
    "",
    status="completed",
    plan_step_id="t-old",
  )
  store.refresh_goal_status("g-old")
  store.begin_planning("g-new", "新目标")
  match @json.parse(store.status_json("{}")) {
    Json::Object(map) =>
      match map.get("goal") {
        Some(Json::Object(goal)) =>
          assert_eq(goal.get("goalId"), Some(Json::string("g-new")))
        _ => fail("an active goal should win over an older task")
      }
    _ => fail("status_json must return an object")
  }
}

///|
test "planning status says it has not been split yet" {
  let store = TaskStore::new()
  store.begin_planning("g-1", "先改接口")
  match @json.parse(store.status_json("{\"goal_id\":\"g-1\"}")) {
    Json::Object(map) => {
      match map.get("message") {
        Some(Json::String(message)) => {
          assert_true(message.contains("正在规划"))
          assert_true(message.contains("尚未拆步"))
        }
        _ => fail("message should be a string")
      }
      match map.get("goal") {
        Some(Json::Object(goal)) =>
          assert_eq(goal.get("steps"), Some(Json::array([])))
        _ => fail("goal should be an object")
      }
    }
    _ => fail("status_json must return an object")
  }
}

///|
test "status reads numbered steps, current step, and remaining steps" {
  let store = TaskStore::new()
  store.begin_planning("g-1", "先改接口再改页面")
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "s1", instruction: "改接口", depends_on: [], target: "", },
      {
        step_id: "s2",
        instruction: "改页面",
        depends_on: ["s1"],
        target: "",
      },
    ],
  }
  match
    store.record_plan("g-1", "先改接口再改页面", plan, ["t-1", "t-2"]) {
    Ok(_) => ()
    Err(message) => fail("plan should be recorded: " + message)
  }
  store.register_task(
    "t-1",
    "g-1",
    [],
    "",
    status="running",
    plan_step_id="s1",
    instruction="改接口",
  )
  store.register_task(
    "t-2",
    "g-1",
    ["t-1"],
    "",
    status="blocked",
    plan_step_id="s2",
    instruction="改页面",
  )
  store.refresh_goal_status("g-1")
  match @json.parse(store.status_json("{\"goal_id\":\"g-1\"}")) {
    Json::Object(map) => {
      match map.get("goal") {
        Some(Json::Object(goal)) => {
          assert_eq(goal.get("status"), Some(Json::string("running")))
          match goal.get("planVersion") {
            Some(Json::Number(value, ..)) => assert_eq(value, 1.0)
            _ => fail("planVersion should be a number")
          }
          match goal.get("steps") {
            Some(Json::Array(steps)) => assert_eq(steps.length(), 2)
            _ => fail("steps should be an array")
          }
          match goal.get("currentStep") {
            Some(Json::String(current)) =>
              assert_true(current.contains("第 1 步"))
            _ => fail("currentStep should be a string")
          }
          match goal.get("remaining") {
            Some(Json::Number(value, ..)) => assert_eq(value, 2.0)
            _ => fail("remaining should be a number")
          }
        }
        _ => fail("goal should be an object")
      }
      match map.get("message") {
        Some(Json::String(message)) => {
          assert_true(message.contains("第 1 步"))
          assert_true(message.contains("第 2 步"))
          assert_true(message.contains("当前步"))
          assert_true(message.contains("还剩 2 步"))
        }
        _ => fail("message should be a string")
      }
    }
    _ => fail("status_json must return an object")
  }
}

///|
/// A running task with a plan step reports the plan step, not the ACP tool
/// title the backend happens to be executing.
test "a running task speaks its plan step instead of the tool title" {
  let store = TaskStore::new()
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "s1", instruction: "改接口", depends_on: [], target: "", },
    ],
  }
  match store.record_plan("g-1", "改接口", plan, ["t-1"]) {
    Ok(_) => ()
    Err(message) => fail("plan should be recorded: " + message)
  }
  store.register_task(
    "t-1",
    "g-1",
    [],
    "",
    status="running",
    plan_step_id="s1",
    instruction="改接口",
  )
  match store.tasks.val.get("t-1") {
    Some(record) => {
      record.step = "清空场景"
      let message = store.task_spoken_message(record)
      assert_true(message.contains("当前步骤"))
      assert_true(message.contains("第 1 步"))
      assert_true(message.contains("改接口"))
      assert_false(message.contains("清空场景"))
    }
    None => fail("task should exist")
  }
}

///|
/// Without a plan, a tool title is a live action, never a planned step.
test "a running task without a plan labels the tool action" {
  let store = TaskStore::new()
  store.register_task("t-1", "", [], "", status="running")
  match store.tasks.val.get("t-1") {
    Some(record) => {
      record.step = "清空场景"
      let message = store.task_spoken_message(record)
      assert_true(message.contains("当前工具/动作"))
      assert_true(message.contains("清空场景"))
      assert_false(message.contains("当前步骤"))
    }
    None => fail("task should exist")
  }
}

///|
/// Build a two-step goal whose tasks already have the given statuses, so the
/// terminal and blocked status views can be asserted without a runner.
fn seed_two_step_goal(
  store : TaskStore,
  goal_id : String,
  status1 : String,
  status2 : String,
) -> Unit raise {
  let plan : @ports.Plan = {
    goal_id,
    revision: 1,
    steps: [
      { step_id: "s1", instruction: "第一步", depends_on: [], target: "", },
      {
        step_id: "s2",
        instruction: "第二步",
        depends_on: ["s1"],
        target: "",
      },
    ],
  }
  match store.record_plan(goal_id, "目标", plan, ["t-1", "t-2"]) {
    Ok(_) => ()
    Err(message) => fail("plan should be recorded: " + message)
  }
  store.register_task(
    "t-1",
    goal_id,
    [],
    "",
    status=status1,
    plan_step_id="s1",
    instruction="第一步",
  )
  store.register_task(
    "t-2",
    goal_id,
    ["t-1"],
    "",
    status=status2,
    plan_step_id="s2",
    instruction="第二步",
  )
  store.refresh_goal_status(goal_id)
}

///|
fn assert_goal_progress(
  goal : Json,
  step_count : Double,
  current : String,
  remaining : Double,
) -> Unit raise {
  match goal {
    Json::Object(map) => {
      match map.get("stepCount") {
        Some(Json::Number(value, ..)) => assert_eq(value, step_count)
        _ => fail("stepCount should be a number")
      }
      match map.get("currentStep") {
        Some(Json::String(value)) => assert_eq(value, current)
        _ => fail("currentStep should be a string")
      }
      match map.get("remaining") {
        Some(Json::Number(value, ..)) => assert_eq(value, remaining)
        _ => fail("remaining should be a number")
      }
    }
    _ => fail("goal_json must return an object")
  }
}

///|
/// A cancelled goal is fully terminal: no running step and nothing remaining.
/// It must not claim work is still pending.
test "a cancelled goal has no current step and no remaining work" {
  let store = TaskStore::new()
  seed_two_step_goal(store, "g-1", "cancelled", "cancelled")
  match store.goal_json("g-1") {
    Some(goal) => assert_goal_progress(goal, 2.0, "", 0.0)
    None => fail("goal should exist")
  }
  let spoken = store.goal_spoken_message("g-1")
  assert_true(spoken.contains("已取消"))
  // A cancelled goal must never sound like a completed one.
  assert_true(spoken.contains("不是完成"))
  assert_true(spoken.contains("未完成的步骤不再执行"))
  assert_false(spoken.contains("还剩"))
}

///|
/// A failed goal is fully terminal too: the failure is reported and no step is
/// presented as current or remaining.
test "a failed goal has no current step and no remaining work" {
  let store = TaskStore::new()
  seed_two_step_goal(store, "g-1", "failed", "failed")
  match store.goal_json("g-1") {
    Some(goal) => assert_goal_progress(goal, 2.0, "", 0.0)
    None => fail("goal should exist")
  }
  let spoken = store.goal_spoken_message("g-1")
  assert_true(spoken.contains("失败"))
  assert_true(spoken.contains("所有步骤都已结束"))
  assert_false(spoken.contains("还剩"))
}

///|
/// A blocked step is not terminal: it counts as remaining, and the blocked
/// step is the next thing the user can expect.
test "a blocked goal counts the waiting step as remaining and names it" {
  let store = TaskStore::new()
  seed_two_step_goal(store, "g-1", "completed", "blocked")
  match store.goal_json("g-1") {
    Some(goal) => assert_goal_progress(goal, 2.0, "第 2 步 [s2]", 1.0)
    None => fail("goal should exist")
  }
  let spoken = store.goal_spoken_message("g-1")
  assert_true(spoken.contains("等待前置"))
  assert_true(spoken.contains("当前步：第 2 步 [s2]"))
  assert_true(spoken.contains("还剩 1 步"))
}

///|
/// A queued goal names the same current step in speech as the machine field,
/// without claiming a step is running when none is.
test "a queued goal names the same current step in both views" {
  let store = TaskStore::new()
  seed_two_step_goal(store, "g-2", "completed", "queued")
  match store.goal_json("g-2") {
    Some(goal) => assert_goal_progress(goal, 2.0, "第 2 步 [s2]", 1.0)
    None => fail("goal should exist")
  }
  let spoken = store.goal_spoken_message("g-2")
  assert_true(spoken.contains("当前步：第 2 步 [s2]"))
  assert_true(spoken.contains("排队中"))
  assert_true(spoken.contains("还剩 1 步"))
}

///|
/// A long plan is not read aloud in full. The spoken answer carries state,
/// the current step, the remaining count and at most three short titles;
/// machine queries still carry every step.
test "long plans get a compact spoken summary" {
  let store = TaskStore::new()
  store.begin_planning("g-long", "长计划")
  let steps : Array[@ports.PlanStep] = []
  let task_ids : Array[String] = []
  for index in 1..<9 {
    steps.push({
      step_id: "s" + index.to_string(),
      instruction: "很长的步骤描述占位符第" +
      index.to_string() +
      "步",
      depends_on: [],
      target: "",
    })
    task_ids.push("t-" + index.to_string())
  }
  let plan : @ports.Plan = { goal_id: "g-long", revision: 1, steps, }
  match store.record_plan("g-long", "长计划", plan, task_ids) {
    Ok(_) => ()
    Err(message) => fail("plan should be recorded: " + message)
  }
  // Only the first task runs; the other seven stay queued.
  store.register_task(
    "t-1",
    "g-long",
    [],
    "",
    status="running",
    plan_step_id="s1",
    instruction="很长的步骤描述占位符第1步",
  )
  store.refresh_goal_status("g-long")
  let spoken = store.goal_spoken_message("g-long")
  assert_true(spoken.contains("共 8 步"))
  assert_true(spoken.contains("当前步"))
  assert_true(spoken.contains("还剩 8 步"))
  assert_true(spoken.contains("第 3 步"))
  assert_false(spoken.contains("第 4 步"))
  assert_true(spoken.length() < 260)
  // The machine view keeps the complete outline.
  match store.goal_json("g-long") {
    Some(Json::Object(goal)) =>
      match goal.get("steps") {
        Some(Json::Array(items)) => assert_eq(items.length(), 8)
        _ => fail("machine query must keep every step")
      }
    _ => fail("goal should exist")
  }
}

///|
test "graceful cancel seals a snapshot at the cancel instant" {
  let store = TaskStore::new()
  seed_two_step_goal(store, "g-1", "running", "queued")
  let _ = store.task_store(
    "t-1", "running", "partial answer", "正在读文件",
  )
  match store.cancel_task("t-1", "graceful", "user") {
    Some(record) => {
      assert_eq(record.status, "cancelled")
      assert_eq(record.scene_text, "partial answer")
      assert_eq(record.step, "正在读文件")
      assert_eq(record.cancel_mode, "graceful")
      assert_true(record.cancelled_at > 0L)
      assert_true(record.text.contains("已取消"))
      assert_true(record.text.contains("不是完成"))
      assert_true(record.text.contains("已完成"))
      assert_true(record.text.contains("剩余"))
      // The step that was running is interrupted, not left as remaining.
      assert_true(record.text.contains("已中断"))
      assert_true(record.text.contains("partial answer"))
      assert_eq(record.completed_steps, 0)
      assert_eq(record.remaining_steps, 1)
      assert_true(record.scene_sealed)
    }
    None => fail("graceful cancel should succeed")
  }
  // A late text event reaches the record through `task_store` (as
  // `task_progress` does). A cancelled record rejects it, so no later
  // artifact can rewrite the sealed scene.
  match store.task_store("t-1", "running", "late partial", "补写动作") {
    Some(_) => fail("a cancelled record must reject late writes")
    None => ()
  }
  match store.tasks.val.get("t-1") {
    Some(record) => {
      assert_eq(record.scene_text, "partial answer")
      assert_false(record.text.contains("late partial"))
      assert_eq(record.remaining_steps, 1)
    }
    None => fail("the cancelled record must remain")
  }
}

///|
test "forced cancel seals the scene at once and reports unknown residue" {
  let store = TaskStore::new()
  let _ = store.task_store("t-1", "running", "partial", "动作")
  match store.cancel_task("t-1", "forced", "forced: immediate seal") {
    Some(record) => {
      assert_eq(record.cancel_mode, "forced")
      assert_true(record.scene_sealed)
      assert_eq(record.scene_text, "partial")
      assert_true(record.text.contains("强制取消"))
      assert_false(record.text.contains("销毁"))
      assert_true(record.text.contains("残留未知"))
      assert_true(record.text.contains("不是完成"))
    }
    None => fail("forced cancel should succeed")
  }
  match store.task_store("t-1", "running", "later", "晚到") {
    Some(_) => fail("a forced cancel must not accept late writes")
    None => ()
  }
}

///|
test "cancelled records are capped and unreferenced archives are pruned" {
  let store = TaskStore::new()
  for i in 0..<6 {
    let id = "t-" + i.to_string()
    let _ = store.task_store(id, "running", "", "")
    ignore(store.cancel_task(id, "graceful", "user"))
  }
  // A live task still waiting on t-5 keeps that archive alive.
  store.register_task("live", "g-1", ["t-5"], "", status="running")
  assert_eq(store.prune_cancelled(2), 4)
  assert_eq(store.task_status("t-0"), None)
  assert_eq(store.task_status("t-4"), Some("cancelled"))
  assert_eq(store.task_status("t-5"), Some("cancelled"))
  assert_eq(store.task_status("live"), Some("running"))
}

///|
test "status_json reads a cancelled task summary and the goal archive" {
  let store = TaskStore::new()
  seed_two_step_goal(store, "g-1", "running", "queued")
  let _ = store.task_store("t-1", "running", "partial", "动作")
  ignore(store.cancel_task("t-1", "forced", "forced: immediate seal"))
  ignore(store.cancel_task("t-2", "graceful", "cascade"))
  store.refresh_goal_status("g-1")
  let status_text = store.status_json("{\"task_id\":\"t-1\"}")
  match @json.parse(status_text) {
    Json::Object(map) => {
      assert_eq(map.get("status"), Some(Json::string("ok")))
      match map.get("task") {
        Some(Json::Object(task)) => {
          assert_eq(task.get("state"), Some(Json::string("cancelled")))
          assert_eq(task.get("cancelMode"), Some(Json::string("forced")))
          // Snapshot at t-1's cancel instant: s1 was interrupted, s2 was
          // still queued and counted as remaining. Later cascades do not
          // rewrite the archived counts.
          assert_true(status_text.contains("\"completedSteps\":0"))
          assert_true(status_text.contains("\"remainingSteps\":1"))
          match task.get("text") {
            Some(Json::String(text)) => {
              assert_true(text.contains("强制取消"))
              assert_true(text.contains("剩余"))
              assert_true(text.contains("已中断"))
              assert_true(text.contains("partial"))
            }
            _ => fail("summary must be a string")
          }
        }
        _ => fail("task must be an object")
      }
      match map.get("goal") {
        Some(Json::Object(goal)) => {
          assert_eq(goal.get("status"), Some(Json::string("cancelled")))
          assert_eq(goal.get("cancelMode"), Some(Json::string("forced")))
          match goal.get("cancelSummary") {
            Some(Json::String(text)) =>
              assert_true(text.contains("不是完成"))
            _ => fail("goal summary must be a string")
          }
        }
        _ => fail("goal must be an object")
      }
      match map.get("message") {
        Some(Json::String(text)) => assert_true(text.contains("强制取消"))
        _ => fail("message must be a string")
      }
    }
    _ => fail("status_json must return an object")
  }
}

///|
test "a planning goal cancel is honest about having no steps" {
  let store = TaskStore::new()
  store.begin_planning("g-1", "先改接口")
  assert_true(store.cancel_planning_goal("g-1"))
  match store.goal_json("g-1") {
    Some(Json::Object(goal)) => {
      assert_eq(goal.get("status"), Some(Json::string("cancelled")))
      assert_eq(goal.get("cancelMode"), Some(Json::string("graceful")))
      match goal.get("cancelSummary") {
        Some(Json::String(text)) => {
          assert_true(text.contains("尚未拆步"))
          assert_true(text.contains("不是完成"))
        }
        _ => fail("goal summary must be a string")
      }
    }
    Some(_) => fail("goal_json must return an object")
    None => fail("the planning goal must remain queryable")
  }
  let spoken = store.goal_spoken_message("g-1")
  assert_true(spoken.contains("已取消"))
  assert_true(spoken.contains("尚未拆步"))
  assert_false(spoken.contains("所有步骤都已结束"))
}
