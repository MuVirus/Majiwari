// The one state machine both the browser and a future desktop shell drive.
// It holds no handles: no socket, no timer, no DOM. A shell copies the parts it
// renders and owns everything the state cannot express (audio, reconnects).

///|
#derive(Eq, Debug)
pub(all) enum ConnectionStatus {
  Disconnected
  Connecting
  Connected
  Failed
}

///|
#derive(Eq, Debug)
pub(all) struct TaskEntry {
  task_id : String
  status : String
  step : String
  text : String
  goal_id : String
  depends_on : Array[String]
  blocked_by : Array[String]
  result_ref : String
  /// Outline node this task was projected from, or `""` for a standalone task.
  plan_step_id : String
}

///|
/// One step of a goal outline. The array order is the planner's order.
#derive(Eq, Debug)
pub(all) struct GoalStepEntry {
  step_id : String
  task_id : String
  instruction : String
  status : String
  depends_on : Array[String]
}

///|
/// A full goal snapshot. `goal.updated` replaces the whole entry by `goal_id`.
#derive(Eq, Debug)
pub(all) struct GoalEntry {
  goal_id : String
  state : String
  text : String
  plan_version : Int32
  steps : Array[GoalStepEntry]
}

///|
#derive(Eq, Debug)
pub(all) struct TranscriptEntry {
  role : String
  text : String
  /// A closed line belongs to a finished segment; the next text for the same
  /// role starts a new line.
  closed : Bool
}

///|
#derive(Eq, Debug)
pub(all) struct PermissionState {
  id : String
  text : String
  timeout_ms : Int32
  options : Array[String]
}

///|
/// Bounded event log kept for diagnostics. Newest first, capped at
/// `max_event_log` entries.
pub let max_event_log : Int32 = 200

///|
#derive(Eq, Debug)
pub(all) struct ClientState {
  mut connection : ConnectionStatus
  mut fatal : Bool
  mut session_id : String
  mut backend : String
  mut agent : String
  mut workspace : String
  /// Selected per-session overrides; empty means the process default.
  mut realtime_model : String
  mut realtime_voice : String
  mut acp_model : String
  /// Selected voice pipeline override; empty means the deployment default.
  mut voice_pipeline : String
  /// Selected segmented-pipeline overrides; empty means the process default.
  mut asr_model : String
  mut tts_model : String
  mut tts_voice : String
  mut tasks : Array[TaskEntry]
  mut goals : Array[GoalEntry]
  mut transcript : Array[TranscriptEntry]
  mut permission : PermissionState?
  mut events : Array[String]
  mut revision : Int32
}

///|
pub fn initial_state() -> ClientState {
  {
    connection: Disconnected,
    fatal: false,
    session_id: "",
    backend: "",
    agent: "",
    workspace: "",
    realtime_model: "",
    realtime_voice: "",
    acp_model: "",
    voice_pipeline: "",
    asr_model: "",
    tts_model: "",
    tts_voice: "",
    tasks: [],
    goals: [],
    transcript: [],
    permission: None,
    events: [],
    revision: 0,
  }
}

///|
/// Deep copy so a renderer's equality check cannot alias arrays the reducer
/// later mutates in place.
pub fn copy_state(state : ClientState) -> ClientState {
  {
    connection: state.connection,
    fatal: state.fatal,
    session_id: state.session_id,
    backend: state.backend,
    agent: state.agent,
    workspace: state.workspace,
    realtime_model: state.realtime_model,
    realtime_voice: state.realtime_voice,
    acp_model: state.acp_model,
    voice_pipeline: state.voice_pipeline,
    asr_model: state.asr_model,
    tts_model: state.tts_model,
    tts_voice: state.tts_voice,
    tasks: state.tasks.map(fn(entry) { entry }),
    goals: state.goals.map(fn(goal) {
      {
        goal_id: goal.goal_id,
        state: goal.state,
        text: goal.text,
        plan_version: goal.plan_version,
        steps: goal.steps.map(fn(step) {
          {
            step_id: step.step_id,
            task_id: step.task_id,
            instruction: step.instruction,
            status: step.status,
            depends_on: step.depends_on.map(fn(dep) { dep }),
          }
        }),
      }
    }),
    transcript: state.transcript.map(fn(entry) { entry }),
    permission: match state.permission {
      Some(permission) =>
        Some({
          id: permission.id,
          text: permission.text,
          timeout_ms: permission.timeout_ms,
          options: permission.options.map(fn(option) { option }),
        })
      None => None
    },
    events: state.events.map(fn(event) { event }),
    revision: state.revision,
  }
}

///|
pub fn add_event_log(state : ClientState, message : String) -> Unit {
  state.events.insert(0, message)
  if state.events.length() > max_event_log {
    state.events = state.events[:max_event_log].to_owned()
  }
}

///|
/// Begin a new session. A reconnect opens a new upstream session too, so every
/// session-scoped view is dropped here instead of lingering in the shell.
pub fn start_connecting(state : ClientState) -> Unit {
  state.connection = Connecting
  state.fatal = false
  state.session_id = ""
  state.tasks = []
  state.goals = []
  state.transcript = []
  state.permission = None
  state.revision = state.revision + 1
}

///|
pub fn mark_connected(state : ClientState) -> Unit {
  state.connection = Connected
  state.fatal = false
  state.revision = state.revision + 1
}

///|
pub fn mark_failed(state : ClientState, message : String) -> Unit {
  state.connection = Failed
  state.fatal = true
  add_event_log(state, message)
  state.revision = state.revision + 1
}

///|
pub fn mark_closed(state : ClientState, reason : String) -> Unit {
  state.connection = Disconnected
  if reason != "" {
    add_event_log(state, "closed: \{reason}")
  }
  state.revision = state.revision + 1
}

///|
pub fn find_task(state : ClientState, task_id : String) -> TaskEntry? {
  for entry in state.tasks {
    if entry.task_id == task_id {
      return Some(entry)
    }
  }
  None
}

///|
pub fn find_goal(state : ClientState, goal_id : String) -> GoalEntry? {
  for entry in state.goals {
    if entry.goal_id == goal_id {
      return Some(entry)
    }
  }
  None
}
