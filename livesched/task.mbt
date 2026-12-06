///|
/// The latest state of one delegated task. Kept for status queries and for
/// making cancellation idempotent. Mutated in place so the flusher and the
/// progress ticker observe the same record.
pub(all) struct TaskRecord {
  task_id : String
  mut status : String
  mut text : String
  mut step : String
  /// `step` and `text` at the last progress announcement, so the ticker only
  /// speaks when something changed.
  mut announced : String
}

///|
/// The task record table of one session: latest state by task id plus ids in
/// acceptance order. Holds only pure state; queues, permissions and the async
/// pumps stay in their host module.
pub(all) struct TaskStore {
  tasks : Ref[Map[String, TaskRecord]]
  task_order : Ref[Array[String]]
}

///|
pub fn TaskStore::new() -> TaskStore {
  { tasks: Ref(Map([])), task_order: Ref([]), }
}

///|
/// Update the stored record, creating it on first sight. Once cancelled, the
/// record is final: late running/completed updates must not resurrect the
/// task, and the terminal event must not be announced twice. Returns `None`
/// when the update was rejected.
pub fn TaskStore::task_store(
  self : TaskStore,
  task_id : String,
  status : String,
  text : String,
  step : String,
) -> TaskRecord? {
  let existing = self.tasks.val.get(task_id)
  match existing {
    Some(record) if record.status == "cancelled" => return None
    _ => ()
  }
  match existing {
    Some(record) => {
      record.status = status
      record.text = text
      record.step = step
      Some(record)
    }
    None => {
      let record : TaskRecord = { task_id, status, text, step, announced: "", }
      self.tasks.val.set(task_id, record)
      self.task_order.val.push(task_id)
      Some(record)
    }
  }
}

///|
pub fn TaskStore::task_status(self : TaskStore, task_id : String) -> String? {
  match self.tasks.val.get(task_id) {
    Some(record) => Some(record.status)
    None => None
  }
}

///|
pub fn TaskStore::is_cancelled(self : TaskStore, task_id : String) -> Bool {
  match self.task_status(task_id) {
    Some(status) => status == "cancelled"
    None => false
  }
}

///|
pub fn TaskStore::latest_task_id(self : TaskStore) -> String? {
  let order = self.task_order.val
  let mut index = order.length() - 1
  while index >= 0 {
    let task_id = order[index]
    if self.tasks.val.contains(task_id) {
      return Some(task_id)
    }
    index = index - 1
  }
  None
}
