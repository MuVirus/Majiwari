///|
/// A progress note must say it is progress, not completion, and must take its
/// step text from the plan rather than from an ACP tool title.
test "progress is framed as progress and uses the plan step" {
  let store = test_store()
  store.begin_planning("g-1", "先改接口")
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "s1", instruction: "改接口", depends_on: [], target: "", },
    ],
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
  let store = test_store()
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

///|
/// How many times `needle` occurs in `text`, counted by splitting so no string
/// index arithmetic is needed.
fn occurrences(text : String, needle : String) -> Int32 {
  let mut parts : Int32 = 0
  for _ in text.split(needle) {
    parts = parts + 1
  }
  parts - 1
}

///|
/// A burst of text deltas inside one window must stage one note per task and
/// flush as a single spoken announcement, not one turn per delta.
async test "progress deltas in one window collapse into one announcement" {
  let sched = test_scheduler("s-1", 4, true)
  sched.store.register_task("t-1", "", [], "", status="running")
  for index in 0..<20 {
    sched.task_progress("t-1", "delta " + index.to_string(), "")
  }
  assert_eq(sched.progress_buffer.val.length(), 1)
  sched.flush_progress_announcement()
  assert_eq(sched.progress_buffer.val.length(), 0)
  match sched.take_announcement() {
    Some(announcement) => {
      assert_eq(announcement.kind, @ports.AnnouncementKind::Progress)
      assert_true(announcement.text.contains("t-1"))
    }
    None => fail("the window should have produced one announcement")
  }
  let extra = sched.announcements.try_get() catch { _ => None }
  match extra {
    None => ()
    Some(_) => fail("one window must not produce more than one announcement")
  }
}

///|
/// Several running tasks are merged into one note: every task appears once
/// and the progress-only instruction is written once, not once per task.
async test "multi-task progress merges each task once with one instruction" {
  let sched = test_scheduler("s-1", 8, true)
  for id in ["t-3", "t-1", "t-2"] {
    sched.store.register_task(id, "", [], "", status="running")
    sched.task_progress(id, "delta-" + id, "")
  }
  // A later delta for the same task replaces its staged note.
  sched.task_progress("t-1", "delta-t-1-new", "")
  assert_eq(sched.progress_buffer.val.length(), 3)
  let summary = match sched.take_progress_summary() {
    Some(text) => text
    None => fail("the window should have collected progress")
  }
  assert_eq(occurrences(summary, "任务 t-1："), 1)
  assert_eq(occurrences(summary, "任务 t-2："), 1)
  assert_eq(occurrences(summary, "任务 t-3："), 1)
  assert_eq(occurrences(summary, "这是进展，不是完成"), 1)
  assert_true(summary.contains("t-1"))
  assert_true(summary.contains("t-2"))
  assert_true(summary.contains("t-3"))
}

///|
/// A terminal result keeps its own turn, and reaching a terminal state drops
/// the task's staged progress: the next window must not speak a stale "still
/// working" note after the outcome.
async test "a terminal task does not backfill stale progress" {
  let sched = test_scheduler("s-1", 4, true)
  let sink = RecordingSink::new()
  sched.store.register_task("t-1", "", [], "", status="running")
  sched.task_progress("t-1", "delta", "")
  assert_eq(sched.progress_buffer.val.length(), 1)
  // The runner marks the task terminal before queueing its result.
  sched.task_updated(sink as &EventSink, "t-1", "completed", "done", "")
  sched.announcements.put(
    Some({
      kind: @ports.AnnouncementKind::Result,
      text: background_result_text("done"),
    }),
  )
  match sched.take_announcement() {
    Some(first) => {
      assert_eq(first.kind, @ports.AnnouncementKind::Result)
      assert_true(first.text.contains("done"))
      assert_true(first.text.contains("最终结果"))
    }
    None => fail("the result must get its own turn")
  }
  // The terminal emit cleared the window; nothing stale survives it.
  assert_eq(sched.progress_buffer.val.length(), 0)
  sched.flush_progress_announcement()
  let extra = sched.announcements.try_get() catch { _ => None }
  match extra {
    None => ()
    Some(_) =>
      fail("a terminal task must not backfill progress at the next window")
  }
}

///|
/// A note staged for a task that is already terminal is filtered at drain
/// time too, so a racing delta cannot revive a stale progress announcement.
async test "terminal tasks are filtered from the progress window at drain" {
  let sched = test_scheduler("s-1", 4, true)
  sched.store.register_task("t-1", "", [], "", status="completed")
  sched.stage_progress("t-1", "stale note")
  match sched.take_progress_summary() {
    Some(_) => fail("a terminal task must never produce progress speech")
    None => ()
  }
  assert_eq(sched.progress_buffer.val.length(), 0)
}

///|
/// The single-task window speaks the freshest staged text, not a place
/// recomputed from the record at flush time.
async test "single-task progress speaks the staged window text" {
  let sched = test_scheduler("s-1", 4, true)
  sched.store.register_task("t-1", "", [], "", status="running")
  sched.stage_progress("t-1", "窗口里的最新进展")
  let summary = match sched.take_progress_summary() {
    Some(text) => text
    None => fail("the window should have collected progress")
  }
  assert_true(summary.contains("窗口里的最新进展"))
  assert_false(summary.contains("尚未返回结果"))
  assert_true(summary.contains("不是完成"))
}
