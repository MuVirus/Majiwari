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
