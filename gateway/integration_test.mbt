///|
/// The application layer used by the integration tests.
///
/// The black-box test package cannot see the white-box test profile, so the
/// standard surface is declared here as well. The names are the ones the
/// scripted model calls.
struct SessionProfile {
  prefix : String
}

///|
fn SessionProfile::new(prefix~ : String = "") -> SessionProfile {
  { prefix, }
}

///|
fn session_tool_name(prefix : String, tool : @ports.TaskTool) -> String {
  let base = match tool {
    @ports.TaskTool::DelegateGoal => "delegate_goal"
    @ports.TaskTool::DelegateTask => "delegate_task"
    @ports.TaskTool::SubmitPlan => "submit_plan"
    @ports.TaskTool::QueryTaskStatus => "get_agent_task_status"
    @ports.TaskTool::CancelTask => "cancel_agent_task"
  }
  prefix + base
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn tools(self) {
  [
    {
      tool: @ports.TaskTool::DelegateGoal,
      name: session_tool_name(self.prefix, @ports.TaskTool::DelegateGoal),
      description: "Hand one goal to the background agent.",
      advertised: true,
    },
    {
      tool: @ports.TaskTool::DelegateTask,
      name: session_tool_name(self.prefix, @ports.TaskTool::DelegateTask),
      description: "Hand one task to the background agent.",
      advertised: false,
    },
    {
      tool: @ports.TaskTool::QueryTaskStatus,
      name: session_tool_name(self.prefix, @ports.TaskTool::QueryTaskStatus),
      description: "Read the state of accepted work.",
      advertised: true,
    },
    {
      tool: @ports.TaskTool::CancelTask,
      name: session_tool_name(self.prefix, @ports.TaskTool::CancelTask),
      description: "Stop accepted work.",
      advertised: true,
    },
    {
      tool: @ports.TaskTool::SubmitPlan,
      name: session_tool_name(self.prefix, @ports.TaskTool::SubmitPlan),
      description: "Submit a whole dependency graph.",
      advertised: true,
    },
  ]
}

///|
/// The receipt sentence marks which variant the gateway built, so the test can
/// check that the gateway picks the right one. The wording itself belongs to
/// the application layer.
impl @ports.ApplicationProfile for SessionProfile with fn receipt(
  _self,
  receipt,
) {
  match receipt {
    @ports.ToolReceipt::GoalAccepted(goal_id~, planning~) => {
      let _ = goal_id
      if planning {
        "goal accepted and planning"
      } else {
        "goal accepted and running directly"
      }
    }
    @ports.ToolReceipt::TaskAccepted(task_id~, blocked~) => {
      let _ = task_id
      if blocked {
        "task accepted and blocked"
      } else {
        "task accepted and running"
      }
    }
    @ports.ToolReceipt::PlanAccepted(goal_id~, waiting~) => {
      let _ = goal_id
      if waiting {
        "plan accepted and waiting"
      } else {
        "plan accepted and running"
      }
    }
  }
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn instructions(
  _self,
  supports_tools,
) {
  if supports_tools {
    "test profile: tools available"
  } else {
    "test profile: voice only"
  }
}

///|
fn session_truncate(text : String, limit : Int32) -> String {
  if text.length() <= limit {
    text
  } else if limit <= 0 {
    ""
  } else {
    text[:limit - 1].to_owned() + "…"
  }
}

///|
fn session_step_label(status : String) -> String {
  match status {
    "queued" => "排队中"
    "blocked" => "等待前置"
    "running" => "执行中"
    "completed" => "已完成"
    "failed" => "失败"
    "cancelled" => "已取消"
    _ => status
  }
}

///|
fn session_state_label(state : String) -> String {
  match state {
    "planning" => "正在规划"
    "planned" => "已规划"
    "running" => "正在执行"
    "completed" => "已完成"
    "failed" => "失败"
    "cancelled" => "已取消"
    _ => "状态是 " + state
  }
}

///|
fn session_step_is_open(status : String) -> Bool {
  status != "completed" && status != "failed" && status != "cancelled"
}

///|
fn session_step_place(step : @ports.TaskStepInfo) -> String {
  "第 " +
  step.index.to_string() +
  " 步 [" +
  step.step_id +
  "] " +
  session_truncate(step.instruction, 80)
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn result_text(
  _self,
  text,
) {
  "任务已完成，这是最终结果。\n\n结果：\n" + text
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn failure_text(
  _self,
  message,
) {
  "任务失败。请如实、简短地告诉用户失败原因，不要编造成功。\n\n原因：\n" +
  message
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn progress_text(
  _self,
  task_id,
  progress,
) {
  "任务 " +
  task_id +
  " 仍在后台执行。当前进展：" +
  progress +
  "\n\n这是进展，不是完成，不得声称任务已完成。请用一句简短自然的口语告诉用户当前进展；不要调用工具，不要复述计划之外的细节。"
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn merged_progress_text(
  _self,
  lines,
) {
  let rendered : Array[String] = []
  for line in lines {
    rendered.push("- 任务 " + line.task_id + "：" + line.text)
  }
  "[后台进展]\n" +
  rendered.join("\n") +
  "\n\n这是进展，不是完成，不得声称任务已完成。请用一句简短自然的口语告诉用户当前进展；不要调用工具，不要复述计划之外的细节。"
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn progress_place(
  _self,
  step,
) {
  match step {
    Some(step) =>
      session_step_place(step) + "（" + session_step_label(step.status) + "）"
    None => "任务仍在后台执行，尚未返回结果"
  }
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn plan_ready_text(
  _self,
  notice,
) {
  let lines : Array[String] = []
  lines.push(
    "目标 " +
    notice.goal_id +
    " 的计划已就绪，共 " +
    notice.steps.length().to_string() +
    " 步（planVersion " +
    notice.plan_version.to_string() +
    "）。这是计划，不是完成，不要声称任务已完成。",
  )
  let executable : Array[String] = []
  for step in notice.steps {
    let dependency = if step.depends_on.is_empty() {
      ""
    } else {
      "，依赖 " + step.depends_on.join("、")
    }
    lines.push(
      "第 " +
      step.index.to_string() +
      " 步 [" +
      step.step_id +
      "] " +
      session_truncate(step.instruction, 80) +
      "（" +
      session_step_label(step.status) +
      dependency +
      "）",
    )
    if step.executable {
      executable.push(
        "第 " +
        step.index.to_string() +
        " 步 " +
        session_truncate(step.instruction, 40),
      )
    }
  }
  let current = if executable.is_empty() {
    "当前没有可立即执行的步骤。"
  } else {
    "当前可执行：" + executable.join("；") + "。"
  }
  lines.push(
    current +
    "用户问起进度时按以上步骤回答；不要重复朗读整份计划。",
  )
  lines.join("\n")
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn task_status_text(
  _self,
  info,
) {
  match info {
    @ports.TaskStatusInfo::Blocked(task_id~, depends_on~) =>
      "任务 " +
      task_id +
      " 正在等待前置任务 " +
      depends_on.join("、") +
      " 完成。"
    @ports.TaskStatusInfo::Queued(task_id~) =>
      "任务 " + task_id + " 正在排队，稍后开始执行。"
    @ports.TaskStatusInfo::Running(task_id~, plan_step~, action~) =>
      "任务 " +
      task_id +
      " 正在执行" +
      (match plan_step {
        Some(step) => "，当前步骤：" + session_step_place(step) + "。"
        None =>
          if action == "" {
            "。"
          } else {
            "，当前工具/动作：" + action + "。"
          }
      })
    @ports.TaskStatusInfo::Completed(task_id~, result~) =>
      "任务 " +
      task_id +
      " 已完成。结果：" +
      session_truncate(result, 500)
    @ports.TaskStatusInfo::Failed(task_id~, reason~) =>
      "任务 " + task_id + " 失败：" + session_truncate(reason, 500)
    @ports.TaskStatusInfo::Cancelled(task_id~, forced~, summary~) =>
      if forced {
        "任务 " +
        task_id +
        " 已强制取消（立即封存，已取消，不是完成），可能留下部分产物。现场摘要：" +
        session_truncate(summary, 400)
      } else {
        "任务 " +
        task_id +
        " 已取消，不是完成。现场摘要：" +
        session_truncate(summary, 400)
      }
    @ports.TaskStatusInfo::Other(task_id~, status~) =>
      "任务 " + task_id + " 的状态是 " + status + "。"
  }
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn goal_status_text(
  _self,
  info,
) {
  match info {
    @ports.GoalStatusInfo::Unknown(goal_id~) =>
      "目标 " + goal_id + " 的状态未知。"
    @ports.GoalStatusInfo::Planning(goal_id~) =>
      "目标 " + goal_id + " 正在规划，尚未拆步。"
    @ports.GoalStatusInfo::CancelledBeforePlan(goal_id~) =>
      "目标 " + goal_id + " 已取消，不是完成；尚未拆步。"
    @ports.GoalStatusInfo::NoPlan(goal_id~, status~) =>
      "目标 " +
      goal_id +
      " " +
      session_state_label(status) +
      "，没有可读的步骤。"
    @ports.GoalStatusInfo::WithPlan(
      goal_id~,
      status~,
      plan_version~,
      steps~,
      current~,
      remaining~,
    ) => {
      let parts : Array[String] = []
      for step in steps {
        if parts.length() < 3 {
          parts.push(
            "第 " +
            step.index.to_string() +
            " 步 " +
            session_truncate(step.instruction, 20) +
            "（" +
            session_step_label(step.status) +
            "）",
          )
        }
      }
      let head = "目标 " +
        goal_id +
        " " +
        session_state_label(status) +
        "（planVersion " +
        plan_version.to_string() +
        "），共 " +
        steps.length().to_string() +
        " 步："
      let body = head + parts.join("；") + "。"
      let current_note = match current {
        Some(step) =>
          "当前步：第 " +
          step.index.to_string() +
          " 步 [" +
          step.step_id +
          "]。"
        None =>
          if remaining > 0 {
            "当前没有正在执行的步骤。"
          } else {
            ""
          }
      }
      let tail = if status == "cancelled" {
        "目标已取消，不是完成；" +
        (if remaining > 0 {
          "还剩 " + remaining.to_string() + " 步未执行。"
        } else {
          "未完成的步骤不再执行。"
        })
      } else if remaining > 0 {
        "还剩 " + remaining.to_string() + " 步。"
      } else {
        "所有步骤都已结束。"
      }
      body + current_note + tail
    }
  }
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn status_notice(
  _self,
  notice,
) {
  match notice {
    @ports.StatusNotice::TaskNotFound(task_id~) =>
      "没有找到任务 " + task_id + "，不要猜测任务状态。"
    @ports.StatusNotice::GoalNotFound(goal_id~) =>
      "没有找到目标 " + goal_id + "，不要猜测目标状态。"
    @ports.StatusNotice::TaskList(count~) =>
      "已返回最近 " + count.to_string() + " 项任务。"
    @ports.StatusNotice::NoTasks => "当前会话还没有创建过任务。"
  }
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn cancel_notice(
  _self,
  notice,
) {
  match notice {
    @ports.CancelNotice::NothingToCancelAll =>
      "没有正在执行、排队中或规划中的目标可以取消。"
    @ports.CancelNotice::AllCancelled(tasks~, goals~, force~) => {
      let verb = if force {
        "已强制取消（立即封存，未等待收尾）"
      } else {
        "已取消"
      }
      let tail = if force {
        "（已取消，可能留下部分产物，残留未知）"
      } else {
        ""
      }
      if goals == 0 {
        verb + " " + tasks.to_string() + " 项任务。" + tail
      } else {
        verb +
        " " +
        tasks.to_string() +
        " 项任务、" +
        goals.to_string() +
        " 个目标。" +
        tail
      }
    }
    @ports.CancelNotice::PlanningGoalCancelled(goal_id~) =>
      "目标 " + goal_id + " 已取消，不再规划。"
    @ports.CancelNotice::TaskNotFound(task_id~) =>
      "没有找到任务 " + task_id + "。"
    @ports.CancelNotice::NothingToCancel =>
      "没有正在执行或排队中的任务可以取消。"
    @ports.CancelNotice::TaskCancelled(task_id~, force~) =>
      if force {
        "任务 " +
        task_id +
        " 已强制取消（立即封存，未等待收尾；已取消，不是完成），可能留下部分产物，残留未知。"
      } else {
        "任务 " + task_id + " 已取消。"
      }
    @ports.CancelNotice::TaskAlreadyFinished(task_id~) =>
      "任务 " + task_id + " 已经结束，不需要取消。"
  }
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn cancellation_summary(
  _self,
  info,
) {
  let lines : Array[String] = []
  let forced = info.forced
  lines.push(
    if forced {
      "任务已强制取消（立即封存现场，不是完成）。未等待后端收尾，可能留下部分产物，残留未知。"
    } else {
      "任务已取消，不是完成。已请求后端停止，并保留取消瞬间已产生的进度。"
    },
  )
  if info.reason != "" {
    lines.push("取消原因：" + session_truncate(info.reason, 120))
  }
  if info.has_plan && !info.steps.is_empty() {
    let done : Array[String] = []
    let open : Array[String] = []
    let stopped : Array[String] = []
    let mut current = ""
    for step in info.steps {
      let label = "第 " +
        step.index.to_string() +
        " 步 [" +
        step.step_id +
        "]"
      if step.status == "completed" {
        done.push(label + " 已完成")
      } else if session_step_is_open(step.status) {
        open.push(label + " " + session_step_label(step.status))
        if current == "" {
          current = label + " " + session_step_label(step.status)
        }
      } else {
        stopped.push(label + " " + session_step_label(step.status))
      }
      if info.plan_step_id == step.step_id {
        current = label + " " + session_step_label(step.status)
      }
    }
    lines.push(
      "已完成 " +
      done.length().to_string() +
      " 步" +
      (if done.is_empty() { "。" } else { "：" + done.join("、") + "。" }),
    )
    lines.push(
      "剩余 " +
      open.length().to_string() +
      " 步" +
      (if open.is_empty() { "。" } else { "：" + open.join("、") + "。" }),
    )
    if !stopped.is_empty() {
      lines.push("已中断：" + stopped.join("、") + "。")
    }
    if current != "" {
      lines.push("当前步骤：" + current + "。")
    }
  } else if info.has_plan {
    lines.push("尚未拆步：已完成 0 步，剩余 0 步。")
  } else {
    lines.push("单任务无计划：已完成 0 步，剩余 0 步。")
  }
  lines.push(
    "当前工具/动作：" +
    (if info.step == "" { "无" } else { session_truncate(info.step, 80) }) +
    "。",
  )
  lines.push(
    "已有部分结果：" +
    (if info.scene_text == "" {
      "无"
    } else {
      session_truncate(info.scene_text, 300)
    }) +
    "。",
  )
  if forced {
    lines.push(
      "强制取消后新产生的结果不写入；如需产物请检查工作目录。",
    )
  } else {
    lines.push(
      "取消后新产生的进展不写入；现场随会话结束清理。",
    )
  }
  lines.join("\n")
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn goal_cancel_summary(
  _self,
  info,
) {
  "目标 " +
  info.goal_id +
  " 已取消，不是完成；共 " +
  info.step_count.to_string() +
  " 步，已完成 " +
  info.completed.to_string() +
  " 步，剩余 " +
  info.remaining.to_string() +
  " 步。" +
  (if info.step_count == 0 { "尚未拆步。" } else { "" })
}

///|
impl @ports.ApplicationProfile for SessionProfile with fn goal_unstarted_text(
  _self,
  goal_id,
) {
  "目标 " + goal_id + " 无法开始执行：没有可用的执行名额。"
}

///|
/// A scripted provider used by gateway integration tests.
///
/// It records what the gateway sent upstream and replays a fixed event
/// sequence downstream, so the tests exercise the real WebSocket path without
/// touching the network.
struct FakeProvider {
  sent_audio : Array[String]
  sent_text : Array[String]
  background_results : Array[String]
  /// Context notes injected without starting a response, e.g. plan readiness.
  injected_context : Array[String]
  mut interrupted : Bool
  tool_results : Array[(String, String, Bool)]
  mut tools : Json?
  /// Overrides passed by the gateway at session start.
  mut model : String
  mut voice : String
  /// Segmented-pipeline overrides passed by the gateway at session start.
  mut asr_model : String
  mut tts_model : String
  mut tts_voice : String
  /// The pipeline the gateway selected for this session.
  mut pipeline : String
  /// The system prompt the gateway handed over for this session. The
  /// application layer owns the wording, so the gateway only picks between a
  /// tool-capable prompt and a voice-only one.
  mut instructions : String
  events : @aqueue.Queue[@ports.RealtimeEvent?]
}

///|
fn FakeProvider::new() -> FakeProvider {
  {
    sent_audio: [],
    sent_text: [],
    background_results: [],
    injected_context: [],
    interrupted: false,
    tool_results: [],
    tools: None,
    model: "",
    voice: "",
    asr_model: "",
    tts_model: "",
    tts_voice: "",
    pipeline: "",
    instructions: "",
    events: @aqueue.Queue(kind=Blocking(16)),
  }
}

///|
async fn FakeProvider::push(
  self : FakeProvider,
  event : @protocol.ServerEvent,
) -> Unit {
  self.events.put(Some(@ports.RealtimeEvent::Forward(event~)))
}

///|
async fn FakeProvider::push_tool_call(
  self : FakeProvider,
  call_id : String,
  name : String,
  arguments : String,
) -> Unit {
  self.events.put(
    Some(@ports.RealtimeEvent::ToolCall(call_id~, name~, arguments~)),
  )
}

///|
async fn FakeProvider::finish(self : FakeProvider) -> Unit {
  self.events.put(None)
}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn send_audio(self, data) {
  self.sent_audio.push(data)
}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn send_text(self, text) {
  self.sent_text.push(text)
}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn interrupt(self) {
  self.interrupted = true
}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn close(_self) {

}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn next_event(self) {
  self.events.get()
}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn send_tool_result(
  self,
  call_id,
  output,
  continue_turn,
) {
  self.tool_results.push((call_id, output, continue_turn))
}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn send_background_result(
  self,
  text,
) {
  self.background_results.push(text)
}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn inject_context(
  self,
  text,
) {
  self.injected_context.push(text)
}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn input_sample_rate(
  _self,
) {
  16000
}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn output_sample_rate(
  _self,
) {
  24000
}

///|
pub impl @ports.RealtimeProvider for FakeProvider with fn capability(_self) {
  // The double stands in for a realtime voice model: it streams both ways,
  // takes tool calls, and can be interrupted. It has no upstream preset.
  {
    direction: @ports.Direction::Duplex,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: true,
    interruptible: true,
    input_format: Some(
      @ports.MediaFormat::Audio({
        sample_rate: 16000,
        channels: 1,
        encoding: "pcm16",
        chunk_duration_ms: None,
      }),
    ),
    output_format: Some(
      @ports.MediaFormat::Audio({
        sample_rate: 24000,
        channels: 1,
        encoding: "pcm16",
        chunk_duration_ms: None,
      }),
    ),
    interim_results: true,
    vad_owner: @ports.VadOwner::Server,
    vad_preset: None,
    timestamps: @ports.TimestampGranularity::NoTimestamps,
    cumulative_replace: false,
    supports_subtitles: true,
    output_shape: @ports.OutputShape::FreeText,
    supports_annotations: false,
    renderable: false,
  }
}

///|
fn fake_factory(provider : FakeProvider) -> @gateway.ProviderFactory {
  fn(_session_id, tools, selection, instructions, pipeline) {
    provider.tools = tools
    provider.model = selection.realtime_model
    provider.voice = selection.realtime_voice
    provider.asr_model = selection.asr_model
    provider.tts_model = selection.tts_model
    provider.tts_voice = selection.tts_voice
    provider.instructions = instructions
    provider.pipeline = pipeline
    Ok(provider as &@ports.RealtimeProvider)
  }
}

///|
/// A scripted backend that answers every task with a fixed string.
///
/// Each task gets its own event queue, mirroring the real adapters. When
/// `permission_asks` is non-zero each submission first asks that many times
/// and blocks until the gateway answers, which is what a real ACP agent does.
/// When `hold` is true, a submission waits on its per-task gate before
/// producing the answer, so tests can park one task and start another. When
/// `delta_burst` is positive, the submission pushes that many text deltas
/// before holding, so tests can observe coalescing.
struct FakeBackend {
  submitted : Array[String]
  queues : Map[String, @aqueue.Queue[@ports.BackendEvent?]]
  permissions : Array[(String, @ports.PermissionDecision)]
  answers : Map[String, @aqueue.Queue[@ports.PermissionDecision]]
  mut permission_asks : Int32
  mut permission_seq : Int32
  mut warmed : Bool
  /// When true, `submit` waits on the task's gate before producing the answer.
  mut hold : Bool
  /// When true, every submission ends in `Failed` instead of `Completed`.
  mut fail : Bool
  /// Specific task ids that fail while the rest complete, for mixed outcomes.
  fail_ids : Array[String]
  gates : Map[String, @aqueue.Queue[Unit]]
  mut delta_burst : Int32
  cancelled : Array[String]
  /// Set by `BackendPort::close`; the cancel tests check it stays false.
  closed : Ref[Bool]
}

///|
fn FakeBackend::new() -> FakeBackend {
  {
    submitted: [],
    queues: Map([]),
    permissions: [],
    answers: Map([]),
    permission_asks: 0,
    permission_seq: 0,
    warmed: false,
    hold: false,
    fail: false,
    fail_ids: [],
    gates: Map([]),
    delta_burst: 0,
    cancelled: [],
    closed: Ref(false),
  }
}

///|
fn FakeBackend::with_permission(permission_asks : Int32) -> FakeBackend {
  let backend = FakeBackend::new()
  backend.permission_asks = permission_asks
  backend
}

///|
fn FakeBackend::queue(
  self : FakeBackend,
  task_id : String,
) -> @aqueue.Queue[@ports.BackendEvent?] {
  match self.queues.get(task_id) {
    Some(queue) => queue
    None => {
      let queue = @aqueue.Queue(kind=Blocking(16))
      self.queues.set(task_id, queue)
      queue
    }
  }
}

///|
fn FakeBackend::gate(
  self : FakeBackend,
  task_id : String,
) -> @aqueue.Queue[Unit] {
  match self.gates.get(task_id) {
    Some(gate) => gate
    None => {
      let gate = @aqueue.Queue(kind=Blocking(1))
      self.gates.set(task_id, gate)
      gate
    }
  }
}

///|
pub impl @ports.BackendPort for FakeBackend with fn warmup(self) {
  self.warmed = true
}

///|
pub impl @ports.BackendPort for FakeBackend with fn run(_self) {

}

///|
pub impl @ports.BackendPort for FakeBackend with fn submit(
  self,
  task_id,
  instruction,
) {
  self.submitted.push(instruction)
  let queue = self.queue(task_id)
  let mut ask = 0
  while ask < self.permission_asks {
    ask = ask + 1
    self.permission_seq = self.permission_seq + 1
    let request_id = "p-" + self.permission_seq.to_string()
    let answer_slot : @aqueue.Queue[@ports.PermissionDecision] = @aqueue.Queue(
      kind=Blocking(1),
    )
    self.answers.set(request_id, answer_slot)
    queue.put(
      Some(
        @ports.BackendEvent::PermissionRequest(
          task_id~,
          request_id~,
          operation="execute",
          description="run `moon test`",
        ),
      ),
    )
    let decision = answer_slot.get()
    if !decision.allows() {
      queue.put(
        Some(
          @ports.BackendEvent::Failed(
            task_id~,
            code=@protocol.ErrorCode::InvalidEvent,
            message="permission denied",
            retryable=false,
          ),
        ),
      )
      return
    }
  }
  if self.delta_burst > 0 {
    let mut burst = 0
    while burst < self.delta_burst {
      burst = burst + 1
      queue.put(
        Some(
          @ports.BackendEvent::TextDelta(
            task_id~,
            text="第" + burst.to_string() + "条",
          ),
        ),
      )
    }
  }
  let answer = "agent answer: " + instruction
  if self.hold {
    self.gate(task_id).get()
  }
  if self.fail || self.fail_ids.contains(task_id) {
    queue.put(
      Some(
        @ports.BackendEvent::Failed(
          task_id~,
          code=@protocol.ErrorCode::InternalError,
          message="agent failed: " + instruction,
          retryable=false,
        ),
      ),
    )
    return
  }
  queue.put(Some(@ports.BackendEvent::TextDelta(task_id~, text="agent ")))
  queue.put(Some(@ports.BackendEvent::TextDelta(task_id~, text="answer")))
  queue.put(Some(@ports.BackendEvent::TextDone(task_id~, text=answer)))
  queue.put(Some(@ports.BackendEvent::Completed(task_id~)))
}

///|
pub impl @ports.BackendPort for FakeBackend with fn cancel(self, task_id) {
  self.cancelled.push(task_id)
  // A held task is waiting on its gate. Releasing it lets the submission
  // finish so the gateway can observe the cancellation instead of hanging
  // the test.
  if self.hold {
    let gate = self.gate(task_id)
    let _ = gate.try_put(()) catch { _ => false }
  }
}

///|
pub impl @ports.BackendPort for FakeBackend with fn respond_tool(
  _self,
  _call_id,
  _output,
) {

}

///|
pub impl @ports.BackendPort for FakeBackend with fn respond_permission(
  self,
  request_id,
  decision,
) {
  self.permissions.push((request_id, decision))
  match self.answers.get(request_id) {
    Some(slot) => slot.put(decision)
    None => ()
  }
}

///|
pub impl @ports.BackendPort for FakeBackend with fn next_event(self, task_id) {
  self.queue(task_id).get()
}

///|
pub impl @ports.BackendPort for FakeBackend with fn close(self) {
  self.closed.val = true
}

///|
fn fake_backend_factory(backend : FakeBackend) -> @gateway.BackendFactory {
  fn(_session_id, _backend_id, _workspace, _agent, _model) {
    Ok(backend as &@ports.BackendPort)
  }
}

///|
/// A planner double for submit and replan tests: records stalled goals and
/// replays a queue of revised plans. The gateway receives it through the same
/// `Planner` type `cmd/` uses, so no test depends on a concrete planner import.
struct TestPlanner {
  replans : Array[String]
  /// The plan handed to each `replan` call, so tests can assert what the
  /// gateway projected for the stalled goal.
  stalled_plans : Array[@ports.Plan]
  replies : Array[@ports.Plan?]
  mut reply_index : Int32
  /// Goals handed to `plan`, and one reply per call.
  plans : Array[@ports.Goal]
  plan_replies : Array[Result[@ports.Plan, String]]
  mut plan_index : Int32
}

///|
fn TestPlanner::new() -> TestPlanner {
  {
    replans: [],
    stalled_plans: [],
    replies: [],
    reply_index: 0,
    plans: [],
    plan_replies: [],
    plan_index: 0,
  }
}

///|
pub impl @ports.PlannerPort for TestPlanner with fn plan(self, goal) {
  self.plans.push(goal)
  let index = self.plan_index
  self.plan_index = index + 1
  if index < self.plan_replies.length() {
    self.plan_replies[index]
  } else {
    Err("no plan configured")
  }
}

///|
pub impl @ports.PlannerPort for TestPlanner with fn replan(
  self,
  goal,
  plan,
  _statuses,
) {
  self.replans.push(goal.goal_id)
  self.stalled_plans.push(plan)
  let index = self.reply_index
  self.reply_index = index + 1
  if index < self.replies.length() {
    Ok(self.replies[index])
  } else {
    Ok(None)
  }
}

///|
fn test_planner(recorder : TestPlanner) -> @gateway.Planner {
  @gateway.Planner::new(
    replan=async fn(goal, plan, statuses) {
      @ports.PlannerPort::replan(recorder, goal, plan, statuses)
    },
    normalize=fn(plan) { Ok(plan) },
  )
}

///|
/// A planner double that also supplies a background `plan` source, used by
/// `delegate_goal` tests. `normalize` stays off so `submit_plan` is not
/// registered, matching the default deployment.
fn test_planner_with_plan(recorder : TestPlanner) -> @gateway.Planner {
  @gateway.Planner::new(
    replan=async fn(goal, plan, statuses) {
      @ports.PlannerPort::replan(recorder, goal, plan, statuses)
    },
    plan=async fn(goal) { @ports.PlannerPort::plan(recorder, goal) },
  )
}

///|
/// The catalog used by tests: both ids exist, `acp` needs a workspace.
fn test_backends(default_id : String) -> @gateway.BackendCatalog {
  @gateway.BackendCatalog::new(default_id, [
    { id: "acp", label: "ACP", requires_workspace: true, },
    { id: "none", label: "none", requires_workspace: false, },
  ])
}

///|
async fn read_event(ws : @websocket.Conn) -> @protocol.ServerEvent? {
  let raw = try
    @async.with_timeout_opt(5000) <| () => { ws.recv().text.read_all() }
  catch {
    _ => return None
  }
  match raw {
    None => None
    Some(text) => @protocol.decode_server_event(text) catch { _ => None }
  }
}

///|
async fn send_client(
  ws : @websocket.Conn,
  event : @protocol.ClientEvent,
) -> Unit {
  ws.send_text(@protocol.encode_client_event_string(event))
}

///|
async fn hello(ws : @websocket.Conn) -> Unit {
  send_client(
    ws,
    @protocol.ClientEvent::Hello(
      request_id="c-1",
      protocol_version=@protocol.protocol_version,
      capabilities=[
        @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_text_in,
        @protocol.capability_interrupt,
      ],
      backend="",
      workspace="",
      agent="",
      realtime_model=None,
      realtime_voice=None,
      acp_model=None,
      voice_pipeline=None,
      asr_model=None,
      tts_model=None,
      tts_voice=None,
    ),
  )
}

///|
/// Handshake as a client that also understands permission prompts.
async fn hello_with_permission(ws : @websocket.Conn) -> Unit {
  send_client(
    ws,
    @protocol.ClientEvent::Hello(
      request_id="c-1",
      protocol_version=@protocol.protocol_version,
      capabilities=[
        @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_text_in,
        @protocol.capability_interrupt, @protocol.capability_task, @protocol.capability_permission,
      ],
      backend="",
      workspace="",
      agent="",
      realtime_model=None,
      realtime_voice=None,
      acp_model=None,
      voice_pipeline=None,
      asr_model=None,
      tts_model=None,
      tts_voice=None,
    ),
  )
}

///|
/// Handshake as a client that negotiated the task graph, so it may receive the
/// `blocked` pre-queue status and its `blockedBy` list.
async fn hello_with_task_graph(ws : @websocket.Conn) -> Unit {
  send_client(
    ws,
    @protocol.ClientEvent::Hello(
      request_id="c-1",
      protocol_version=@protocol.protocol_version,
      capabilities=[
        @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_text_in,
        @protocol.capability_interrupt, @protocol.capability_task, @protocol.capability_task_graph,
        @protocol.capability_permission,
      ],
      backend="",
      workspace="",
      agent="",
      realtime_model=None,
      realtime_voice=None,
      acp_model=None,
      voice_pipeline=None,
      asr_model=None,
      tts_model=None,
      tts_voice=None,
    ),
  )
}

///|
/// Handshake as a client that negotiated the goal outline. It deliberately
/// does not declare `realtime.task-graph`: `realtime.plan-graph` carries the
/// outline's dependency semantics on its own.
async fn hello_with_plan_graph(ws : @websocket.Conn) -> Unit {
  send_client(
    ws,
    @protocol.ClientEvent::Hello(
      request_id="c-1",
      protocol_version=@protocol.protocol_version,
      capabilities=[
        @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_text_in,
        @protocol.capability_interrupt, @protocol.capability_task, @protocol.capability_plan_graph,
        @protocol.capability_permission,
      ],
      backend="",
      workspace="",
      agent="",
      realtime_model=None,
      realtime_voice=None,
      acp_model=None,
      voice_pipeline=None,
      asr_model=None,
      tts_model=None,
      tts_voice=None,
    ),
  )
}

///|
/// Read one event with a short bound, so a drain test does not wait the full
/// five seconds of `read_event` at the end of the stream.
async fn read_event_within(
  ws : @websocket.Conn,
  timeout_ms : Int32,
) -> @protocol.ServerEvent? {
  let raw = try
    @async.with_timeout_opt(timeout_ms) <| () => { ws.recv().text.read_all() }
  catch {
    _ => return None
  }
  match raw {
    None => None
    Some(text) => @protocol.decode_server_event(text) catch { _ => None }
  }
}

///|
/// Fetch `url` and decode the body as UTF-8, returning the response status
/// alongside the text. `@http.get_text` is gone; the current client exposes
/// `get` plus `MessageBody::text`.
async fn get_text(
  url : String,
  headers~ : Map[@http.CaseInsensitiveString, String] = Map([]),
) -> (@http.ResponseHeader, String) {
  let (response, body) = @http.get(url, headers~)
  let text = body.text() catch { _ => fail("response body is not valid UTF-8") }
  (response, text)
}

///|
/// Start a gateway on an ephemeral port and run `body` against a connected
/// client. The server is cancelled when `body` returns.
async fn with_gateway(
  provider : FakeProvider,
  body : async (@websocket.Conn) -> Unit,
) -> Unit {
  with_gateway_backend(provider, None, body)
}

///|
/// Like `with_gateway`, but with an optional agent backend so `delegate_task`
/// is registered. Tests may shorten the progress flush, cap the runner pool,
/// or shorten the progress announcement interval.
async fn with_gateway_backend(
  provider : FakeProvider,
  backend : FakeBackend?,
  body : async (@websocket.Conn) -> Unit,
  progress_flush_ms? : Int32,
  max_running_tasks? : Int32,
  max_tasks_per_session? : Int32,
  progress_announce_ms? : Int32,
  plan_timeout_ms? : Int32,
  planner? : @gateway.Planner,
) -> Unit {
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port
  let planner = match planner {
    Some(planner) => planner
    None => @gateway.Planner::single()
  }
  let flush = match progress_flush_ms {
    Some(value) => value
    None => @gateway.default_progress_flush_ms
  }
  let runners = match max_running_tasks {
    Some(value) => value
    None => @gateway.default_max_running_tasks
  }
  let tasks = match max_tasks_per_session {
    Some(value) => value
    None => @gateway.default_max_tasks_per_session
  }
  let announce = match progress_announce_ms {
    Some(value) => value
    None => @gateway.default_progress_announce_ms
  }
  let plan_timeout = match plan_timeout_ms {
    Some(value) => value
    None => 20000
  }
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      let profile = SessionProfile::new()
      match backend {
        Some(backend) =>
          @gateway.serve(
            server,
            fake_factory(provider),
            profile as &@ports.ApplicationProfile,
            open_backend=fake_backend_factory(backend),
            backends=test_backends("acp"),
            progress_flush_ms=flush,
            max_running_tasks=runners,
            max_tasks_per_session=tasks,
            progress_announce_ms=announce,
            plan_timeout_ms=plan_timeout,
            planner~,
          )
        None =>
          @gateway.serve(
            server,
            fake_factory(provider),
            profile as &@ports.ApplicationProfile,
            backends=test_backends("acp"),
            progress_flush_ms=flush,
            max_running_tasks=runners,
            max_tasks_per_session=tasks,
            progress_announce_ms=announce,
            plan_timeout_ms=plan_timeout,
            planner~,
          )
      }
    }
    @async.sleep(50)
    let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
    defer ws.close()
    body(ws)
  }
}

///|
async test "handshake returns ready with negotiated capabilities" {
  // Old-style hello: none of the three model fields and no
  // `realtime.model-select` capability. This is the compatibility lock for
  // clients that predate v0.7.0.
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello(ws)
    match read_event(ws) {
      Some(
        @protocol.ServerEvent::Ready(
          request_id~,
          session_id~,
          capabilities~,
          ..
        ),
      ) => {
        assert_eq(request_id, "c-1")
        assert_true(session_id.length() > 0)
        assert_eq(capabilities, [
          @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_text_in,
          @protocol.capability_interrupt,
        ])
      }
      _ => panic()
    }
  })
}

///|
async test "business events before hello are rejected" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    send_client(ws, @protocol.ClientEvent::Interrupt)
    match read_event(ws) {
      Some(@protocol.ServerEvent::Error(code~, ..)) =>
        assert_eq(code, @protocol.ErrorCode::HandshakeRequired)
      _ => panic()
    }
  })
}

///|
async test "unsupported major version is rejected" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    send_client(
      ws,
      @protocol.ClientEvent::Hello(
        request_id="c-1",
        protocol_version="1.0.0",
        capabilities=[],
        backend="",
        workspace="",
        agent="",
        realtime_model=None,
        realtime_voice=None,
        acp_model=None,
        voice_pipeline=None,
        asr_model=None,
        tts_model=None,
        tts_voice=None,
      ),
    )
    match read_event(ws) {
      Some(@protocol.ServerEvent::Error(code~, ..)) =>
        assert_eq(code, @protocol.ErrorCode::UnsupportedVersion)
      _ => panic()
    }
  })
}

///|
async test "text input reaches the provider" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    send_client(ws, @protocol.ClientEvent::Text(text="你好"))
    @async.sleep(100)
    assert_eq(provider.sent_text, ["你好"])
  })
}

///|
async test "audio with the wrong format is rejected" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    send_client(
      ws,
      @protocol.ClientEvent::AudioAppend(
        data="AAEC",
        format="pcm16",
        sample_rate=48000,
        channels=1,
      ),
    )
    match read_event(ws) {
      Some(@protocol.ServerEvent::Error(code~, message~, ..)) => {
        assert_eq(code, @protocol.ErrorCode::AudioFormatUnsupported)
        assert_true(message.contains("16000"))
      }
      _ => panic()
    }
    assert_eq(provider.sent_audio, [])
  })
}

///|
async test "audio with the right format reaches the provider" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    send_client(
      ws,
      @protocol.ClientEvent::AudioAppend(
        data="AAEC",
        format="pcm16",
        sample_rate=16000,
        channels=1,
      ),
    )
    @async.sleep(100)
    assert_eq(provider.sent_audio, ["AAEC"])
  })
}

///|
async test "interrupt reaches the provider" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    send_client(ws, @protocol.ClientEvent::Interrupt)
    @async.sleep(100)
    assert_true(provider.interrupted)
  })
}

///|
async test "unknown client events are ignored" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    ws.send_text("{\"type\":\"future.event\"}")
    // The connection must stay usable: a following text turn still arrives.
    send_client(ws, @protocol.ClientEvent::Text(text="still here"))
    @async.sleep(100)
    assert_eq(provider.sent_text, ["still here"])
  })
}

///|
async test "provider events are forwarded to the client" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push(
      @protocol.ServerEvent::AudioDelta(
        session_id="s-1",
        data="AAEC",
        format="pcm16",
        sample_rate=24000,
        channels=1,
      ),
    )
    match read_event(ws) {
      Some(@protocol.ServerEvent::AudioDelta(data~, sample_rate~, ..)) => {
        assert_eq(data, "AAEC")
        assert_eq(sample_rate, 24000)
      }
      _ => panic()
    }
  })
}

///|
async test "provider close reports a retryable error, then closes" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.finish()
    match read_event(ws) {
      Some(@protocol.ServerEvent::Error(code~, retryable~, ..)) => {
        assert_eq(code, @protocol.ErrorCode::ProviderUnavailable)
        assert_true(retryable)
      }
      _ => panic()
    }
    // After the error the gateway closes the socket.
    assert_eq(read_event(ws), None)
  })
}

///|
async test "interrupt confirms with playback.clear and stops audio" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    for _ in 0..<5 {
      provider.push(
        @protocol.ServerEvent::AudioDelta(
          session_id="s-1",
          data="AAEC",
          format="pcm16",
          sample_rate=24000,
          channels=1,
        ),
      )
    }
    send_client(ws, @protocol.ClientEvent::Interrupt)
    // Audio may still arrive for the chunks already in flight; the gateway
    // must send playback.clear and then stop forwarding that response.
    let mut cleared = false
    for _ in 0..<12 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::PlaybackClear(reason~, ..)) => {
          assert_eq(reason, "client_interrupt")
          cleared = true
          break
        }
        Some(_) => ()
        None => break
      }
    }
    assert_true(cleared)
    assert_true(provider.interrupted)
    // Nothing queued for the cancelled response may follow the clear.
    for _ in 0..<5 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::AudioDelta(..)) =>
          fail("audio delta arrived after playback.clear")
        Some(_) => ()
        None => break
      }
    }
  })
}

///|
async test "client close is not reported as a provider error" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    send_client(ws, @protocol.ClientEvent::Close)
    // The session ends without an error event; the socket simply closes.
    match read_event(ws) {
      Some(@protocol.ServerEvent::Error(..)) =>
        fail("client close must not produce an error event")
      _ => ()
    }
  })
}

///|
test "delegate_task arguments are well-formed" {
  let parameters = @gateway.tool_parameters(@ports.TaskTool::DelegateTask)
  let parsed = @json.parse(parameters.stringify())
  let root = match parsed {
    Json::Object(root) => root
    _ => panic()
  }
  assert_eq(
    root.get("required"),
    Some(Json::array([Json::string("instruction")])),
  )
  let properties = match root.get("properties") {
    Some(Json::Object(properties)) => properties
    _ => panic()
  }
  // Dependency declarations are additive: standalone delegation stays valid.
  assert_true(properties.contains("goal_id"))
  assert_true(properties.contains("depends_on"))
}

///|
test "submit_plan arguments are well-formed" {
  let parameters = @gateway.tool_parameters(@ports.TaskTool::SubmitPlan)
  let parsed = @json.parse(parameters.stringify())
  let root = match parsed {
    Json::Object(root) => root
    _ => panic()
  }
  assert_eq(
    root.get("required"),
    Some(Json::array([Json::string("instruction"), Json::string("steps")])),
  )
  assert_eq(root.get("additionalProperties"), Some(Json::boolean(false)))
  let properties = match root.get("properties") {
    Some(Json::Object(properties)) => properties
    _ => panic()
  }
  let steps = match properties.get("steps") {
    Some(Json::Object(steps)) => steps
    _ => panic()
  }
  let step = match steps.get("items") {
    Some(Json::Object(step)) => step
    _ => panic()
  }
  assert_eq(step.get("additionalProperties"), Some(Json::boolean(false)))
  let step_properties = match step.get("properties") {
    Some(Json::Object(step_properties)) => step_properties
    _ => panic()
  }
  assert_true(step_properties.contains("step_id"))
  assert_true(step_properties.contains("instruction"))
  assert_true(step_properties.contains("depends_on"))
}

///|
/// The name and the description come from the application layer; the argument
/// schema comes from the framework. The two are joined into one tool.
test "a tool carries the application name and the framework schema" {
  let spec : @ports.ToolSpec = {
    tool: @ports.TaskTool::DelegateGoal,
    name: "hand_it_over",
    description: "Hand the goal to the background agent.",
    advertised: true,
  }
  let parsed = @json.parse(@gateway.tool_json(spec).stringify())
  let function = match parsed {
    Json::Object(root) =>
      match root.get("function") {
        Some(Json::Object(function)) => function
        _ => panic()
      }
    _ => panic()
  }
  assert_eq(function.get("name"), Some(Json::string("hand_it_over")))
  assert_eq(
    function.get("description"),
    Some(Json::string("Hand the goal to the background agent.")),
  )
  let parameters = match function.get("parameters") {
    Some(Json::Object(parameters)) => parameters
    _ => panic()
  }
  assert_eq(
    parameters.get("required"),
    Some(Json::array([Json::string("instruction")])),
  )
}

///|
/// Two independent roots and one join are accepted in one call. The join must
/// not reach the backend before both roots completed.
async test "submit_plan accepts two branches and a join atomically" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = test_planner(TestPlanner::new())
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "plan-1", "submit_plan", "{\"instruction\":\"改登录和支付\",\"steps\":[{\"step_id\":\"api\",\"instruction\":\"改接口\"},{\"step_id\":\"page\",\"instruction\":\"改页面\"},{\"step_id\":\"test\",\"instruction\":\"跑回归\",\"depends_on\":[\"api\",\"page\"]}]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 1)
    let output = provider.tool_results[0].1
    assert_true(output.contains("\"status\":\"accepted\""))
    assert_true(output.contains("\"step_id\":\"api\""))
    assert_true(output.contains("\"task_id\":\"t-1\""))
    assert_true(output.contains("\"step_id\":\"page\""))
    assert_true(output.contains("\"task_id\":\"t-2\""))
    assert_true(output.contains("\"step_id\":\"test\""))
    assert_true(output.contains("\"task_id\":\"t-3\""))
    // Both roots must reach the backend; the join only after both complete.
    for _ in 0..<60 {
      if backend.submitted.length() >= 3 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(backend.submitted.length(), 3)
    let first = backend.submitted[0]
    let second = backend.submitted[1]
    let joined = backend.submitted[2]
    assert_true(
      (first.contains("改接口") && second.contains("改页面")) ||
      (first.contains("改页面") && second.contains("改接口")),
    )
    assert_true(joined.contains("跑回归"))
    assert_true(joined.contains("改接口"))
    assert_true(joined.contains("改页面"))
    assert_true(joined.contains("task:t-1"))
    assert_true(joined.contains("task:t-2"))
  })
}

///|
/// A plan accepted through `submit_plan` gets the same `plan` note as a
/// background plan, without starting a spoken response, and the note's numbered
/// steps are readable back through `get_agent_task_status`.
async test "a submitted plan is injected once and readable through status" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  let planner = test_planner(TestPlanner::new())
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "plan-1", "submit_plan", "{\"instruction\":\"改登录\",\"steps\":[{\"step_id\":\"s1\",\"instruction\":\"改接口\"},{\"step_id\":\"s2\",\"instruction\":\"改页面\",\"depends_on\":[\"s1\"]}]}",
    )
    for _ in 0..<60 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 1)
    for _ in 0..<60 {
      if provider.injected_context.length() >= 1 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.injected_context.length(), 1)
    let note = provider.injected_context[0]
    assert_true(note.contains("第 1 步"))
    assert_true(note.contains("[s1]"))
    assert_true(note.contains("改接口"))
    // The plan path only creates a conversation item; it never asks for a
    // spoken response.
    assert_eq(provider.background_results.length(), 0)
    provider.push_tool_call(
      "status-1", "get_agent_task_status", "{\"goal_id\":\"plan-1\"}",
    )
    for _ in 0..<60 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 2)
    let status = provider.tool_results[1].1
    assert_true(status.contains("\"stepId\":\"s1\""))
    assert_true(status.contains("第 1 步"))
  })
}

///|
/// A rejected graph leaves no task record, emits no task.updated, and does not
/// consume a task sequence number: the next delegation is still `t-1`.
async test "an illegal plan does not consume a task id" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = test_planner(TestPlanner::new())
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "plan-1", "submit_plan", "{\"instruction\":\"坏图\",\"steps\":[{\"step_id\":\"a\",\"instruction\":\"A\"},{\"step_id\":\"a\",\"instruction\":\"B\"}]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[0].1.contains("duplicate step id"))
    // Nothing was accepted or queued.
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"首任务\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[1].1.contains("t-1"))
    @async.sleep(120)
    assert_eq(backend.submitted, ["首任务"])
    match provider.tools {
      Some(Json::Array(items)) =>
        // The model planner registers submit_plan beside the base tools.
        assert_eq(items.length(), 4)
      _ => fail("the provider did not receive the planner tool list")
    }
  })
}

///|
/// A failed goal is reported to the planner exactly once. The first version
/// returns None, so the goal still ends failed and downstream stays cancelled.
async test "a failed goal asks the planner to replan once" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.fail = true
  backend.hold = true
  let recorder = TestPlanner::new()
  let planner = test_planner(recorder)
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第一步\",\"goal_id\":\"g-1\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-1\"]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[1].1.contains("accepted"))
    // Release the held prerequisite so it fails and cancels its downstream.
    backend.gate("t-1").put(())
    for _ in 0..<80 {
      if backend.submitted.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    // t-2 is cancelled by the cascade and never reaches the backend.
    assert_eq(backend.submitted, ["第一步"])
    for _ in 0..<80 {
      if recorder.replans.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(recorder.replans, ["g-1"])
    @async.sleep(120)
    // One stall report, not one per terminal task.
    assert_eq(recorder.replans, ["g-1"])
  })
}

///|
/// Two `delegate_task` calls in one goal must project into one plan for a
/// replanner; the plan is a view over every task, not a revision of the last
/// delegation.
async test "two delegations in one goal are replanned as one plan" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.fail = true
  backend.hold = true
  let recorder = TestPlanner::new()
  let planner = test_planner(recorder)
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第一步\",\"goal_id\":\"g-1\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-1\"]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[1].1.contains("accepted"))
    backend.gate("t-1").put(())
    for _ in 0..<80 {
      if recorder.replans.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(recorder.replans, ["g-1"])
    assert_eq(recorder.stalled_plans.length(), 1)
    let plan = recorder.stalled_plans[0]
    assert_eq(plan.revision, 0)
    assert_eq(plan.steps.length(), 2)
    assert_eq(plan.steps[0].step_id, "t-1")
    assert_eq(plan.steps[0].instruction, "第一步")
    assert_eq(plan.steps[1].step_id, "t-2")
    assert_eq(plan.steps[1].depends_on, ["t-1"])
  })
}

///|
/// A plan over the admission quota is rejected atomically and does not spend
/// the next task id.
async test "a plan over the quota does not consume a task id" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = test_planner(TestPlanner::new())
  with_gateway_backend(
    provider,
    Some(backend),
    planner~,
    async fn(ws) {
      hello_with_task_graph(ws)
      let _ = read_event(ws)
      provider.push_tool_call(
        "plan-1", "submit_plan", "{\"instruction\":\"大图\",\"steps\":[{\"step_id\":\"a\",\"instruction\":\"A\"},{\"step_id\":\"b\",\"instruction\":\"B\"},{\"step_id\":\"c\",\"instruction\":\"C\"}]}",
      )
      for _ in 0..<40 {
        if provider.tool_results.length() >= 1 {
          break
        }
        @async.sleep(20)
      }
      assert_true(provider.tool_results[0].1.contains("too many queued tasks"))
      provider.push_tool_call(
        "call-1", "delegate_task", "{\"instruction\":\"首任务\"}",
      )
      for _ in 0..<40 {
        if provider.tool_results.length() >= 2 {
          break
        }
        @async.sleep(20)
      }
      assert_true(provider.tool_results[1].1.contains("t-1"))
      @async.sleep(120)
      assert_eq(backend.submitted, ["首任务"])
    },
    max_tasks_per_session=2,
  )
}

///|
/// A goal the user cancelled is not offered to the planner: a replanner must
/// not resurrect work the user explicitly stopped.
async test "a user-cancelled goal is not reported as stalled" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  let recorder = TestPlanner::new()
  let planner = test_planner(recorder)
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"长任务\",\"goal_id\":\"g-1\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call(
      "call-2", "cancel_agent_task", "{\"task_id\":\"t-1\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[1].1.contains("\"status\":\"ok\""))
    @async.sleep(200)
    assert_eq(recorder.replans, [])
  })
}

///|
/// A revised plan accepted through the gateway keeps a completed step as a
/// dependency, skips re-registering it, and rejects a later revision whose new
/// step depends on a failed one.
async test "a replan revision reuses a completed step and rejects a failed dependency" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.fail_ids.push("t-2")
  let recorder = TestPlanner::new()
  recorder.replies.push(
    Some(@ports.Plan::{
      goal_id: "plan-1",
      revision: 2,
      steps: [
        {
          step_id: "done",
          instruction: "已完成步骤",
          depends_on: [],
          target: "",
        },
        {
          step_id: "retry",
          instruction: "重试补一步",
          depends_on: ["done"],
          target: "",
        },
      ],
    }),
  )
  recorder.replies.push(
    Some(@ports.Plan::{
      goal_id: "plan-1",
      revision: 3,
      steps: [
        {
          step_id: "done",
          instruction: "已完成步骤",
          depends_on: [],
          target: "",
        },
        {
          step_id: "bad",
          instruction: "坏步骤",
          depends_on: ["fail"],
          target: "",
        },
      ],
    }),
  )
  let planner = test_planner(recorder)
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "plan-1", "submit_plan", "{\"instruction\":\"混合目标\",\"steps\":[{\"step_id\":\"done\",\"instruction\":\"已完成步骤\"},{\"step_id\":\"fail\",\"instruction\":\"会失败\"},{\"step_id\":\"after\",\"instruction\":\"失败下游\",\"depends_on\":[\"fail\"]}]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[0].1.contains("accepted"))
    // The first revision adds only `retry` (t-4); `done` (t-1) is reused.
    for _ in 0..<80 {
      if backend.submitted.length() >= 3 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(backend.submitted.length(), 3)
    assert_true(backend.submitted[2].contains("重试补一步"))
    assert_true(backend.submitted[2].contains("task:t-1"))
    // Finishing the retry stalls the goal again; the second revision depends
    // on the failed step and must be rejected without registering t-5.
    for _ in 0..<80 {
      if recorder.replans.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(recorder.replans.length(), 2)
    @async.sleep(100)
    assert_false(backend.submitted.contains("坏步骤"))
    provider.push_tool_call(
      "status-1", "get_agent_task_status", "{\"task_id\":\"t-5\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[1].1.contains("not_found"))
  })
}

///|
/// The auto goal id of `submit_plan` uses its own prefix and skips an id a
/// model-chosen `delegate_task` goal already occupies.
async test "a submit_plan goal id does not collide with a delegate goal" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = test_planner(TestPlanner::new())
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"独立任务\",\"goal_id\":\"plan-2\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[0].1.contains("accepted"))
    provider.push_tool_call(
      "plan-2", "submit_plan", "{\"instruction\":\"整图目标\",\"steps\":[{\"step_id\":\"a\",\"instruction\":\"A\"}]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    let output = provider.tool_results[1].1
    assert_true(output.contains("\"status\":\"accepted\""))
    assert_true(output.contains("\"goal_id\":\"plan-3\""))
    assert_false(output.contains("\"goal_id\":\"plan-2\""))
  })
}

///|
/// An explicit plan is the single source of truth for its goal. A later
/// `delegate_task` that reuses the receipt's goal id is rejected and pointed at
/// `submit_plan`, so `current_plan` and the replan input cannot disagree.
async test "delegate_task cannot extend a goal with an explicit plan" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = test_planner(TestPlanner::new())
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "plan-1", "submit_plan", "{\"instruction\":\"整图\",\"steps\":[{\"step_id\":\"a\",\"instruction\":\"A\"}]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[0].1.contains("accepted"))
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"额外任务\",\"goal_id\":\"plan-1\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    let rejected = provider.tool_results[1].1
    assert_true(rejected.contains("\"status\":\"error\""))
    assert_true(rejected.contains("submit_plan"))
    // The rejected delegation left no second task behind.
    provider.push_tool_call(
      "status-1", "get_agent_task_status", "{\"task_id\":\"t-2\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 3 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[2].1.contains("not_found"))
  })
}

///|
async test "delegate_task runs the backend and answers the tool call" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"查一下明天杭州的天气\"}",
    )
    // Expect progress plus the final answer.
    let mut saw_running = false
    let mut completed_text = ""
    for _ in 0..<20 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(task_id~, status~, text~, ..)) => {
          assert_eq(task_id, "t-1")
          if status == "running" {
            saw_running = true
          }
          if status == "completed" {
            completed_text = text
            break
          }
          if status == "failed" {
            fail("delegated task failed")
          }
        }
        Some(_) => ()
        None => break
      }
    }
    assert_true(saw_running)
    assert_eq(completed_text, "agent answer: 查一下明天杭州的天气")
    // The tool call is answered immediately with an acceptance receipt; the
    // final answer arrives later as a background result.
    @async.sleep(120)
    assert_eq(backend.submitted, ["查一下明天杭州的天气"])
    assert_eq(provider.tool_results.length(), 1)
    let (call_id, output, continue_turn) = provider.tool_results[0]
    assert_true(continue_turn)
    assert_eq(call_id, "call-1")
    assert_true(output.contains("accepted"))
    assert_true(!output.contains("agent answer"))
    assert_eq(provider.background_results.length(), 1)
    assert_true(provider.background_results[0].contains("agent answer"))
  })
}

///|
async test "delegate_task rejects an unknown prerequisite" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-9\"]}",
    )
    let mut answered = false
    for _ in 0..<40 {
      if provider.tool_results.length() > 0 {
        answered = true
        break
      }
      @async.sleep(20)
    }
    assert_true(answered)
    let (_call_id, output, continue_turn) = provider.tool_results[0]
    assert_true(continue_turn)
    assert_true(output.contains("unknown prerequisite"))
    assert_eq(backend.submitted, [])
  })
}

///|
async test "a rejected dependency does not consume a task id" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-9\"]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[0].1.contains("unknown prerequisite"))
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"首任务\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[1].1.contains("t-1"))
    @async.sleep(120)
    assert_eq(backend.submitted, ["首任务"])
  })
}

///|
async test "a malformed depends_on does not consume a task id" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第一步\",\"depends_on\":\"t-1\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[0].1.contains("must be an array"))
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"首任务\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[1].1.contains("t-1"))
    @async.sleep(120)
    assert_eq(backend.submitted, ["首任务"])
  })
}

///|
async test "a dependent task waits for its prerequisite and receives its result" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第一步\",\"goal_id\":\"g-1\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-1\"]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    let (_call_id, output, _) = provider.tool_results[1]
    assert_true(output.contains("accepted"))
    assert_true(output.contains("t-2"))
    // The second task is blocked: it must not reach the backend while t-1 is
    // still running.
    @async.sleep(150)
    assert_eq(backend.submitted, ["第一步"])
    let mut saw_blocked = false
    for _ in 0..<20 {
      match read_event(ws) {
        Some(
          @protocol.ServerEvent::TaskUpdated(
            task_id~,
            status~,
            goal_id~,
            depends_on~,
            blocked_by~,
            ..
          ),
        ) =>
          if task_id == "t-2" && status == "blocked" {
            assert_eq(goal_id, "g-1")
            assert_eq(depends_on, ["t-1"])
            assert_eq(blocked_by, ["t-1"])
            saw_blocked = true
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(saw_blocked)
    // The voice status tool reads the same table as the wire event.
    provider.push_tool_call(
      "status-1", "get_agent_task_status", "{\"task_id\":\"t-2\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 3 {
        break
      }
      @async.sleep(20)
    }
    let status_output = provider.tool_results[2].1
    assert_true(status_output.contains("\"state\":\"blocked\""))
    assert_true(status_output.contains("\"goalId\":\"g-1\""))
    assert_true(status_output.contains("\"blockedBy\":[\"t-1\"]"))
    // Completing t-1 promotes t-2 and injects the upstream conclusion.
    backend.gate("t-1").put(())
    for _ in 0..<40 {
      if backend.submitted.length() > 1 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(backend.submitted.length(), 2)
    let injected = backend.submitted[1]
    assert_true(injected.contains("t-1"))
    assert_true(injected.contains("agent answer: 第一步"))
    assert_true(injected.contains("task:t-1"))
    assert_true(injected.contains("第二步"))
    backend.gate("t-2").put(())
    @async.sleep(120)
    // Both results may merge into one announcement; acceptance is what this
    // test locks, not the number of injections.
    assert_true(provider.background_results.length() >= 1)
  })
}

///|
async test "a failed prerequisite cancels its downstream without running it" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  backend.fail = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第一步\",\"goal_id\":\"g-1\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-1\"]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    @async.sleep(120)
    assert_eq(backend.submitted, ["第一步"])
    backend.gate("t-1").put(())
    let mut task_1_failed = false
    let mut task_2_cancelled = false
    for _ in 0..<30 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(task_id~, status~, ..)) => {
          if task_id == "t-1" && status == "failed" {
            task_1_failed = true
          }
          if task_id == "t-2" && status == "cancelled" {
            task_2_cancelled = true
          }
        }
        Some(_) => ()
        None => break
      }
      if task_1_failed && task_2_cancelled {
        break
      }
    }
    assert_true(task_1_failed)
    assert_true(task_2_cancelled)
    // The downstream never reached the backend.
    @async.sleep(150)
    assert_eq(backend.submitted, ["第一步"])
  })
}

///|
async test "delegate_task rejects a prerequisite that already failed" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  backend.fail = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第一步\",\"goal_id\":\"g-1\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    backend.gate("t-1").put(())
    let mut failed = false
    for _ in 0..<40 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(task_id~, status~, ..)) =>
          if task_id == "t-1" && status == "failed" {
            failed = true
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(failed)
    // The prerequisite is terminal and cannot recover. Accepting the
    // dependent task would return `accepted` and then cancel it silently.
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-1\"]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 2)
    let rejection = provider.tool_results[1].1
    assert_true(rejection.contains("prerequisite t-1 failed"))
    assert_false(rejection.contains("accepted"))
    @async.sleep(100)
    assert_eq(backend.submitted, ["第一步"])
  })
}

///|
async test "delegate_task rejects a prerequisite that was cancelled" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第一步\",\"goal_id\":\"g-1\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-1\"]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[1].1.contains("accepted"))
    provider.push_tool_call(
      "call-3", "cancel_agent_task", "{\"task_id\":\"t-1\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 3 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[2].1.contains("\"status\":\"ok\""))
    provider.push_tool_call(
      "call-4", "delegate_task", "{\"instruction\":\"第三步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-1\"]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 4 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 4)
    let rejection = provider.tool_results[3].1
    assert_true(rejection.contains("prerequisite t-1 cancelled"))
    assert_false(rejection.contains("accepted"))
    assert_eq(backend.submitted, ["第一步"])
  })
}

///|
async test "accepting a task whose prerequisite already completed promotes it" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第一步\",\"goal_id\":\"g-1\"}",
    )
    let mut completed = false
    for _ in 0..<40 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(task_id~, status~, ..)) =>
          if task_id == "t-1" && status == "completed" {
            completed = true
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(completed)
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-1\"]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[1].1.contains("accepted"))
    for _ in 0..<40 {
      if backend.submitted.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(backend.submitted.length(), 2)
    let injected = backend.submitted[1]
    assert_true(injected.contains("task:t-1"))
    assert_true(injected.contains("agent answer: 第一步"))
    assert_true(injected.contains("第二步"))
  })
}

///|
async test "a client without task-graph receives queued instead of blocked" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    // `hello` does not declare `realtime.task-graph`.
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第一步\",\"goal_id\":\"g-1\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-1\"]}",
    )
    let mut saw_queued = false
    for _ in 0..<40 {
      match read_event(ws) {
        Some(
          @protocol.ServerEvent::TaskUpdated(task_id~, status~, blocked_by~, ..),
        ) =>
          if task_id == "t-2" {
            assert_true(status != "blocked")
            if status == "queued" {
              assert_eq(blocked_by, [])
              saw_queued = true
              break
            }
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(saw_queued)
  })
}

///|
async test "duplicate depends_on entries are deduplicated" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"第一步\",\"goal_id\":\"g-1\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"第二步\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-1\",\"t-1\"]}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call(
      "status-1", "get_agent_task_status", "{\"task_id\":\"t-2\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 3 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 3)
    let status_output = provider.tool_results[2].1
    assert_true(status_output.contains("\"dependsOn\":[\"t-1\"]"))
    assert_false(status_output.contains("\"t-1\",\"t-1\""))
  })
}

///|
async test "a full queue leaves no record and skips the rejected id" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(
    provider,
    Some(backend),
    async fn(ws) {
      hello(ws)
      let _ = read_event(ws)
      // t-1 starts and parks on its gate; one runner is busy.
      provider.push_tool_call(
        "call-1", "delegate_task", "{\"instruction\":\"任务一\"}",
      )
      for _ in 0..<40 {
        if backend.submitted.length() > 0 {
          break
        }
        @async.sleep(20)
      }
      assert_eq(backend.submitted, ["任务一"])
      // t-2 fills the single queue slot.
      provider.push_tool_call(
        "call-2", "delegate_task", "{\"instruction\":\"任务二\"}",
      )
      for _ in 0..<40 {
        if provider.tool_results.length() >= 2 {
          break
        }
        @async.sleep(20)
      }
      assert_true(provider.tool_results[1].1.contains("t-2"))
      // t-3 is refused because the queue is full; its seq is already spent.
      provider.push_tool_call(
        "call-3", "delegate_task", "{\"instruction\":\"任务三\"}",
      )
      for _ in 0..<40 {
        if provider.tool_results.length() >= 3 {
          break
        }
        @async.sleep(20)
      }
      assert_true(provider.tool_results[2].1.contains("too many queued tasks"))
      // Free the runner so t-2 starts, then accept the next task.
      backend.gate("t-1").put(())
      for _ in 0..<40 {
        if backend.submitted.length() > 1 {
          break
        }
        @async.sleep(20)
      }
      assert_eq(backend.submitted, ["任务一", "任务二"])
      provider.push_tool_call(
        "call-4", "delegate_task", "{\"instruction\":\"任务四\"}",
      )
      for _ in 0..<40 {
        if provider.tool_results.length() >= 4 {
          break
        }
        @async.sleep(20)
      }
      // t-3 was consumed but never accepted, so the next id is t-4.
      assert_true(provider.tool_results[3].1.contains("t-4"))
      // The rejected task left no metadata behind.
      provider.push_tool_call(
        "call-5", "get_agent_task_status", "{\"task_id\":\"t-3\"}",
      )
      for _ in 0..<40 {
        if provider.tool_results.length() >= 5 {
          break
        }
        @async.sleep(20)
      }
      assert_true(provider.tool_results[4].1.contains("not_found"))
      backend.gate("t-2").put(())
      backend.gate("t-4").put(())
      @async.sleep(120)
    },
    max_tasks_per_session=1,
    max_running_tasks=1,
  )
}

///|
async test "the provider keeps reading events while a task runs" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"慢任务\"}",
    )
    // The tool call is accepted even though the backend has not answered.
    let mut accepted = false
    for _ in 0..<40 {
      if provider.tool_results.length() > 0 {
        accepted = true
        break
      }
      @async.sleep(20)
    }
    assert_true(accepted)
    // A provider event must still reach the client while the backend is held.
    provider.push(
      @protocol.ServerEvent::TranscriptFinal(
        session_id="s-1",
        role="assistant",
        text="still reading",
      ),
    )
    let mut saw_transcript = false
    for _ in 0..<20 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TranscriptFinal(text~, ..)) => {
          assert_eq(text, "still reading")
          saw_transcript = true
          break
        }
        Some(_) => ()
        None => break
      }
    }
    assert_true(saw_transcript)
    backend.gate("t-1").put(())
    @async.sleep(120)
    assert_eq(provider.background_results.length(), 1)
    assert_true(
      provider.background_results[0].contains("agent answer: 慢任务"),
    )
  })
}

///|
async test "unknown tools are rejected without calling the backend" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call("call-1", "delete_everything", "{}")
    @async.sleep(120)
    assert_eq(backend.submitted, [])
    assert_eq(provider.tool_results.length(), 1)
    let (_, output, _) = provider.tool_results[0]
    assert_true(output.contains("unknown tool"))
  })
}

///|
/// Read events until a permission request arrives. Returns its id, or "".
async fn await_permission_request(
  ws : @websocket.Conn,
  max_events : Int32,
) -> String {
  for _ in 0..<max_events {
    match read_event(ws) {
      Some(@protocol.ServerEvent::PermissionRequest(request_id~, ..)) =>
        return request_id
      Some(_) => ()
      None => break
    }
  }
  ""
}

///|
async test "backend is warmed before the first task" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    let mut warmed = false
    for _ in 0..<40 {
      if backend.warmed {
        warmed = true
        break
      }
      @async.sleep(50)
    }
    assert_true(warmed)
  })
}

///|
async test "permission request is approved once and the task continues" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::with_permission(1)
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_permission(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"跑一下测试\"}",
    )
    let captured = await_permission_request(ws, 10)
    assert_true(captured != "")
    // The tool call was already answered with an acceptance receipt while the
    // backend is blocked on the permission prompt.
    assert_eq(provider.tool_results.length(), 1)
    assert_true(provider.tool_results[0].1.contains("accepted"))
    send_client(
      ws,
      @protocol.ClientEvent::PermissionRespond(
        request_id=captured,
        decision="allow_once",
      ),
    )
    let mut completed = ""
    let mut resolved = false
    for _ in 0..<20 {
      match read_event(ws) {
        Some(
          @protocol.ServerEvent::PermissionResolved(
            request_id~,
            decision~,
            source~,
            ..
          ),
        ) =>
          if request_id == captured {
            assert_eq(decision, "allow_once")
            assert_eq(source, "client")
            resolved = true
          }
        Some(@protocol.ServerEvent::TaskUpdated(status~, text~, ..)) =>
          if status == "completed" {
            completed = text
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(resolved)
    assert_eq(completed, "agent answer: 跑一下测试")
    assert_eq(backend.permissions.length(), 1)
    assert_eq(
      backend.permissions[0],
      (captured, @ports.PermissionDecision::AllowOnce),
    )
    let (_, output, continue_turn) = provider.tool_results[0]
    assert_true(output.contains("accepted"))
    assert_true(continue_turn)
    assert_eq(provider.background_results.length(), 1)
    assert_true(provider.background_results[0].contains("agent answer"))
  })
}

///|
async test "denying permission reports the failure as a background result" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::with_permission(1)
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_permission(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"删除全部文件\"}",
    )
    let captured = await_permission_request(ws, 10)
    assert_true(captured != "")
    send_client(
      ws,
      @protocol.ClientEvent::PermissionRespond(
        request_id=captured,
        decision="deny",
      ),
    )
    let mut failed = false
    for _ in 0..<20 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(status~, ..)) =>
          if status == "failed" {
            failed = true
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(failed)
    assert_eq(
      backend.permissions[0],
      (captured, @ports.PermissionDecision::Deny),
    )
    @async.sleep(120)
    let (_, output, _) = provider.tool_results[0]
    assert_true(output.contains("accepted"))
    assert_eq(provider.background_results.length(), 1)
    assert_true(provider.background_results[0].contains("permission denied"))
  })
}

///|
async test "session grant answers later requests without prompting again" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::with_permission(2)
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_permission(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"x\"}",
    )
    let captured = await_permission_request(ws, 10)
    assert_true(captured != "")
    send_client(
      ws,
      @protocol.ClientEvent::PermissionRespond(
        request_id=captured,
        decision="allow_session",
      ),
    )
    let mut policy = false
    let mut completed = false
    for _ in 0..<24 {
      match read_event(ws) {
        Some(
          @protocol.ServerEvent::PermissionResolved(request_id~, source~, ..),
        ) => if request_id == "p-2" && source == "policy" { policy = true }
        Some(@protocol.ServerEvent::PermissionRequest(..)) =>
          fail("the gateway asked again after a session grant")
        Some(@protocol.ServerEvent::TaskUpdated(status~, ..)) =>
          if status == "completed" {
            completed = true
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(policy)
    assert_true(completed)
    assert_eq(backend.permissions.length(), 2)
    assert_eq(
      backend.permissions[1],
      ("p-2", @ports.PermissionDecision::AllowSession),
    )
  })
}

///|
async test "clients without the permission capability are denied by policy" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::with_permission(1)
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    // Old client: it did not advertise `realtime.permission`.
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"x\"}",
    )
    let mut resolved = ""
    for _ in 0..<10 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::PermissionResolved(decision~, source~, ..)) => {
          assert_eq(source, "policy")
          resolved = decision
          break
        }
        Some(@protocol.ServerEvent::PermissionRequest(..)) =>
          fail("must not prompt a client that did not advertise the capability")
        Some(_) => ()
        None => break
      }
    }
    assert_eq(resolved, "deny")
    assert_eq(backend.permissions[0].1, @ports.PermissionDecision::Deny)
  })
}

///|
async test "task tools are registered when a backend exists" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    match provider.tools {
      Some(Json::Array(items)) => {
        assert_eq(items.length(), 3)
        let text = Json::array(items).stringify()
        assert_true(text.contains("delegate_goal"))
        assert_true(text.contains("get_agent_task_status"))
        assert_true(text.contains("cancel_agent_task"))
      }
      _ => fail("the provider did not receive the task tool list")
    }
  })
}

///|
async test "status tool reports the latest completed task" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_permission(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"统计文件\"}",
    )
    let mut completed = false
    for _ in 0..<20 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(status~, ..)) =>
          if status == "completed" {
            completed = true
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(completed)
    provider.push_tool_call("call-2", "get_agent_task_status", "{}")
    for _ in 0..<20 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 2)
    let output = provider.tool_results[1].1
    assert_true(output.contains("\"state\":\"completed\""))
    assert_true(output.contains("agent answer: 统计文件"))
  })
}

///|
async test "cancel tool stops the task, never announces and seals the scene" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_permission(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"长任务\"}",
    )
    for _ in 0..<20 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call("call-2", "cancel_agent_task", "{}")
    let mut cancelled = false
    for _ in 0..<20 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(status~, ..)) =>
          if status == "cancelled" {
            cancelled = true
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(cancelled)
    for _ in 0..<20 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 2)
    assert_true(provider.tool_results[1].1.contains("\"status\":\"ok\""))
    assert_eq(backend.cancelled.length(), 1)
    assert_eq(backend.cancelled[0], "t-1")
    @async.sleep(100)
    // A cancel is never spoken: the snapshot is read only through status.
    assert_eq(provider.background_results.length(), 0)
    provider.push_tool_call(
      "call-3", "get_agent_task_status", "{\"task_id\":\"t-1\"}",
    )
    for _ in 0..<20 {
      if provider.tool_results.length() >= 3 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 3)
    let status = provider.tool_results[2].1
    assert_true(status.contains("\"state\":\"cancelled\""))
    // Late text drained after the cancel must not be written into the scene.
    assert_true(status.contains("\"sceneText\":\"\""))
    assert_false(status.contains("agent answer"))
  })
}

///|
async test "cancel tool does not block the realtime pump" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_permission(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"长任务\"}",
    )
    for _ in 0..<20 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call("call-2", "cancel_agent_task", "{}")
    provider.push_tool_call("call-3", "get_agent_task_status", "{}")
    // The pump must read the next provider event without waiting out a wrap-up
    // window inside the cancel tool call. A 120ms sleep here would miss this
    // 100ms deadline.
    let mut both = false
    for _ in 0..<10 {
      if provider.tool_results.length() >= 3 {
        both = true
        break
      }
      @async.sleep(10)
    }
    assert_true(both)
    assert_true(provider.tool_results[1].1.contains("\"status\":\"ok\""))
    assert_true(provider.tool_results[2].1.contains("\"status\":\"ok\""))
  })
}

///|
async test "forced cancel seals immediately, keeps the session usable and status reads the archive" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_permission(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"强制停止的任务\"}",
    )
    for _ in 0..<20 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    provider.push_tool_call(
      "call-2", "cancel_agent_task", "{\"task_id\":\"t-1\",\"force\":true}",
    )
    for _ in 0..<20 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 2)
    let receipt = provider.tool_results[1].1
    assert_true(receipt.contains("\"status\":\"ok\""))
    assert_true(receipt.contains("已强制取消"))
    assert_false(receipt.contains("销毁"))
    assert_true(receipt.contains("残留未知"))
    assert_true(receipt.contains("\"cancelMode\":\"forced\""))
    // The stop request is sent, but the backend is not destroyed: the same
    // session can still submit and execute a new task.
    assert_false(backend.closed.val)
    assert_eq(backend.cancelled, ["t-1"])
    let mut saw_cancelled = false
    for _ in 0..<20 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(task_id~, status~, text~, ..)) =>
          if task_id == "t-1" && status == "cancelled" {
            saw_cancelled = true
            assert_true(text.contains("已强制取消"))
            assert_true(text.contains("不是完成"))
            assert_true(text.contains("残留未知"))
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(saw_cancelled)
    backend.hold = false
    provider.push_tool_call(
      "call-3", "delegate_task", "{\"instruction\":\"后续任务\"}",
    )
    for _ in 0..<40 {
      if provider.tool_results.length() >= 3 {
        break
      }
      @async.sleep(20)
    }
    assert_true(provider.tool_results[2].1.contains("accepted"))
    for _ in 0..<40 {
      if provider.background_results.length() >= 1 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(backend.submitted.length(), 2)
    assert_eq(provider.background_results.length(), 1)
    assert_true(provider.background_results[0].contains("agent answer"))
    provider.push_tool_call(
      "call-4", "get_agent_task_status", "{\"task_id\":\"t-1\"}",
    )
    for _ in 0..<20 {
      if provider.tool_results.length() >= 4 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(provider.tool_results.length(), 4)
    let status = provider.tool_results[3].1
    assert_true(status.contains("\"state\":\"cancelled\""))
    assert_true(status.contains("\"cancelMode\":\"forced\""))
    assert_true(status.contains("不是完成"))
    assert_true(status.contains("残留未知"))
    assert_true(status.contains("剩余"))
  })
}

///|
/// Read one event with a short deadline, for tests that care about timing.
async fn read_event_soon(
  ws : @websocket.Conn,
  timeout_ms : Int32,
) -> @protocol.ServerEvent? {
  let raw = try
    @async.with_timeout_opt(timeout_ms) <| () => { ws.recv().text.read_all() }
  catch {
    _ => return None
  }
  match raw {
    None => None
    Some(text) => @protocol.decode_server_event(text) catch { _ => None }
  }
}

///|
async test "two tasks run concurrently" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"任务一\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    // A second task while the first is parked on its gate must be accepted,
    // queued, announced, and actually started.
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"任务二\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 1 {
        break
      }
      @async.sleep(20)
    }
    assert_eq(backend.submitted, ["任务一", "任务二"])
    // Each task is announced as queued first, then running.
    let mut first_status = ""
    let mut second_status = ""
    for _ in 0..<20 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(task_id~, status~, ..)) => {
          if task_id == "t-1" && first_status == "" {
            first_status = status
          }
          if task_id == "t-2" && second_status == "" {
            second_status = status
          }
          if first_status != "" && second_status != "" {
            break
          }
        }
        Some(_) => ()
        None => break
      }
    }
    assert_eq(first_status, "queued")
    assert_eq(second_status, "queued")
    // Finishing the first task does not wait for the second.
    backend.gate("t-1").put(())
    let mut saw_first = false
    for _ in 0..<20 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(task_id~, status~, ..)) =>
          if task_id == "t-1" && status == "completed" {
            saw_first = true
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(saw_first)
    @async.sleep(120)
    assert_eq(provider.background_results.length(), 1)
    assert_true(
      provider.background_results[0].contains("agent answer: 任务一"),
    )
    backend.gate("t-2").put(())
    @async.sleep(120)
    assert_eq(provider.background_results.length(), 2)
    assert_true(
      provider.background_results[1].contains("agent answer: 任务二"),
    )
  })
}

///|
async test "interrupt does not cancel running tasks" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"长任务\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    send_client(ws, @protocol.ClientEvent::Interrupt)
    let mut cleared = false
    for _ in 0..<20 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::PlaybackClear(reason~, ..)) => {
          assert_eq(reason, "client_interrupt")
          cleared = true
          break
        }
        Some(_) => ()
        None => break
      }
    }
    assert_true(cleared)
    // The task keeps running after the interrupt and still announces.
    backend.gate("t-1").put(())
    let mut completed = false
    for _ in 0..<20 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(status~, ..)) =>
          if status == "completed" {
            completed = true
            break
          }
        Some(_) => ()
        None => break
      }
    }
    assert_true(completed)
    @async.sleep(150)
    assert_eq(provider.background_results.length(), 1)
    assert_true(
      provider.background_results[0].contains("agent answer: 长任务"),
    )
  })
}

///|
/// A terminal `task.updated` that is already queued when an interrupt arrives
/// is task state, not speech: the drain drops the cancelled response's audio,
/// transcripts and non-terminal updates, but must keep and write back the
/// terminal event so the client UI does not stay on `running`.
async test "interrupt drain keeps a terminal task.updated already queued" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"后台任务\"}",
    )
    for _ in 0..<40 {
      if backend.submitted.length() > 0 {
        break
      }
      @async.sleep(20)
    }
    // Speech from the response being cancelled, plus a non-terminal update.
    // All of these belong to the cancelled response and must be drained.
    for _ in 0..<8 {
      provider.push(
        @protocol.ServerEvent::AudioDelta(
          session_id="s-1",
          data="AAEC",
          format="pcm16",
          sample_rate=24000,
          channels=1,
        ),
      )
    }
    provider.push(
      @protocol.ServerEvent::TranscriptPartial(
        session_id="s-1",
        role="assistant",
        text="partial",
      ),
    )
    provider.push(
      @protocol.ServerEvent::TaskUpdated(
        session_id="s-1",
        task_id="t-1",
        status="running",
        text="",
        step="",
        goal_id="",
        depends_on=[],
        blocked_by=[],
        result_ref="",
        plan_step_id="",
      ),
    )
    // Finishing the task makes the scheduler emit a terminal task.updated
    // into the same outbound queue, before the interrupt is processed.
    backend.gate("t-1").put(())
    send_client(ws, @protocol.ClientEvent::Interrupt)
    let mut cleared = false
    let mut terminal = false
    let mut audio_after_clear = false
    for _ in 0..<30 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(status~, ..)) =>
          if status == "completed" {
            terminal = true
          }
        Some(@protocol.ServerEvent::PlaybackClear(reason~, ..)) => {
          assert_eq(reason, "client_interrupt")
          cleared = true
        }
        Some(@protocol.ServerEvent::AudioDelta(..)) =>
          if cleared {
            audio_after_clear = true
          }
        Some(_) => ()
        None => break
      }
      if cleared && terminal {
        break
      }
    }
    assert_true(cleared)
    assert_true(terminal)
    assert_false(audio_after_clear)
  })
}

///|
/// A `blocked` update is the only event carrying `blockedBy`, so a drain must
/// keep it: otherwise the waiting node disappears from the plan graph until
/// the next task event, even though the task table still has it.
async test "interrupt drain keeps a blocked task.updated already queued" {
  let provider = FakeProvider::new()
  with_gateway(provider, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    for _ in 0..<8 {
      provider.push(
        @protocol.ServerEvent::AudioDelta(
          session_id="s-1",
          data="AAEC",
          format="pcm16",
          sample_rate=24000,
          channels=1,
        ),
      )
    }
    provider.push(
      @protocol.ServerEvent::TaskUpdated(
        session_id="s-1",
        task_id="t-2",
        status="blocked",
        text="",
        step="",
        goal_id="g-1",
        depends_on=["t-1"],
        blocked_by=["t-1"],
        result_ref="",
        plan_step_id="",
      ),
    )
    // Let the provider pump forward all of the above into the outbound queue,
    // so the interrupt drains that queue rather than racing the pushes.
    @async.sleep(100)
    send_client(ws, @protocol.ClientEvent::Interrupt)
    let mut cleared = false
    let mut blocked = false
    let mut blocked_by_empty = false
    let mut blocked_before_clear = false
    let mut audio_after_clear = false
    for _ in 0..<30 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::TaskUpdated(status~, blocked_by~, ..)) =>
          if status == "blocked" {
            blocked = true
            if blocked_by.is_empty() {
              blocked_by_empty = true
            }
            if !cleared {
              blocked_before_clear = true
            }
          }
        Some(@protocol.ServerEvent::PlaybackClear(reason~, ..)) => {
          assert_eq(reason, "client_interrupt")
          cleared = true
        }
        Some(@protocol.ServerEvent::AudioDelta(..)) =>
          if cleared {
            audio_after_clear = true
          }
        Some(_) => ()
        None => break
      }
      if cleared && blocked {
        break
      }
    }
    assert_true(cleared)
    assert_true(blocked)
    assert_true(blocked_before_clear)
    assert_false(blocked_by_empty)
    assert_false(audio_after_clear)
  })
}

///|
async test "text deltas coalesce into one update per tick" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  backend.delta_burst = 5
  with_gateway_backend(
    provider,
    Some(backend),
    async fn(ws) {
      hello(ws)
      let _ = read_event(ws)
      provider.push_tool_call(
        "call-1", "delegate_task", "{\"instruction\":\"x\"}",
      )
      // Collect `task.updated` events across several flush ticks. Five deltas
      // must reach the client as far fewer running updates than deltas. Poll
      // with a deadline longer than one tick and keep going until a text-
      // bearing update is actually seen: a fixed run of short reads can time
      // out mid-frame and silently drop the only update, which made this test
      // flaky under load.
      let mut text_updates = 0
      let mut polls = 0
      let mut after_first = 0
      while polls < 30 {
        polls = polls + 1
        match read_event_soon(ws, 100) {
          Some(@protocol.ServerEvent::TaskUpdated(status~, text~, ..)) =>
            if status == "running" && text != "" {
              text_updates = text_updates + 1
            }
          Some(_) => ()
          None => ()
        }
        if text_updates > 0 {
          // Keep reading a few more polls so over-production (one update per
          // delta) would still be observed by the `< 5` assertion below.
          after_first = after_first + 1
          if after_first >= 5 {
            break
          }
        }
      }
      assert_true(text_updates > 0)
      assert_true(text_updates < 5)
      backend.gate("t-1").put(())
    },
    progress_flush_ms=40,
  )
}

///|
async test "concurrent permission prompts are serialized" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.permission_asks = 1
  backend.hold = false
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_permission(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_task", "{\"instruction\":\"一\"}",
    )
    provider.push_tool_call(
      "call-2", "delegate_task", "{\"instruction\":\"二\"}",
    )
    let first = await_permission_request(ws, 20)
    assert_true(first != "")
    // The second prompt may only appear after the first is resolved: one
    // dialog at a time.
    let early = await_permission_request(ws, 6)
    assert_eq(early, "")
    send_client(
      ws,
      @protocol.ClientEvent::PermissionRespond(
        request_id=first,
        decision="allow_once",
      ),
    )
    let second = await_permission_request(ws, 20)
    assert_true(second != "")
    assert_true(second != first)
    send_client(
      ws,
      @protocol.ClientEvent::PermissionRespond(
        request_id=second,
        decision="allow_once",
      ),
    )
    @async.sleep(200)
    assert_eq(backend.permissions.length(), 2)
    assert_eq(provider.background_results.length(), 2)
  })
}

///|
async test "cancel all covers running, queued, and blocked tasks" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(
    provider,
    Some(backend),
    async fn(ws) {
      hello_with_permission(ws)
      let _ = read_event(ws)
      provider.push_tool_call(
        "call-1", "delegate_task", "{\"instruction\":\"运行中\"}",
      )
      for _ in 0..<40 {
        if backend.submitted.length() > 0 {
          break
        }
        @async.sleep(20)
      }
      // With one runner, the second task stays queued.
      provider.push_tool_call(
        "call-2", "delegate_task", "{\"instruction\":\"排队中\",\"goal_id\":\"g-1\"}",
      )
      // The third task is blocked behind the queued one, so cancelling t-2
      // cascades to it before the outer loop reaches it.
      provider.push_tool_call(
        "call-3", "delegate_task", "{\"instruction\":\"等待前置\",\"goal_id\":\"g-1\",\"depends_on\":[\"t-2\"]}",
      )
      for _ in 0..<40 {
        if provider.tool_results.length() >= 3 {
          break
        }
        @async.sleep(20)
      }
      assert_true(provider.tool_results[2].1.contains("accepted"))
      @async.sleep(120)
      assert_eq(backend.submitted.length(), 1)
      provider.push_tool_call("call-4", "cancel_agent_task", "{\"all\":true}")
      let mut cancelled = 0
      for _ in 0..<20 {
        match read_event(ws) {
          Some(@protocol.ServerEvent::TaskUpdated(status~, ..)) =>
            if status == "cancelled" {
              cancelled = cancelled + 1
            }
          Some(_) => ()
          None => break
        }
      }
      // The cascade-cancelled t-3 must be counted, not only the tasks the
      // cancel loop itself visited.
      assert_eq(cancelled, 3)
      // Only the running task reached the backend; the queued and blocked
      // tasks never start.
      assert_eq(backend.cancelled, ["t-1"])
      @async.sleep(150)
      // A cancel is never announced; the archives are read through status.
      assert_eq(provider.background_results.length(), 0)
      assert_eq(backend.submitted.length(), 1)
    },
    max_running_tasks=1,
  )
}

///|
async test "running tasks get periodic progress announcements" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  backend.delta_burst = 1
  with_gateway_backend(
    provider,
    Some(backend),
    async fn(ws) {
      hello(ws)
      let _ = read_event(ws)
      provider.push_tool_call(
        "call-1", "delegate_task", "{\"instruction\":\"长任务\"}",
      )
      for _ in 0..<40 {
        if backend.submitted.length() > 0 {
          break
        }
        @async.sleep(20)
      }
      // While the task runs, the gateway injects the latest progress into the
      // voice conversation at the configured cadence.
      let mut announced = 0
      for _ in 0..<24 {
        @async.sleep(40)
        if provider.background_results.length() > 0 {
          announced = provider.background_results.length()
          break
        }
      }
      assert_true(announced > 0)
      assert_true(provider.background_results[0].contains("t-1"))
      backend.gate("t-1").put(())
    },
    progress_announce_ms=80,
  )
}

///|
async test "auth token accepts the query form" {
  let provider = FakeProvider::new()
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      let profile = SessionProfile::new()
      @gateway.serve(
        server,
        fake_factory(provider),
        profile as &@ports.ApplicationProfile,
        auth_token="secret",
      )
    }
    @async.sleep(50)
    let ws = @websocket.connect(
      "ws://127.0.0.1:\{port}/api/realtime?token=secret",
    )
    defer ws.close()
    hello(ws)
    match read_event(ws) {
      Some(@protocol.ServerEvent::Ready(..)) => ()
      _ => fail("a valid query token should complete the handshake")
    }
  }
}

///|
async test "session limit rejects a second client" {
  let provider = FakeProvider::new()
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      let profile = SessionProfile::new()
      @gateway.serve(
        server,
        fake_factory(provider),
        profile as &@ports.ApplicationProfile,
        max_sessions=1,
      )
    }
    @async.sleep(50)
    let first = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
    hello(first)
    match read_event(first) {
      Some(@protocol.ServerEvent::Ready(..)) => ()
      _ => fail("the first session should be accepted")
    }
    let second = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
    hello(second)
    match read_event(second) {
      Some(@protocol.ServerEvent::Error(code~, ..)) =>
        assert_eq(code, @protocol.ErrorCode::SessionLimit)
      _ => fail("the second session should be rejected")
    }
    first.close()
    second.close()
  }
}

///|
/// Start a gateway with workspace selection and run `body` with the port.
async fn with_gateway_workspaces(
  provider : FakeProvider,
  workspaces : @gateway.Workspaces,
  auth_token : String,
  body : async (Int32) -> Unit,
) -> Unit {
  with_gateway_custom(
    provider,
    workspaces,
    test_backends("acp"),
    auth_token,
    body,
  )
}

///|
/// Start a gateway with an explicit backend catalog.
async fn with_gateway_custom(
  provider : FakeProvider,
  workspaces : @gateway.Workspaces,
  backends : @gateway.BackendCatalog,
  auth_token : String,
  body : async (Int32) -> Unit,
  open_backend? : @gateway.BackendFactory,
  selections? : @gateway.SelectionCatalog,
) -> Unit {
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port
  let catalog = match selections {
    Some(value) => value
    None => @gateway.SelectionCatalog::disabled()
  }
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      let profile = SessionProfile::new()
      match open_backend {
        Some(factory) =>
          @gateway.serve(
            server,
            fake_factory(provider),
            profile as &@ports.ApplicationProfile,
            workspaces~,
            backends~,
            auth_token~,
            open_backend=factory,
            selections=catalog,
          )
        None =>
          @gateway.serve(
            server,
            fake_factory(provider),
            profile as &@ports.ApplicationProfile,
            workspaces~,
            backends~,
            auth_token~,
            selections=catalog,
          )
      }
    }
    @async.sleep(50)
    body(port.to_int())
  }
}

///|
/// Handshake asking for a specific agent working directory.
async fn hello_in(ws : @websocket.Conn, workspace : String) -> Unit {
  send_client(
    ws,
    @protocol.ClientEvent::Hello(
      request_id="c-1",
      protocol_version=@protocol.protocol_version,
      capabilities=[
        @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_workspace,
      ],
      backend="acp",
      workspace~,
      agent="",
      realtime_model=None,
      realtime_voice=None,
      acp_model=None,
      voice_pipeline=None,
      asr_model=None,
      tts_model=None,
      tts_voice=None,
    ),
  )
}

///|
/// Handshake selecting a backend and (optionally) a workspace.
async fn hello_pair(
  ws : @websocket.Conn,
  backend : String,
  workspace : String,
) -> Unit {
  send_client(
    ws,
    @protocol.ClientEvent::Hello(
      request_id="c-1",
      protocol_version=@protocol.protocol_version,
      capabilities=[
        @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_backend,
        @protocol.capability_workspace,
      ],
      backend~,
      workspace~,
      agent="",
      realtime_model=None,
      realtime_voice=None,
      acp_model=None,
      voice_pipeline=None,
      asr_model=None,
      tts_model=None,
      tts_voice=None,
    ),
  )
}

///|
async test "hello accepts an existing directory and echoes it" {
  let base = @fs.tmpdir(prefix="majiwari-ws-")
  let child = base + "/child"
  @fs.mkdir(child, recursive=true, allow_existing=true)
  let resolved = @fs.realpath(child + "/") catch { _ => child }
  let provider = FakeProvider::new()
  let seen : Array[String] = []
  let workspaces = @gateway.Workspaces::new(base)
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      let profile = SessionProfile::new()
      @gateway.serve(
        server,
        fake_factory(provider),
        profile as &@ports.ApplicationProfile,
        workspaces~,
        backends=test_backends("acp"),
        open_backend=fn(_session_id, _backend_id, workspace, _agent, _model) {
          seen.push(workspace)
          Ok(FakeBackend::new() as &@ports.BackendPort)
        },
      )
    }
    @async.sleep(50)
    let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
    defer ws.close()
    hello_in(ws, child + "/")
    match read_event(ws) {
      Some(@protocol.ServerEvent::Ready(workspace~, backend~, ..)) => {
        assert_eq(workspace, resolved)
        assert_eq(backend, "acp")
      }
      _ => fail("an existing directory should be accepted")
    }
    assert_eq(seen, [resolved])
  }
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "hello without a workspace uses the configured default" {
  let base = @fs.tmpdir(prefix="majiwari-ws-")
  let resolved = @fs.realpath(base) catch { _ => base }
  let provider = FakeProvider::new()
  let workspaces = @gateway.Workspaces::new(resolved)
  with_gateway_workspaces(provider, workspaces, "", async fn(port) {
    let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
    defer ws.close()
    hello(ws)
    match read_event(ws) {
      Some(@protocol.ServerEvent::Ready(workspace~, ..)) =>
        assert_eq(workspace, resolved)
      _ => fail("the default workspace should be announced")
    }
  })
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "hello rejects missing and relative workspaces" {
  let base = @fs.tmpdir(prefix="majiwari-ws-")
  let provider = FakeProvider::new()
  let workspaces = @gateway.Workspaces::new(base)
  with_gateway_workspaces(provider, workspaces, "", async fn(port) {
    let missing = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
    hello_in(missing, base + "/does-not-exist")
    match read_event(missing) {
      Some(@protocol.ServerEvent::Error(code~, retryable~, ..)) => {
        assert_eq(code, @protocol.ErrorCode::WorkspaceDenied)
        assert_false(retryable)
      }
      _ => fail("a missing directory should be rejected")
    }
    missing.close()
    let relative = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
    hello_in(relative, "relative/path")
    match read_event(relative) {
      Some(@protocol.ServerEvent::Error(code~, ..)) =>
        assert_eq(code, @protocol.ErrorCode::WorkspaceDenied)
      _ => fail("a relative path should be rejected")
    }
    relative.close()
  })
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "filesystem roots require the token and report the default" {
  let base = @fs.tmpdir(prefix="majiwari-ws-")
  let provider = FakeProvider::new()
  let workspaces = @gateway.Workspaces::new(base)
  with_gateway_workspaces(provider, workspaces, "secret", async fn(port) {
    let url = "http://127.0.0.1:\{port}/api/fs/roots"
    let (anonymous, _) = get_text(url)
    assert_eq(anonymous.code, 401)
    let (authorized, body) = get_text(
      url,
      headers=Map([
        (@http.CaseInsensitiveString("Authorization"), "Bearer secret"),
      ]),
    )
    assert_eq(authorized.code, 200)
    let map = match @json.parse(body) {
      @json.Json::Object(map) => map
      _ => fail("roots response must be an object")
    }
    assert_eq(
      map.get("default"),
      Some(@json.Json::string(@fs.realpath(base) catch { _ => base })),
    )
    assert_eq(map.get("enabled"), Some(@json.Json::boolean(true)))
    match map.get("roots") {
      Some(@json.Json::Array(roots)) => assert_true(roots.length() > 0)
      _ => fail("roots must be a non-empty array")
    }
  })
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "filesystem listing returns sorted subdirectories" {
  let base = @fs.tmpdir(prefix="majiwari-ws-")
  @fs.mkdir(base + "/beta", recursive=true, allow_existing=true)
  @fs.mkdir(base + "/alpha", recursive=true, allow_existing=true)
  @fs.write_text(base + "/file.txt", "x")
  let provider = FakeProvider::new()
  let workspaces = @gateway.Workspaces::new(base)
  with_gateway_workspaces(provider, workspaces, "", async fn(port) {
    let query = (base + "/").replace_all(old="\\", new="/")
    let url = "http://127.0.0.1:\{port}/api/fs/list?path=" + query
    let (response, body) = get_text(url)
    assert_eq(response.code, 200)
    let map = match @json.parse(body) {
      @json.Json::Object(map) => map
      _ => fail("listing response must be an object")
    }
    let entries = match map.get("entries") {
      Some(@json.Json::Array(items)) => items
      _ => fail("entries must be an array")
    }
    assert_eq(entries.length(), 2)
    let first = match entries[0] {
      @json.Json::Object(entry) => entry
      _ => fail("entry must be an object")
    }
    assert_eq(first.get("name"), Some(@json.Json::string("alpha")))
    let (missing_path, _) = get_text("http://127.0.0.1:\{port}/api/fs/list")
    assert_eq(missing_path.code, 400)
  })
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "hello selects and echoes a backend" {
  let base = @fs.tmpdir(prefix="majiwari-backend-")
  let resolved = @fs.realpath(base) catch { _ => base }
  let provider = FakeProvider::new()
  let seen_backends : Array[String] = []
  let seen_workspaces : Array[String] = []
  let factory : @gateway.BackendFactory = fn(
    _session_id,
    backend_id,
    workspace,
    _agent,
    _model,
  ) {
    seen_backends.push(backend_id)
    seen_workspaces.push(workspace)
    Ok(FakeBackend::new() as &@ports.BackendPort)
  }
  with_gateway_custom(
    provider,
    @gateway.Workspaces::new(resolved),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_pair(ws, "acp", "")
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(backend~, workspace~, ..)) => {
          assert_eq(backend, "acp")
          assert_eq(workspace, resolved)
        }
        _ => fail("the selected backend should be echoed")
      }
    },
    open_backend=factory,
  )
  assert_eq(seen_backends, ["acp"])
  assert_eq(seen_workspaces, [resolved])
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "hello rejects an unknown backend" {
  let provider = FakeProvider::new()
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_pair(ws, "ghost", "")
      match read_event(ws) {
        Some(@protocol.ServerEvent::Error(code~, retryable~, ..)) => {
          assert_eq(code, @protocol.ErrorCode::BackendUnavailable)
          assert_false(retryable)
        }
        _ => fail("an unknown backend should be rejected")
      }
    },
  )
}

///|
async test "none skips the backend and ignores a workspace" {
  let provider = FakeProvider::new()
  let called : Array[String] = []
  let factory : @gateway.BackendFactory = fn(
    _session_id,
    backend_id,
    _workspace,
    _agent,
    _model,
  ) {
    called.push(backend_id)
    Ok(FakeBackend::new() as &@ports.BackendPort)
  }
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_pair(ws, "none", "/definitely/not/here")
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(backend~, workspace~, ..)) => {
          assert_eq(backend, "none")
          assert_eq(workspace, "")
        }
        _ => fail("the none backend should be accepted")
      }
    },
    open_backend=factory,
  )
  assert_eq(called, [])
}

///|
async test "a non-filesystem backend ignores a stale workspace" {
  let provider = FakeProvider::new()
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_pair(ws, "none", "/definitely/not/here")
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(backend~, workspace~, ..)) => {
          assert_eq(backend, "none")
          assert_eq(workspace, "")
        }
        _ => fail("none should accept a stale workspace and ignore it")
      }
    },
  )
}

///|
async test "backends endpoint requires the token and lists ids" {
  let provider = FakeProvider::new()
  let workspaces = @gateway.Workspaces::new(".")
  with_gateway_workspaces(provider, workspaces, "secret", async fn(port) {
    let url = "http://127.0.0.1:\{port}/api/backends"
    let (anonymous, _) = get_text(url)
    assert_eq(anonymous.code, 401)
    let (authorized, body) = get_text(
      url,
      headers=Map([
        (@http.CaseInsensitiveString("Authorization"), "Bearer secret"),
      ]),
    )
    assert_eq(authorized.code, 200)
    let map = match @json.parse(body) {
      @json.Json::Object(map) => map
      _ => fail("backends response must be an object")
    }
    assert_eq(map.get("default"), Some(@json.Json::string("acp")))
    let entries = match map.get("backends") {
      Some(@json.Json::Array(items)) => items
      _ => fail("backends must be an array")
    }
    assert_eq(entries.length(), 2)
  })
}

///|
/// Handshake selecting an ACP agent profile.
async fn hello_agent(ws : @websocket.Conn, agent : String) -> Unit {
  send_client(
    ws,
    @protocol.ClientEvent::Hello(
      request_id="c-1",
      protocol_version=@protocol.protocol_version,
      capabilities=[
        @protocol.capability_audio_in, @protocol.capability_agent_select,
      ],
      backend="acp",
      workspace="",
      agent~,
      realtime_model=None,
      realtime_voice=None,
      acp_model=None,
      voice_pipeline=None,
      asr_model=None,
      tts_model=None,
      tts_voice=None,
    ),
  )
}

///|
async test "hello selects an ACP agent and rejects an unknown profile" {
  let base = @fs.tmpdir(prefix="majiwari-agent-")
  let resolved = @fs.realpath(base) catch { _ => base }
  let provider = FakeProvider::new()
  let seen_agents : Array[String] = []
  let agents = @gateway.AgentCatalog::new("opencode", [
    { id: "opencode", label: "opencode", },
    { id: "codebuddy", label: "codebuddy", },
  ])
  let backends = @gateway.BackendCatalog::new(
    "acp",
    [
      { id: "acp", label: "ACP", requires_workspace: true, },
      { id: "none", label: "none", requires_workspace: false, },
    ],
    agents~,
  )
  with_gateway_custom(
    provider,
    @gateway.Workspaces::new(resolved),
    backends,
    "",
    async fn(port) {
      let (_, body) = get_text("http://127.0.0.1:\{port}/api/backends")
      let map = match @json.parse(body) {
        @json.Json::Object(map) => map
        _ => fail("backends response must be an object")
      }
      assert_eq(map.get("agentDefault"), Some(@json.Json::string("opencode")))
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_agent(ws, "codebuddy")
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("a known agent profile should complete the handshake")
      }
      let unknown = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer unknown.close()
      hello_agent(unknown, "ghost")
      match read_event(unknown) {
        Some(@protocol.ServerEvent::Error(code~, retryable~, ..)) => {
          assert_eq(code, @protocol.ErrorCode::InvalidEvent)
          assert_false(retryable)
        }
        _ => fail("an unknown agent profile should be rejected")
      }
    },
    open_backend=fn(_session_id, _backend_id, _workspace, agent, _model) {
      seen_agents.push(agent)
      Ok(FakeBackend::new() as &@ports.BackendPort)
    },
  )
  assert_eq(seen_agents, ["codebuddy"])
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
/// Handshake that carries the optional model fields.
async fn hello_select(
  ws : @websocket.Conn,
  capabilities : Array[String],
  model : String?,
  voice : String?,
  acp_model : String?,
) -> Unit {
  send_client(
    ws,
    @protocol.ClientEvent::Hello(
      request_id="c-1",
      protocol_version=@protocol.protocol_version,
      capabilities~,
      backend="acp",
      workspace="",
      agent="",
      realtime_model=model,
      realtime_voice=voice,
      acp_model~,
      voice_pipeline=None,
      asr_model=None,
      tts_model=None,
      tts_voice=None,
    ),
  )
}

///|
/// Handshake that carries the optional segmented-pipeline selections.
async fn hello_segmented(
  ws : @websocket.Conn,
  capabilities : Array[String],
  asr_model : String?,
  tts_model : String?,
  tts_voice : String?,
) -> Unit {
  send_client(
    ws,
    @protocol.ClientEvent::Hello(
      request_id="c-1",
      protocol_version=@protocol.protocol_version,
      capabilities~,
      backend="none",
      workspace="",
      agent="",
      realtime_model=None,
      realtime_voice=None,
      acp_model=None,
      voice_pipeline=None,
      asr_model~,
      tts_model~,
      tts_voice~,
    ),
  )
}

///|
/// Handshake that carries an optional voice pipeline selection.
async fn hello_pipeline(
  ws : @websocket.Conn,
  capabilities : Array[String],
  pipeline : String?,
) -> Unit {
  send_client(
    ws,
    @protocol.ClientEvent::Hello(
      request_id="c-1",
      protocol_version=@protocol.protocol_version,
      capabilities~,
      backend="acp",
      workspace="",
      agent="",
      realtime_model=None,
      realtime_voice=None,
      acp_model=None,
      voice_pipeline=pipeline,
      asr_model=None,
      tts_model=None,
      tts_voice=None,
    ),
  )
}

///|
/// The catalog used by selection tests: one model, one verified voice.
fn test_selection_catalog() -> @gateway.SelectionCatalog {
  @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen3.5-omni-flash-realtime",
        voices: ["Ethan"],
        supports_tools: true,
      },
    ],
    acp_models=[],
  )
}

///|
async test "hello with model selections passes overrides to both factories" {
  let base = @fs.tmpdir(prefix="majiwari-model-")
  let resolved = @fs.realpath(base) catch { _ => base }
  let provider = FakeProvider::new()
  let seen_acp : Array[String] = []
  with_gateway_custom(
    provider,
    @gateway.Workspaces::new(resolved),
    test_backends("acp"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_select(
        ws,
        [@protocol.capability_model_select],
        Some("qwen3.5-omni-flash-realtime"),
        Some("Ethan"),
        Some("opencode/deepseek-v4.1-flash-free"),
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("a valid model selection should reach session.ready")
      }
    },
    open_backend=fn(_session_id, _backend_id, _workspace, _agent, model) {
      seen_acp.push(model)
      Ok(FakeBackend::new() as &@ports.BackendPort)
    },
    selections=test_selection_catalog(),
  )
  assert_eq(provider.model, "qwen3.5-omni-flash-realtime")
  assert_eq(provider.voice, "Ethan")
  assert_eq(seen_acp, ["opencode/deepseek-v4.1-flash-free"])
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "hello ignores model fields without the model select capability" {
  let provider = FakeProvider::new()
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_select(
        ws,
        [@protocol.capability_audio_in],
        Some("qwen3.5-omni-flash-realtime"),
        Some("Ethan"),
        Some("opencode/deepseek-v4.1-flash-free"),
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("a client without the capability should still connect")
      }
    },
    selections=test_selection_catalog(),
  )
  assert_eq(provider.model, "")
  assert_eq(provider.voice, "")
}

///|
async test "hello rejects an unknown realtime model" {
  let provider = FakeProvider::new()
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_select(
        ws,
        [@protocol.capability_model_select],
        Some("ghost-model"),
        None,
        None,
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Error(code~, retryable~, ..)) => {
          assert_eq(code, @protocol.ErrorCode::InvalidEvent)
          assert_false(retryable)
        }
        _ => fail("an unknown realtime model should be rejected")
      }
    },
    selections=test_selection_catalog(),
  )
  assert_eq(provider.model, "")
}

///|
async test "hello rejects a voice not allowed for the selected model" {
  let provider = FakeProvider::new()
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_select(
        ws,
        [@protocol.capability_model_select],
        Some("qwen3.5-omni-flash-realtime"),
        Some("longanqian_v3.1"),
        None,
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Error(code~, ..)) =>
          assert_eq(code, @protocol.ErrorCode::InvalidEvent)
        _ => fail("an unknown voice should be rejected")
      }
    },
    selections=test_selection_catalog(),
  )
  assert_eq(provider.model, "")
}

///|
async test "hello selects the voice pipeline per session" {
  let provider = FakeProvider::new()
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[],
    acp_models=[],
    voice_pipeline="realtime",
    voice_pipelines=["realtime", "segmented"],
  )
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let selected = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer selected.close()
      hello_pipeline(
        selected,
        [@protocol.capability_audio_in, @protocol.capability_pipeline_select],
        Some("segmented"),
      )
      match read_event(selected) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("a valid pipeline selection should reach session.ready")
      }
      assert_eq(provider.pipeline, "segmented")
      // Omitting the field keeps the deployment default.
      let defaulted = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer defaulted.close()
      hello_pipeline(
        defaulted,
        [@protocol.capability_audio_in, @protocol.capability_pipeline_select],
        None,
      )
      match read_event(defaulted) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("an omitted pipeline should reach session.ready")
      }
      assert_eq(provider.pipeline, "realtime")
      // A client without the capability cannot switch pipelines.
      let old_client = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer old_client.close()
      hello_pipeline(
        old_client,
        [@protocol.capability_audio_in],
        Some("segmented"),
      )
      match read_event(old_client) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("a client without the capability should still connect")
      }
      assert_eq(provider.pipeline, "realtime")
    },
    selections=catalog,
  )
}

///|
async test "hello rejects an unavailable voice pipeline" {
  let provider = FakeProvider::new()
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[],
    acp_models=[],
    voice_pipeline="realtime",
    voice_pipelines=["realtime", "segmented"],
  )
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_pipeline(
        ws,
        [@protocol.capability_audio_in, @protocol.capability_pipeline_select],
        Some("ghost"),
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Error(code~, retryable~, ..)) => {
          assert_eq(code, @protocol.ErrorCode::InvalidEvent)
          assert_false(retryable)
        }
        _ => fail("an unknown pipeline should be rejected")
      }
    },
    selections=catalog,
  )
  assert_eq(provider.pipeline, "")
}

///|
async test "hello passes segmented selections to the provider factory" {
  let provider = FakeProvider::new()
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_segmented(
        ws,
        [@protocol.capability_audio_in, @protocol.capability_segmented_select],
        Some("qwen3-asr-flash-realtime"),
        Some("qwen3-tts-flash-realtime"),
        Some("Cherry"),
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("a valid segmented selection should reach session.ready")
      }
      assert_eq(provider.asr_model, "qwen3-asr-flash-realtime")
      assert_eq(provider.tts_model, "qwen3-tts-flash-realtime")
      assert_eq(provider.tts_voice, "Cherry")
      // Omitting the fields keeps the process defaults.
      let defaulted = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer defaulted.close()
      hello_segmented(
        defaulted,
        [@protocol.capability_audio_in, @protocol.capability_segmented_select],
        None,
        None,
        None,
      )
      match read_event(defaulted) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("an omitted segmented selection should reach session.ready")
      }
      assert_eq(provider.asr_model, "")
      assert_eq(provider.tts_model, "")
      assert_eq(provider.tts_voice, "")
    },
    selections=@gateway.SelectionCatalog::disabled(),
  )
}

///|
async test "hello ignores segmented fields without the capability" {
  let provider = FakeProvider::new()
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_segmented(
        ws,
        [@protocol.capability_audio_in],
        Some("qwen3-asr-flash-realtime"),
        Some("qwen3-tts-flash-realtime"),
        Some("Cherry"),
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("a client without the capability should still connect")
      }
    },
    selections=@gateway.SelectionCatalog::disabled(),
  )
  assert_eq(provider.asr_model, "")
  assert_eq(provider.tts_model, "")
  assert_eq(provider.tts_voice, "")
}

///|
async test "hello rejects a segmented selection with unsafe characters" {
  let provider = FakeProvider::new()
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_segmented(
        ws,
        [@protocol.capability_audio_in, @protocol.capability_segmented_select],
        None,
        None,
        Some("Cherry; rm -rf /"),
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Error(code~, retryable~, ..)) => {
          assert_eq(code, @protocol.ErrorCode::InvalidEvent)
          assert_false(retryable)
        }
        _ => fail("an unsafe segmented selection should be rejected")
      }
    },
    selections=@gateway.SelectionCatalog::disabled(),
  )
  assert_eq(provider.tts_voice, "")
}

///|
async test "segmented pipeline selection keeps tools for a tool-less realtime default" {
  let base = @fs.tmpdir(prefix="majiwari-pipeline-tools-")
  let resolved = @fs.realpath(base) catch { _ => base }
  let provider = FakeProvider::new()
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen-audio-3.1-realtime-plus",
        voices: ["longanqian_v3.1"],
        supports_tools: true,
      },
    ],
    acp_models=[],
    default_model="qwen-audio-3.1-realtime-flash",
    default_voice="longanqian_v3.1",
    default_supports_tools=false,
    voice_pipeline="realtime",
    voice_pipelines=["realtime", "segmented"],
  )
  with_gateway_custom(
    provider,
    @gateway.Workspaces::new(resolved),
    test_backends("acp"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_pipeline(
        ws,
        [
          @protocol.capability_audio_in, @protocol.capability_model_select, @protocol.capability_pipeline_select,
          @protocol.capability_task, @protocol.capability_permission,
        ],
        Some("segmented"),
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(capabilities~, ..)) => {
          assert_true(capabilities.contains(@protocol.capability_task))
          assert_true(capabilities.contains(@protocol.capability_permission))
        }
        _ => fail("a segmented selection should reach session.ready")
      }
    },
    open_backend=fn(_session_id, _backend_id, _workspace, _agent, _model) {
      Ok(FakeBackend::new() as &@ports.BackendPort)
    },
    selections=catalog,
  )
  assert_eq(provider.pipeline, "segmented")
  match provider.tools {
    None => fail("a segmented pipeline must receive the task tools")
    Some(_) => ()
  }
  assert_true(provider.instructions.contains("tools available"))
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
fn goal_id_from(result : String) -> String {
  let parsed = @json.parse(result) catch { _ => panic() }
  match parsed {
    Json::Object(map) =>
      match map.get("goal_id") {
        Some(Json::String(value)) => value
        _ => panic()
      }
    _ => panic()
  }
}

///|
/// `delegate_goal` returns a receipt before any plan exists, then the
/// background planner commits the graph and the tasks run in dependency order.
async test "delegate_goal accepts and plans in the background" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let recorder = TestPlanner::new()
  recorder.plan_replies.push(
    Ok(@ports.Plan::{
      goal_id: "ignored",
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
    }),
  )
  let planner = test_planner_with_plan(recorder)
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"改登录\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    assert_true(provider.tool_results[0].1.contains("accepted"))
    assert_true(provider.tool_results[0].1.contains("planning"))
    let goal_id = goal_id_from(provider.tool_results[0].1)
    assert_true(goal_id.has_prefix("g-"))
    for _ in 0..<80 {
      if backend.submitted.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(backend.submitted[0], "改接口")
    // The join step is blocked until its prerequisite completes, then runs
    // with the upstream result injected.
    for _ in 0..<80 {
      if backend.submitted.length() >= 2 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(backend.submitted.length(), 2)
    assert_true(backend.submitted[1].contains("改页面"))
    assert_eq(recorder.plans.length(), 1)
    assert_eq(recorder.plans[0].goal_id, goal_id)
  })
}

///|
/// When a plan is committed, the model receives one internal note with the
/// numbered steps. It must go through context injection, not a spoken result,
/// and it must not claim the work is done.
async test "plan readiness is injected as context without speaking" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  let recorder = TestPlanner::new()
  recorder.plan_replies.push(
    Ok(@ports.Plan::{
      goal_id: "ignored",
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
    }),
  )
  let planner = test_planner_with_plan(recorder)
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"改登录\"}",
    )
    for _ in 0..<80 {
      if provider.injected_context.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(provider.injected_context.length(), 1)
    let notice = provider.injected_context[0]
    assert_true(notice.contains("计划已就绪"))
    assert_true(notice.contains("共 2 步"))
    assert_true(notice.contains("第 1 步 [s1]"))
    assert_true(notice.contains("第 2 步 [s2]"))
    assert_true(notice.contains("依赖 s1"))
    assert_true(notice.contains("这是计划，不是完成"))
    assert_true(notice.contains("当前可执行"))
    // A context injection must not start a spoken turn.
    assert_eq(provider.background_results.length(), 0)
    backend.gate("t-1").put(())
    backend.gate("t-2").put(())
  })
}

///|
/// A goal that could not be planned still injects a one-step outline, so the
/// model can answer "how many steps" instead of repeating "still planning".
async test "a degraded goal injects a one-step plan" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"查天气\"}",
    )
    for _ in 0..<80 {
      if provider.injected_context.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(provider.injected_context.length(), 1)
    let notice = provider.injected_context[0]
    assert_true(notice.contains("共 1 步"))
    assert_true(notice.contains("planVersion 0"))
    assert_true(notice.contains("这是计划，不是完成"))
    backend.gate("t-1").put(())
  })
}

///|
/// A `realtime.plan-graph` client sees the goal from acceptance: planning with
/// no steps, then a full outline with task ids and dependencies, then step
/// refreshes through the terminal aggregate.
async test "goal.updated reports planning, outline, running, and completion" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let recorder = TestPlanner::new()
  recorder.plan_replies.push(
    Ok(@ports.Plan::{
      goal_id: "ignored",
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
    }),
  )
  let planner = test_planner_with_plan(recorder)
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_plan_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"改登录\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    let goal_id = goal_id_from(provider.tool_results[0].1)
    let mut planning = false
    let mut outline = false
    let mut running = false
    let mut completed = false
    for _ in 0..<200 {
      match read_event(ws) {
        Some(
          @protocol.ServerEvent::GoalUpdated(
            goal_id=event_goal,
            state~,
            plan_version~,
            steps~,
            ..
          ),
        ) =>
          if event_goal == goal_id {
            match state {
              "planning" => {
                planning = true
                assert_eq(steps.length(), 0)
              }
              "planned" | "running" => {
                if !outline {
                  outline = true
                  assert_eq(plan_version, 1)
                  assert_eq(steps.length(), 2)
                  assert_eq(steps[0].step_id, "s1")
                  assert_eq(steps[1].step_id, "s2")
                  assert_true(steps[0].task_id != "")
                  assert_true(steps[1].task_id != "")
                  assert_eq(steps[1].depends_on, ["s1"])
                  assert_eq(steps[1].status, "blocked")
                }
                if state == "running" {
                  running = true
                }
              }
              "completed" => {
                completed = true
                assert_eq(plan_version, 1)
                assert_eq(steps.length(), 2)
                assert_eq(steps[0].status, "completed")
                assert_eq(steps[1].status, "completed")
              }
              _ => ()
            }
          }
        Some(_) => ()
        None => break
      }
      if completed {
        break
      }
    }
    assert_true(planning)
    assert_true(outline)
    assert_true(running)
    assert_true(completed)
  })
}

///|
/// A client that did not negotiate `realtime.plan-graph` keeps the 0.8.0
/// behavior: no `goal.updated` at all, while task progress is unchanged.
async test "an old client never receives goal.updated" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let recorder = TestPlanner::new()
  recorder.plan_replies.push(
    Ok(@ports.Plan::{
      goal_id: "ignored",
      revision: 1,
      steps: [
        { step_id: "s1", instruction: "一步", depends_on: [], target: "", },
      ],
    }),
  )
  let planner = test_planner_with_plan(recorder)
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"改登录\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    for _ in 0..<120 {
      if backend.submitted.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    let mut saw_goal = false
    for _ in 0..<40 {
      match read_event_within(ws, 200) {
        Some(@protocol.ServerEvent::GoalUpdated(..)) => saw_goal = true
        Some(_) => ()
        None => break
      }
    }
    assert_false(saw_goal)
  })
}

///|
/// A one-step fallback is a normal outline with `planVersion` 0, so a client
/// needs no special case for a goal that could not be planned.
async test "a degraded goal emits a one-step outline with planVersion 0" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_plan_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"查一下天气\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    let goal_id = goal_id_from(provider.tool_results[0].1)
    let mut saw_step = false
    for _ in 0..<80 {
      match read_event(ws) {
        Some(
          @protocol.ServerEvent::GoalUpdated(
            goal_id=event_goal,
            state~,
            plan_version~,
            steps~,
            ..
          ),
        ) =>
          if event_goal == goal_id && state != "planning" {
            assert_eq(plan_version, 0)
            assert_eq(steps.length(), 1)
            assert_eq(steps[0].step_id, steps[0].task_id)
            saw_step = true
          }
        Some(_) => ()
        None => break
      }
      if saw_step {
        break
      }
    }
    assert_true(saw_step)
  })
}

///|
/// Without a text model the goal is still accepted and degrades to one task;
/// the outline has a single step and `planVersion` 0.
async test "delegate_goal degrades to one task without a planner" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  with_gateway_backend(provider, Some(backend), async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"查一下天气\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    let goal_id = goal_id_from(provider.tool_results[0].1)
    // Without a planner the receipt must not claim planning started.
    assert_true(provider.tool_results[0].1.contains("running directly"))
    assert_true(!provider.tool_results[0].1.contains("planning"))
    for _ in 0..<80 {
      if backend.submitted.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(backend.submitted, ["查一下天气"])
    provider.push_tool_call(
      "call-2",
      "get_agent_task_status",
      "{\"task_id\":\"" + goal_id + "\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(10)
    }
    let status = provider.tool_results[1].1
    assert_true(status.contains("\"planVersion\":0"))
    assert_true(status.contains("\"stepId\""))
    assert_true(status.contains("\"goal\""))
  })
}

///|
/// Cancelling a goal that is still planning stops it: the late plan is
/// discarded and no task reaches the backend.
async test "cancelling a planning goal discards the late plan" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = @gateway.Planner::new(
    replan=fn(_goal, _plan, _statuses) { Ok(None) },
    plan=async fn(_goal) {
      @async.sleep(300)
      Ok(@ports.Plan::{
        goal_id: "g-1",
        revision: 1,
        steps: [
          {
            step_id: "s1",
            instruction: "不该执行",
            depends_on: [],
            target: "",
          },
        ],
      })
    },
  )
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_plan_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"不要开始\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    let goal_id = goal_id_from(provider.tool_results[0].1)
    provider.push_tool_call(
      "call-2",
      "cancel_agent_task",
      "{\"task_id\":\"" + goal_id + "\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(10)
    }
    assert_true(provider.tool_results[1].1.contains("已取消"))
    let mut saw_cancelled = false
    for _ in 0..<60 {
      match read_event(ws) {
        Some(@protocol.ServerEvent::GoalUpdated(goal_id=event_goal, state~, ..)) =>
          if event_goal == goal_id && state == "cancelled" {
            saw_cancelled = true
          }
        Some(_) => ()
        None => break
      }
      if saw_cancelled {
        break
      }
    }
    assert_true(saw_cancelled)
    @async.sleep(450)
    assert_eq(backend.submitted, [])
    provider.push_tool_call(
      "call-3",
      "get_agent_task_status",
      "{\"task_id\":\"" + goal_id + "\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 3 {
        break
      }
      @async.sleep(10)
    }
    assert_true(provider.tool_results[2].1.contains("cancelled"))
  })
}

///|
/// A goal is queryable while it is still planning: the status tool reports the
/// goal state and an empty outline before any task exists.
async test "a planning goal is visible to the status tool" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = @gateway.Planner::new(
    replan=fn(_goal, _plan, _statuses) { Ok(None) },
    plan=async fn(_goal) {
      @async.sleep(250)
      Ok(@ports.Plan::{
        goal_id: "g-1",
        revision: 1,
        steps: [
          { step_id: "s1", instruction: "一步", depends_on: [], target: "", },
        ],
      })
    },
  )
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"慢慢规划\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    let goal_id = goal_id_from(provider.tool_results[0].1)
    provider.push_tool_call(
      "call-2",
      "get_agent_task_status",
      "{\"task_id\":\"" + goal_id + "\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(10)
    }
    let status = provider.tool_results[1].1
    assert_true(status.contains("\"status\":\"planning\""))
    assert_true(status.contains("\"steps\":[]"))
    for _ in 0..<80 {
      if backend.submitted.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(backend.submitted, ["一步"])
  })
}

///|
/// A no-argument cancel has no task to stop while a goal is still planning, so
/// it must cancel the goal itself. The pump's recheck then discards the late
/// plan instead of executing it.
async test "a no-argument cancel stops a planning goal" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = @gateway.Planner::new(
    replan=fn(_goal, _plan, _statuses) { Ok(None) },
    plan=async fn(_goal) {
      @async.sleep(300)
      Ok(@ports.Plan::{
        goal_id: "g-1",
        revision: 1,
        steps: [
          {
            step_id: "s1",
            instruction: "不该执行",
            depends_on: [],
            target: "",
          },
        ],
      })
    },
  )
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"不要开始\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    let goal_id = goal_id_from(provider.tool_results[0].1)
    provider.push_tool_call("call-2", "cancel_agent_task", "{}")
    for _ in 0..<80 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(10)
    }
    assert_true(provider.tool_results[1].1.contains("已取消"))
    assert_true(provider.tool_results[1].1.contains(goal_id))
    @async.sleep(450)
    assert_eq(backend.submitted, [])
    provider.push_tool_call(
      "call-3",
      "get_agent_task_status",
      "{\"task_id\":\"" + goal_id + "\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 3 {
        break
      }
      @async.sleep(10)
    }
    assert_true(provider.tool_results[2].1.contains("\"status\":\"cancelled\""))
  })
}

///|
/// A planner error degrades the goal to one task through the same admission
/// path as a normal task, so the user still gets work done.
async test "a failed plan degrades the goal to one task" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = @gateway.Planner::new(
    replan=fn(_goal, _plan, _statuses) { Ok(None) },
    plan=fn(_goal) { Err("text model down") },
  )
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"整包执行\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    let goal_id = goal_id_from(provider.tool_results[0].1)
    assert_true(provider.tool_results[0].1.contains("planning"))
    for _ in 0..<80 {
      if backend.submitted.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(backend.submitted, ["整包执行"])
    provider.push_tool_call(
      "call-2",
      "get_agent_task_status",
      "{\"task_id\":\"" + goal_id + "\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(10)
    }
    let status = provider.tool_results[1].1
    assert_true(status.contains("\"planVersion\":0"))
    assert_true(status.contains("\"stepId\""))
  })
}

///|
/// A planner that never returns is bounded by the gateway, so the goal cannot
/// stay in `planning` forever: it degrades to one task.
async test "a timed-out plan degrades the goal to one task" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = @gateway.Planner::new(
    replan=fn(_goal, _plan, _statuses) { Ok(None) },
    plan=async fn(_goal) {
      @async.sleep(400)
      Ok(@ports.Plan::{
        goal_id: "g-1",
        revision: 1,
        steps: [
          { step_id: "s1", instruction: "太慢", depends_on: [], target: "", },
        ],
      })
    },
  )
  with_gateway_backend(provider, Some(backend), planner~, plan_timeout_ms=100, async fn(
    ws,
  ) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"整包执行\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    for _ in 0..<200 {
      if backend.submitted.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(backend.submitted, ["整包执行"])
  })
}

///|
/// A plan that fails graph validation (here a duplicate step id) is rejected
/// atomically and the goal degrades instead of leaving a half-accepted graph.
async test "a rejected plan degrades the goal to one task" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = @gateway.Planner::new(
    replan=fn(_goal, _plan, _statuses) { Ok(None) },
    plan=fn(_goal) {
      Ok(@ports.Plan::{
        goal_id: "g-1",
        revision: 1,
        steps: [
          { step_id: "dup", instruction: "A", depends_on: [], target: "", },
          { step_id: "dup", instruction: "B", depends_on: [], target: "", },
        ],
      })
    },
  )
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"整包执行\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    for _ in 0..<80 {
      if backend.submitted.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(backend.submitted, ["整包执行"])
  })
}

///|
/// Interrupting speech is not cancelling work: a goal in `planning` keeps
/// planning, and its plan still commits and runs.
async test "an interrupt during planning keeps the goal planning" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let planner = @gateway.Planner::new(
    replan=fn(_goal, _plan, _statuses) { Ok(None) },
    plan=async fn(_goal) {
      @async.sleep(400)
      Ok(@ports.Plan::{
        goal_id: "g-1",
        revision: 1,
        steps: [
          { step_id: "s1", instruction: "一步", depends_on: [], target: "", },
        ],
      })
    },
  )
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"慢慢规划\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    let goal_id = goal_id_from(provider.tool_results[0].1)
    send_client(ws, @protocol.ClientEvent::Interrupt)
    provider.push_tool_call(
      "call-2",
      "get_agent_task_status",
      "{\"task_id\":\"" + goal_id + "\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(10)
    }
    assert_true(provider.tool_results[1].1.contains("\"status\":\"planning\""))
    for _ in 0..<200 {
      if backend.submitted.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(backend.submitted, ["一步"])
  })
}

///|
/// One pump serves the session, so plans run one at a time. A later goal stays
/// `planning` while the earlier one is planned, then runs its own plan.
async test "goals are planned one at a time" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  let order : Ref[Array[String]] = Ref([])
  let planner = @gateway.Planner::new(
    replan=fn(_goal, _plan, _statuses) { Ok(None) },
    plan=async fn(goal) {
      order.val.push("start:" + goal.goal_id)
      @async.sleep(300)
      order.val.push("end:" + goal.goal_id)
      Ok(@ports.Plan::{
        goal_id: goal.goal_id,
        revision: 1,
        steps: [
          {
            step_id: "s1",
            instruction: goal.instruction,
            depends_on: [],
            target: "",
          },
        ],
      })
    },
  )
  with_gateway_backend(provider, Some(backend), planner~, async fn(ws) {
    hello_with_task_graph(ws)
    let _ = read_event(ws)
    provider.push_tool_call(
      "call-1", "delegate_goal", "{\"instruction\":\"第一件事\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 1 {
        break
      }
      @async.sleep(10)
    }
    provider.push_tool_call(
      "call-2", "delegate_goal", "{\"instruction\":\"第二件事\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 2 {
        break
      }
      @async.sleep(10)
    }
    let second_goal = goal_id_from(provider.tool_results[1].1)
    provider.push_tool_call(
      "call-3",
      "get_agent_task_status",
      "{\"task_id\":\"" + second_goal + "\"}",
    )
    for _ in 0..<80 {
      if provider.tool_results.length() >= 3 {
        break
      }
      @async.sleep(10)
    }
    assert_true(provider.tool_results[2].1.contains("\"status\":\"planning\""))
    for _ in 0..<200 {
      if backend.submitted.length() >= 2 {
        break
      }
      @async.sleep(10)
    }
    assert_eq(backend.submitted, ["第一件事", "第二件事"])
    assert_eq(order.val, ["start:g-1", "end:g-1", "start:g-2", "end:g-2"])
  })
}

///|
/// When even the single-step fallback cannot get an admission slot, the goal
/// is marked failed and the user is told why through the failure announcement
/// path instead of the goal disappearing silently.
async test "a degraded goal without a slot is announced as failed" {
  let provider = FakeProvider::new()
  let backend = FakeBackend::new()
  backend.hold = true
  with_gateway_backend(
    provider,
    Some(backend),
    max_running_tasks=1,
    max_tasks_per_session=1,
    async fn(ws) {
      hello_with_task_graph(ws)
      let _ = read_event(ws)
      provider.push_tool_call(
        "call-1", "delegate_task", "{\"instruction\":\"占用名额\"}",
      )
      for _ in 0..<80 {
        if provider.tool_results.length() >= 1 {
          break
        }
        @async.sleep(10)
      }
      // Let the only runner take the first task and block on its gate, so the
      // next task occupies the last admission slot.
      @async.sleep(80)
      provider.push_tool_call(
        "call-2", "delegate_task", "{\"instruction\":\"排满队列\"}",
      )
      for _ in 0..<80 {
        if provider.tool_results.length() >= 2 {
          break
        }
        @async.sleep(10)
      }
      provider.push_tool_call(
        "call-3", "delegate_goal", "{\"instruction\":\"挤不进去\"}",
      )
      for _ in 0..<80 {
        if provider.tool_results.length() >= 3 {
          break
        }
        @async.sleep(10)
      }
      let goal_id = goal_id_from(provider.tool_results[2].1)
      for _ in 0..<120 {
        if provider.background_results.length() >= 1 {
          break
        }
        @async.sleep(10)
      }
      assert_true(provider.background_results.length() >= 1)
      assert_true(provider.background_results[0].contains("无法开始执行"))
      provider.push_tool_call(
        "call-4",
        "get_agent_task_status",
        "{\"task_id\":\"" + goal_id + "\"}",
      )
      for _ in 0..<80 {
        if provider.tool_results.length() >= 4 {
          break
        }
        @async.sleep(10)
      }
      assert_true(provider.tool_results[3].1.contains("\"status\":\"failed\""))
      // Release the held tasks so the session can shut down cleanly.
      backend.gate("t-1").put(())
      backend.gate("t-2").put(())
    },
  )
}

///|
async test "a tool-less session registers no tools and negotiates no task capabilities" {
  let base = @fs.tmpdir(prefix="majiwari-toolless-")
  let resolved = @fs.realpath(base) catch { _ => base }
  let provider = FakeProvider::new()
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen-audio-3.1-realtime-plus",
        voices: ["longanqian_v3.1"],
        supports_tools: true,
      },
    ],
    acp_models=[],
    // The process default is tool-less and is not advertised in the catalogue.
    // A client without a per-session override therefore lands in pure voice
    // mode even though the backend is acp.
    default_model="qwen-audio-3.1-realtime-flash",
    default_voice="longanqian_v3.1",
    default_supports_tools=false,
  )
  with_gateway_custom(
    provider,
    @gateway.Workspaces::new(resolved),
    test_backends("acp"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_select(
        ws,
        [
          @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_model_select,
          @protocol.capability_task, @protocol.capability_task_graph, @protocol.capability_plan_graph,
          @protocol.capability_permission, "future.capability",
        ],
        None,
        None,
        None,
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(capabilities~, ..)) => {
          assert_true(capabilities.contains(@protocol.capability_audio_in))
          assert_true(capabilities.contains(@protocol.capability_model_select))
          assert_false(capabilities.contains(@protocol.capability_task))
          assert_false(capabilities.contains(@protocol.capability_task_graph))
          assert_false(capabilities.contains(@protocol.capability_plan_graph))
          assert_false(capabilities.contains(@protocol.capability_permission))
          // Unknown capabilities degrade instead of crashing the handshake.
          assert_false(capabilities.contains("future.capability"))
        }
        _ => fail("a tool-less session must still reach session.ready")
      }
    },
    open_backend=fn(_session_id, _backend_id, _workspace, _agent, _model) {
      Ok(FakeBackend::new() as &@ports.BackendPort)
    },
    selections=catalog,
  )
  // With no tool registered the model cannot emit a call, and the session
  // prompt is the voice-only one.
  match provider.tools {
    None => ()
    Some(_) => fail("a tool-less model must not receive task tools")
  }
  assert_eq(provider.instructions, "test profile: voice only")
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "a client without model_select keeps the tool-less default gated" {
  let base = @fs.tmpdir(prefix="majiwari-toolless-old-")
  let resolved = @fs.realpath(base) catch { _ => base }
  let provider = FakeProvider::new()
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen-audio-3.1-realtime-plus",
        voices: ["longanqian_v3.1"],
        supports_tools: true,
      },
    ],
    acp_models=[],
    // A client that does not declare `model_select` cannot pick a model: it
    // inherits the tool-less process default and stays in pure voice mode
    // even though an agent backend is configured.
    default_model="qwen-audio-3.1-realtime-flash",
    default_voice="longanqian_v3.1",
    default_supports_tools=false,
  )
  with_gateway_custom(
    provider,
    @gateway.Workspaces::new(resolved),
    test_backends("acp"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_select(
        ws,
        [
          @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_task,
          @protocol.capability_task_graph, @protocol.capability_plan_graph, @protocol.capability_permission,
        ],
        None,
        None,
        None,
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(capabilities~, ..)) => {
          assert_true(capabilities.contains(@protocol.capability_audio_in))
          assert_false(capabilities.contains(@protocol.capability_model_select))
          assert_false(capabilities.contains(@protocol.capability_task))
          assert_false(capabilities.contains(@protocol.capability_task_graph))
          assert_false(capabilities.contains(@protocol.capability_plan_graph))
          assert_false(capabilities.contains(@protocol.capability_permission))
        }
        _ => fail("a tool-less default must still reach session.ready")
      }
    },
    open_backend=fn(_session_id, _backend_id, _workspace, _agent, _model) {
      Ok(FakeBackend::new() as &@ports.BackendPort)
    },
    selections=catalog,
  )
  // A backend is configured, but the tool-less default registers no tools.
  assert_eq(provider.instructions, "test profile: voice only")
  match provider.tools {
    None => ()
    Some(_) => fail("a tool-less default must not register task tools")
  }
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "per-session tool-capable model keeps tools and capabilities" {
  let base = @fs.tmpdir(prefix="majiwari-model-gate-")
  let resolved = @fs.realpath(base) catch { _ => base }
  let provider = FakeProvider::new()
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[
      {
        id: "qwen-audio-3.1-realtime-plus",
        voices: ["longanqian_v3.1"],
        supports_tools: true,
      },
    ],
    acp_models=[],
    default_model="qwen-audio-3.1-realtime-flash",
    default_voice="longanqian_v3.1",
    default_supports_tools=false,
  )
  with_gateway_custom(
    provider,
    @gateway.Workspaces::new(resolved),
    test_backends("acp"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_select(
        ws,
        [
          @protocol.capability_audio_in, @protocol.capability_model_select, @protocol.capability_task,
          @protocol.capability_task_graph, @protocol.capability_plan_graph, @protocol.capability_permission,
        ],
        Some("qwen-audio-3.1-realtime-plus"),
        Some("longanqian_v3.1"),
        None,
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(capabilities~, ..)) => {
          assert_true(capabilities.contains(@protocol.capability_task))
          assert_true(capabilities.contains(@protocol.capability_task_graph))
          assert_true(capabilities.contains(@protocol.capability_plan_graph))
          assert_true(capabilities.contains(@protocol.capability_permission))
        }
        _ => fail("a tool-capable selection must reach session.ready")
      }
    },
    open_backend=fn(_session_id, _backend_id, _workspace, _agent, _model) {
      Ok(FakeBackend::new() as &@ports.BackendPort)
    },
    selections=catalog,
  )
  match provider.tools {
    None => fail("a tool-capable model must receive the task tools")
    Some(_) => ()
  }
  assert_true(provider.instructions.contains("tools available"))
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
/// A session that requests no agent model still gets the deployment default,
/// never the agent CLI's own (often rate-limited) default.
async test "an unselected agent model falls back to the deployment default" {
  let provider = FakeProvider::new()
  let seen : Array[String] = []
  let factory : @gateway.BackendFactory = fn(
    _session_id,
    _backend_id,
    _workspace,
    _agent,
    model,
  ) {
    seen.push(model)
    Ok(FakeBackend::new() as &@ports.BackendPort)
  }
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[],
    acp_models=["opencode/free"],
    default_acp_model="opencode/free",
  )
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_select(
        ws,
        [
          @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_model_select,
        ],
        None,
        None,
        None,
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("the session should become ready")
      }
    },
    open_backend=factory,
    selections=catalog,
  )
  assert_eq(seen, ["opencode/free"])
}

///|
/// An explicit per-session agent model still wins over the deployment default.
async test "an explicit agent model overrides the deployment default" {
  let provider = FakeProvider::new()
  let seen : Array[String] = []
  let factory : @gateway.BackendFactory = fn(
    _session_id,
    _backend_id,
    _workspace,
    _agent,
    model,
  ) {
    seen.push(model)
    Ok(FakeBackend::new() as &@ports.BackendPort)
  }
  let catalog = @gateway.SelectionCatalog::new(
    realtime_models=[],
    acp_models=["opencode/free", "opencode/pick"],
    default_acp_model="opencode/free",
  )
  with_gateway_custom(
    provider,
    @gateway.Workspaces::disabled(),
    test_backends("none"),
    "",
    async fn(port) {
      let ws = @websocket.connect("ws://127.0.0.1:\{port}/api/realtime")
      defer ws.close()
      hello_select(
        ws,
        [
          @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_model_select,
        ],
        None,
        None,
        Some("opencode/pick"),
      )
      match read_event(ws) {
        Some(@protocol.ServerEvent::Ready(..)) => ()
        _ => fail("the session should become ready")
      }
    },
    open_backend=factory,
    selections=catalog,
  )
  assert_eq(seen, ["opencode/pick"])
}
