///|
/// The receipt envelope belongs to the framework: it carries the
/// machine-readable state. The sentence the model reads back is the
/// application layer's, and is locked by `app/profile_test.mbt`.
test "a task receipt carries the accepted state" {
  let profile = TestProfile::new()
  let running = tool_accepted(
    profile as &@ports.ApplicationProfile,
    "t-1",
    false,
  )
  let parsed = @json.parse(running) catch { _ => panic() }
  let root = match parsed {
    Json::Object(root) => root
    _ => panic()
  }
  assert_eq(root.get("status"), Some(Json::string("accepted")))
  assert_eq(root.get("task_id"), Some(Json::string("t-1")))
}

///|
/// The plan receipt follows the projection: it lists the task id every step
/// became, so the model can point back at a step.
test "a plan receipt lists the task id of every step" {
  let profile = TestProfile::new()
  let root : @livesched.ProjectedTask = {
    task_id: "t-1",
    step_id: "a",
    instruction: "A",
    depends_on: [],
    target: "",
    skip: false,
  }
  let join : @livesched.ProjectedTask = {
    task_id: "t-2",
    step_id: "b",
    instruction: "B",
    depends_on: ["t-1"],
    target: "",
    skip: false,
  }
  let immediate = tool_plan_accepted(
    profile as &@ports.ApplicationProfile,
    "g-1",
    [root],
  )
  let parsed = @json.parse(immediate) catch { _ => panic() }
  let object = match parsed {
    Json::Object(root) => root
    _ => panic()
  }
  assert_eq(object.get("status"), Some(Json::string("accepted")))
  assert_eq(object.get("goal_id"), Some(Json::string("g-1")))
  let tasks = match object.get("tasks") {
    Some(Json::Array(tasks)) => tasks
    _ => panic()
  }
  assert_eq(tasks.length(), 1)
  let first = match tasks[0] {
    Json::Object(task) => task
    _ => panic()
  }
  assert_eq(first.get("step_id"), Some(Json::string("a")))
  assert_eq(first.get("task_id"), Some(Json::string("t-1")))
  let waiting = tool_plan_accepted(
    profile as &@ports.ApplicationProfile,
    "g-1",
    [root, join],
  )
  assert_true(waiting.contains("accepted"))
}

///|
fn tool_name(tool : Json) -> String {
  let parsed = @json.parse(tool.stringify()) catch { _ => panic() }
  match parsed {
    Json::Object(root) =>
      match root.get("function") {
        Some(Json::Object(function)) =>
          match function.get("name") {
            Some(Json::String(name)) => name
            _ => panic()
          }
        _ => panic()
      }
    _ => panic()
  }
}

///|
/// The application layer decides which capabilities exist and what they are
/// called; the framework registers only what it can serve in this session.
test "the session tool list follows the application layer" {
  let profile = TestProfile::new()
  let without_planner : Array[String] = []
  for tool in session_tools(profile as &@ports.ApplicationProfile, true, false) {
    without_planner.push(tool_name(tool))
  }
  assert_eq(without_planner, [
    "delegate_goal", "get_agent_task_status", "cancel_agent_task",
  ])
  let with_planner : Array[String] = []
  for tool in session_tools(profile as &@ports.ApplicationProfile, true, true) {
    with_planner.push(tool_name(tool))
  }
  assert_eq(with_planner, [
    "delegate_goal", "get_agent_task_status", "cancel_agent_task", "submit_plan",
  ])
  // Without a backend no capability can run, so nothing is registered at all.
  let without_backend : Array[String] = []
  for tool in session_tools(profile as &@ports.ApplicationProfile, false, true) {
    without_backend.push(tool_name(tool))
  }
  assert_eq(without_backend, [])
}

///|
/// The framework routes by capability, not by a fixed name: an application
/// layer that renames every tool is registered under the new names.
test "a renamed tool is registered under its new name" {
  let profile = TestProfile::new(prefix="x_")
  let names : Array[String] = []
  for tool in session_tools(profile as &@ports.ApplicationProfile, true, true) {
    names.push(tool_name(tool))
  }
  assert_eq(names, [
    "x_delegate_goal", "x_get_agent_task_status", "x_cancel_agent_task", "x_submit_plan",
  ])
  // The name the model calls is mapped back to the same capability, so the
  // routing does not depend on the name the application layer picked.
  let injected : &@ports.ApplicationProfile = profile
    as &@ports.ApplicationProfile
  assert_eq(
    injected.tool_of("x_delegate_goal"),
    Some(@ports.TaskTool::DelegateGoal),
  )
  assert_eq(
    injected.tool_of("x_submit_plan"),
    Some(@ports.TaskTool::SubmitPlan),
  )
  assert_eq(injected.tool_of("delegate_goal"), None)
}

///|
test "delegate_goal arguments take only the goal instruction" {
  let parameters = tool_parameters(@ports.TaskTool::DelegateGoal)
  let parsed = @json.parse(parameters.stringify()) catch { _ => panic() }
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
  assert_true(properties.contains("instruction"))
  assert_false(properties.contains("goal_id"))
  assert_false(properties.contains("depends_on"))
  assert_false(properties.contains("steps"))
}

///|
/// A terminal goal snapshot must survive a full outbound queue: the gateway
/// parks it and the writer flushes it once a slot frees, instead of dropping
/// the last snapshot the client will ever see for that goal.
async test "a terminal goal snapshot survives a full outbound queue" {
  let outbound : @aqueue.Queue[@protocol.ServerEvent?] = @aqueue.Queue(
    kind=Blocking(1),
  )
  let profile = TestProfile::new()
  let flow : SessionFlow = {
    outbound,
    session_id: "s-1",
    sched: @livesched.Scheduler::new(
      "s-1",
      4,
      false,
      profile as &@ports.ApplicationProfile,
    ),
    task_graph: true,
    plan_graph: true,
    planner: Planner::single(),
    profile: profile as &@ports.ApplicationProfile,
    router: None,
    plan_jobs: @aqueue.Queue(kind=Unbounded),
    task_seq: Ref(0),
    plan_timeout_ms: 1000,
    pending_goals: Ref(Map([])),
  }
  let filler = @protocol.ServerEvent::TranscriptFinal(
    session_id="s-1",
    role="assistant",
    text="filler",
  )
  outbound.put(Some(filler))
  let terminal = @protocol.ServerEvent::GoalUpdated(
    session_id="s-1",
    goal_id="g-1",
    state="completed",
    text="目标",
    plan_version=1,
    steps=[],
  )
  @livesched.EventSink::emit(flow, terminal)
  // The queue is still full, so the snapshot waits in its slot rather than
  // being dropped or blocking the caller.
  assert_eq(flow.pending_goals.val.get("g-1"), Some(terminal))
  let first = outbound.try_get() catch { _ => None }
  assert_eq(first, Some(Some(filler)))
  // This is what `writer_pump` does after freeing a slot.
  flush_pending_goals(flow.pending_goals, outbound)
  assert_true(flow.pending_goals.val.is_empty())
  let second = outbound.try_get() catch { _ => None }
  assert_eq(second, Some(Some(terminal)))
}

///|
/// Two snapshots of one goal that both miss a full queue must not pile up: the
/// second replaces the first under the same goal id, so the slot count stays
/// at one and the writer later sends only the freshest state.
async test "a repeated full-queue goal snapshot replaces the parked one" {
  let outbound : @aqueue.Queue[@protocol.ServerEvent?] = @aqueue.Queue(
    kind=Blocking(1),
  )
  let profile = TestProfile::new()
  let flow : SessionFlow = {
    outbound,
    session_id: "s-1",
    sched: @livesched.Scheduler::new(
      "s-1",
      4,
      false,
      profile as &@ports.ApplicationProfile,
    ),
    task_graph: true,
    plan_graph: true,
    planner: Planner::single(),
    profile: profile as &@ports.ApplicationProfile,
    router: None,
    plan_jobs: @aqueue.Queue(kind=Unbounded),
    task_seq: Ref(0),
    plan_timeout_ms: 1000,
    pending_goals: Ref(Map([])),
  }
  let filler = @protocol.ServerEvent::TranscriptFinal(
    session_id="s-1",
    role="assistant",
    text="filler",
  )
  outbound.put(Some(filler))
  let first = @protocol.ServerEvent::GoalUpdated(
    session_id="s-1",
    goal_id="g-1",
    state="running",
    text="第一步",
    plan_version=1,
    steps=[],
  )
  let latest = @protocol.ServerEvent::GoalUpdated(
    session_id="s-1",
    goal_id="g-1",
    state="completed",
    text="第二步",
    plan_version=1,
    steps=[],
  )
  @livesched.EventSink::emit(flow, first)
  @livesched.EventSink::emit(flow, latest)
  let mut slot_count = 0
  for _ in flow.pending_goals.val {
    slot_count += 1
  }
  assert_eq(slot_count, 1)
  assert_eq(flow.pending_goals.val.get("g-1"), Some(latest))
  // The full queue itself was never touched by the two failed puts.
  let head = outbound.try_get() catch { _ => None }
  assert_eq(head, Some(Some(filler)))
  let empty = outbound.try_get() catch { _ => None }
  assert_eq(empty, None)
}

///|
/// `drain_outbound` frees slots without the writer consuming an item, so it
/// must flush parked goal snapshots itself; otherwise a quiet session would
/// leave the last snapshot waiting behind an already-drained queue.
async test "drain_outbound flushes parked goal snapshots into freed slots" {
  let outbound : @aqueue.Queue[@protocol.ServerEvent?] = @aqueue.Queue(
    kind=Blocking(1),
  )
  let pending_goals : Ref[Map[String, @protocol.ServerEvent]] = Ref(Map([]))
  let speech = @protocol.ServerEvent::TranscriptFinal(
    session_id="s-1",
    role="assistant",
    text="cancelled speech",
  )
  outbound.put(Some(speech))
  let snapshot = @protocol.ServerEvent::GoalUpdated(
    session_id="s-1",
    goal_id="g-1",
    state="completed",
    text="目标",
    plan_version=1,
    steps=[],
  )
  pending_goals.val.set("g-1", snapshot)
  drain_outbound(outbound, pending_goals)
  // The dropped speech freed the only slot and the parked snapshot took it.
  assert_true(pending_goals.val.is_empty())
  let flushed = outbound.try_get() catch { _ => None }
  assert_eq(flushed, Some(Some(snapshot)))
}

///|
/// A provider double that records only the count of writes, never their
/// payload. Used to verify the session proxy counters at the wrapper boundary.
struct MetricProbe {
  background_results : Ref[Array[String]]
  context_notes : Ref[Array[String]]
  tool_outputs : Ref[Array[String]]
}

///|
fn MetricProbe::new() -> MetricProbe {
  {
    background_results: Ref([]),
    context_notes: Ref([]),
    tool_outputs: Ref([]),
  }
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn send_audio(
  _self,
  _data,
) {

}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn send_text(_self, _text) {

}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn interrupt(_self) {

}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn close(_self) {

}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn next_event(_self) {
  None
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn send_tool_result(
  self,
  _call_id,
  output,
  _continue_turn,
) {
  self.tool_outputs.val.push(output)
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn send_background_result(
  self,
  text,
) {
  self.background_results.val.push(text)
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn inject_context(
  self,
  text,
) {
  self.context_notes.val.push(text)
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn input_sample_rate(
  _self,
) {
  16000
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn output_sample_rate(
  _self,
) {
  24000
}

///|
pub impl @ports.RealtimeProvider for MetricProbe with fn capability(_self) {
  // Only the counters matter here; the declaration mirrors a realtime voice
  // model so a pipeline choice would treat the probe as one.
  {
    direction: @ports.Direction::Duplex,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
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
/// Every write to the model is counted exactly once, and the character count
/// is a size proxy explicitly not named tokens.
async test "session metrics count context, speech and tool outputs" {
  let probe = MetricProbe::new()
  let metrics = Ref(SessionMetrics::new())
  let counted = CountingProvider::{
    inner: probe as &@ports.RealtimeProvider,
    metrics,
  }
  let provider = counted as &@ports.RealtimeProvider
  provider.inject_context("plan note")
  provider.send_background_result("result")
  provider.send_tool_result("call-1", "ok", true)
  // Audio is media and user text is not a gateway injection: neither counted.
  provider.send_audio("ZGF0YQ==")
  provider.send_text("user question")
  assert_eq(metrics.val.context_injections, 1)
  assert_eq(metrics.val.spoken_announcements, 1)
  assert_eq(metrics.val.tool_outputs, 1)
  assert_eq(
    metrics.val.injected_chars,
    "plan note".length() + "result".length() + "ok".length(),
  )
  let json = metrics.val.to_json().stringify()
  assert_false(json.to_lower().contains("token"))
  assert_true(json.contains("injectedChars"))
}

///|
/// The announcer merges same-kind notes before writing to the model, so a
/// burst of progress costs one counted announcement, not one per note.
async test "merged progress counts as one spoken announcement" {
  let probe = MetricProbe::new()
  let metrics = Ref(SessionMetrics::new())
  let counted = CountingProvider::{
    inner: probe as &@ports.RealtimeProvider,
    metrics,
  }
  let profile = TestProfile::new()
  let sched = @livesched.Scheduler::new(
    "s-1",
    4,
    true,
    profile as &@ports.ApplicationProfile,
  )
  for text in ["p-1", "p-2", "p-3"] {
    sched.announcements.put(
      Some({ kind: @ports.AnnouncementKind::Progress, text, }),
    )
  }
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Result, text: "done", }),
  )
  sched.announcements.put(None)
  sched.announcer(counted as &@ports.RealtimeProvider)
  assert_eq(probe.background_results.val.length(), 2)
  assert_eq(metrics.val.spoken_announcements, 2)
  assert_eq(metrics.val.context_injections, 0)
}

///|
/// The gateway announcer pump splits typed announcements: a plan is injected
/// as context without starting a response, while progress and result are
/// presented through the presenter and reach the provider as background
/// results, with the same counting as before.
async test "announcer pump sends plan context and presents announcements" {
  let probe = MetricProbe::new()
  let metrics = Ref(SessionMetrics::new())
  let counted = CountingProvider::{
    inner: probe as &@ports.RealtimeProvider,
    metrics,
  }
  let output = @presentation.BuiltinRealtimeOutput::new(
    counted as &@ports.RealtimeProvider,
  )
  let presenter = @presentation.OutputPresenter::new("s-1")
  let profile = TestProfile::new()
  let outbound : @aqueue.Queue[@protocol.ServerEvent?] = @aqueue.Queue(
    kind=Blocking(4),
  )
  let flow : SessionFlow = {
    outbound,
    session_id: "s-1",
    sched: @livesched.Scheduler::new(
      "s-1",
      4,
      false,
      profile as &@ports.ApplicationProfile,
      expose_goals=false,
    ),
    task_graph: false,
    plan_graph: false,
    planner: Planner::single(),
    profile: profile as &@ports.ApplicationProfile,
    router: None,
    plan_jobs: @aqueue.Queue(kind=Unbounded),
    task_seq: Ref(0),
    plan_timeout_ms: 1000,
    pending_goals: Ref(Map([])),
  }
  flow.sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Progress, text: "p-1", }),
  )
  flow.sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Progress, text: "p-2", }),
  )
  flow.sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Result, text: "done", }),
  )
  flow.sched.announce_plan("plan text")
  flow.sched.announcements.put(None)
  announcer_pump(flow, counted as &@ports.RealtimeProvider, presenter, output)
  assert_eq(probe.context_notes.val, ["plan text"])
  assert_eq(probe.background_results.val.length(), 2)
  assert_true(probe.background_results.val[0].contains("p-1"))
  assert_true(probe.background_results.val[0].contains("p-2"))
  assert_eq(probe.background_results.val[1], "done")
  assert_eq(metrics.val.context_injections, 1)
  assert_eq(metrics.val.spoken_announcements, 2)
  assert_eq(presenter.active_stream(), Some(output.stream_id()))
  assert_eq(outbound.try_get() catch { _ => None }, None)
}

///|
/// `target` is a model-tool parameter, not a northbound capability: it is
/// optional in the schema and the tool reader keeps it for the gateway to
/// validate against the agent catalog.
test "submit_plan arguments expose an optional target and parses it" {
  let parameters = tool_parameters(@ports.TaskTool::SubmitPlan)
  let parsed = @json.parse(parameters.stringify()) catch { _ => panic() }
  let parameters = match parsed {
    Json::Object(p) => p
    _ => panic()
  }
  let required = match parameters.get("required") {
    Some(Json::Array(items)) => items
    _ => panic()
  }
  assert_false(required.contains(Json::string("target")))
  let steps = match parameters.get("properties") {
    Some(Json::Object(props)) =>
      match props.get("steps") {
        Some(Json::Object(s)) => s
        _ => panic()
      }
    _ => panic()
  }
  let item = match steps.get("items") {
    Some(Json::Object(i)) => i
    _ => panic()
  }
  let item_props = match item.get("properties") {
    Some(Json::Object(p)) => p
    _ => panic()
  }
  assert_true(item_props.contains("target"))
  let arguments = "{\"instruction\":\"goal\",\"steps\":[{\"step_id\":\"s1\",\"instruction\":\"A\",\"depends_on\":[],\"target\":\"opencode\"},{\"step_id\":\"s2\",\"instruction\":\"B\",\"depends_on\":[\"s1\"]}]}"
  match tool_submit_plan(arguments, "g-1") {
    Err(message) => fail("a targeted plan must parse: " + message)
    Ok((instruction, plan)) => {
      assert_eq(instruction, "goal")
      assert_eq(plan.steps[0].target, "opencode")
      assert_eq(plan.steps[1].target, "")
    }
  }
}

///|
/// A scripted provider double that replays forwarded events and then closes.
struct TranscriptProbe {
  events : @aqueue.Queue[@ports.RealtimeEvent?]
}

///|
async fn TranscriptProbe::new(
  events : Array[@ports.RealtimeEvent],
) -> TranscriptProbe {
  let queue : @aqueue.Queue[@ports.RealtimeEvent?] = @aqueue.Queue(
    kind=Unbounded,
  )
  for event in events {
    queue.put(Some(event))
  }
  queue.put(None)
  { events: queue, }
}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn send_audio(
  _self,
  _data,
) {

}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn send_text(
  _self,
  _text,
) {

}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn interrupt(_self) {

}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn close(_self) {

}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn next_event(self) {
  self.events.get()
}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn send_tool_result(
  _self,
  _call_id,
  _output,
  _continue_turn,
) {

}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn send_background_result(
  _self,
  _text,
) {

}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn inject_context(
  _self,
  _text,
) {

}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn input_sample_rate(
  _self,
) {
  16000
}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn output_sample_rate(
  _self,
) {
  24000
}

///|
pub impl @ports.RealtimeProvider for TranscriptProbe with fn capability(_self) {
  {
    direction: @ports.Direction::Duplex,
    modality: @ports.Modality::Voice,
    streaming: { enabled: true, incremental: true, },
    tools: false,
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
/// The provider pump feeds transcript partials and finals through livesched's
/// semantic entry before forwarding the unchanged northbound events in order.
async test "provider_pump feeds transcripts through livesched and forwards them unchanged" {
  let partial = @protocol.ServerEvent::TranscriptPartial(
    session_id="s-1",
    role="user",
    text="你好",
  )
  let final_event = @protocol.ServerEvent::TranscriptFinal(
    session_id="s-1",
    role="user",
    text="你好世界",
  )
  let probe = TranscriptProbe::new([
    @ports.RealtimeEvent::Forward(event=partial),
    @ports.RealtimeEvent::Forward(event=final_event),
  ])
  let provider = probe as &@ports.RealtimeProvider
  let output = @presentation.BuiltinRealtimeOutput::new(provider)
  let presenter = @presentation.OutputPresenter::new("s-1")
  let profile = TestProfile::new()
  let outbound : @aqueue.Queue[@protocol.ServerEvent?] = @aqueue.Queue(
    kind=Blocking(8),
  )
  let flow : SessionFlow = {
    outbound,
    session_id: "s-1",
    sched: @livesched.Scheduler::new(
      "s-1",
      4,
      false,
      profile as &@ports.ApplicationProfile,
    ),
    task_graph: false,
    plan_graph: false,
    planner: Planner::single(),
    profile: profile as &@ports.ApplicationProfile,
    router: None,
    plan_jobs: @aqueue.Queue(kind=Unbounded),
    task_seq: Ref(0),
    plan_timeout_ms: 1000,
    pending_goals: Ref(Map([])),
  }
  provider_pump(provider, flow, Ref(true), None, presenter, output)
  let state = flow.sched.semantic_state()
  assert_eq(state.current_turn, 1)
  assert_eq(state.finalized_turns, 1)
  assert_eq(state.phase, @livesched.SemanticTurnPhase::Final)
  assert_eq(state.final_text, "你好世界")
  match state.latest {
    Some(event) => {
      assert_eq(event.text, "你好世界")
      assert_eq(event.is_final, true)
      assert_eq(event.role, "user")
      assert_eq(event.modality, @ports.Modality::Voice)
      assert_eq(event.stream_id, "s-1")
    }
    None => fail("the transcript must reach the semantic entry")
  }
  // The northbound events keep the existing shape produced by the
  // presentation mapping (which defaults role to "assistant").
  let first = outbound.try_get() catch { _ => None }
  assert_eq(
    first,
    Some(
      Some(
        @protocol.ServerEvent::TranscriptPartial(
          session_id="s-1",
          role="assistant",
          text="你好",
        ),
      ),
    ),
  )
  let second = outbound.try_get() catch { _ => None }
  assert_eq(
    second,
    Some(
      Some(
        @protocol.ServerEvent::TranscriptFinal(
          session_id="s-1",
          role="assistant",
          text="你好世界",
        ),
      ),
    ),
  )
  let sentinel = outbound.try_get() catch { _ => None }
  assert_eq(sentinel, Some(None))
}
