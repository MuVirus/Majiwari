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
