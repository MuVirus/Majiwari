///|
/// A profile with unmistakable markers, proving the scheduler takes its wording
/// from the injected profile rather than from framework-side strings.
struct MarkerProfile {}

///|
fn MarkerProfile::new() -> MarkerProfile {
  MarkerProfile::{ }
}

///|
impl @ports.ApplicationProfile for MarkerProfile with fn tools(_self) {
  []
}

///|
impl @ports.ApplicationProfile for MarkerProfile with fn receipt(
  _self,
  _receipt,
) {
  "marker-receipt"
}

///|
impl @ports.ApplicationProfile for MarkerProfile with fn instructions(
  _self,
  _supports_tools,
) {
  ""
}

///|
impl @ports.ApplicationProfile for MarkerProfile with fn progress_place(
  _self,
  _step,
) {
  "MARKER-PLACE"
}

///|
impl @ports.ApplicationProfile for MarkerProfile with fn progress_text(
  _self,
  task_id,
  progress,
) {
  "MARKER-PROGRESS:" + task_id + ":" + progress
}

///|
impl @ports.ApplicationProfile for MarkerProfile with fn task_status_text(
  _self,
  _info,
) {
  "MARKER-STATUS"
}

///|
impl @ports.ApplicationProfile for MarkerProfile with fn cancel_notice(
  _self,
  notice,
) {
  match notice {
    @ports.CancelNotice::TaskCancelled(task_id~, ..) =>
      "MARKER-CANCEL:" + task_id
    _ => "MARKER-OTHER-CANCEL"
  }
}

///|
/// The scheduler and its task store reach every announcement and status
/// sentence through the injected profile, so another application can replace
/// the wording without touching livesched.
async test "scheduler wording comes from the injected profile" {
  let profile = MarkerProfile::new()
  let sched = Scheduler::new(
    "s-1",
    4,
    true,
    profile as &@ports.ApplicationProfile,
  )
  sched.store.register_task("t-1", "", [], "", status="running")
  sched.task_progress("t-1", "delta", "")
  let summary = match sched.take_progress_summary() {
    Some(text) => text
    None => fail("progress should be staged")
  }
  assert_eq(summary, "MARKER-PROGRESS:t-1:MARKER-PLACE")
  match sched.store.tasks.val.get("t-1") {
    Some(record) =>
      assert_eq(sched.store.task_spoken_message(record), "MARKER-STATUS")
    None => fail("task should exist")
  }
  sched.store.register_task("t-2", "", [], "", status="running")
  let sink = RecordingSink::new()
  let cancelled = sched.cancel_json(
    sink as &EventSink,
    None,
    "{\"task_id\":\"t-2\"}",
  )
  match @json.parse(cancelled) {
    Json::Object(root) =>
      assert_eq(root.get("message"), Some(Json::string("MARKER-CANCEL:t-2")))
    _ => fail("cancel_json must return an object")
  }
}
