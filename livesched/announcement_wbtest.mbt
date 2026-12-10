///|
/// A progress note must say it is progress, not completion, and must take its
/// step text from the plan rather than from an ACP tool title.
test "progress is framed as progress and uses the plan step" {
  let store = TaskStore::new()
  store.begin_planning("g-1", "先改接口")
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [{ step_id: "s1", instruction: "改接口", depends_on: [], }],
  }
  match store.record_plan("g-1", "先改接口", plan, ["t-1"]) {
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
      // The ACP tool title is a running detail, not a plan step.
      record.step = "清空场景"
      let text = background_progress_text(store, record)
      assert_true(text.contains("不是完成"))
      assert_true(text.contains("第 1 步"))
      assert_true(text.contains("[s1]"))
      assert_true(text.contains("改接口"))
      assert_false(text.contains("清空场景"))
      assert_false(text.contains("最终结果"))
    }
    None => fail("task should exist")
  }
}

///|
/// Only a result may carry final wording; progress never does.
test "only result text carries final wording" {
  let result = background_result_text("答案")
  assert_true(result.contains("最终结果"))
  assert_true(result.contains("任务已完成"))
  assert_true(result.contains("答案"))
}

///|
/// Progress is explicitly not completion, in wording and in what it claims.
test "progress never claims completion" {
  let store = TaskStore::new()
  store.register_task("t-1", "", [], "", status="running")
  match store.tasks.val.get("t-1") {
    Some(record) => {
      let text = background_progress_text(store, record)
      assert_true(text.contains("不是完成"))
      // The instruction may mention the phrase to forbid it; the note itself
      // carries no final-result wording.
      assert_false(text.contains("最终"))
      assert_true(text.contains("仍在后台执行"))
    }
    None => fail("task should exist")
  }
}

///|
/// A failure is reported as a failure, never as a completed result.
test "failure text does not claim completion" {
  let text = background_failure_text("工具报错")
  assert_true(text.contains("任务失败"))
  assert_true(text.contains("工具报错"))
  assert_false(text.contains("已完成"))
  assert_false(text.contains("最终结果"))
}
