///|
test "hello round trip" {
  let event = @protocol.ClientEvent::Hello(
    request_id="c-1",
    protocol_version=@protocol.protocol_version,
    capabilities=[@protocol.capability_audio_in, @protocol.capability_audio_out],
    backend="acp",
    workspace="/work/project",
    agent="",
    realtime_model=None,
    realtime_voice=None,
    acp_model=None,
    voice_pipeline=None,
    asr_model=None,
    tts_model=None,
    tts_voice=None,
  )
  let decoded = @protocol.decode_client_event(
    @protocol.encode_client_event_string(event),
  )
  assert_eq(decoded, Some(event))
}

///|
test "hello with a selected agent round trips" {
  let event = @protocol.ClientEvent::Hello(
    request_id="c-2",
    protocol_version=@protocol.protocol_version,
    capabilities=[@protocol.capability_agent_select],
    backend="acp",
    workspace="/work/project",
    agent="codebuddy",
    realtime_model=None,
    realtime_voice=None,
    acp_model=None,
    voice_pipeline=None,
    asr_model=None,
    tts_model=None,
    tts_voice=None,
  )
  let wire = @protocol.encode_client_event(event)
  let sent = match wire {
    @json.Json::Object(map) => map.get("agent")
    _ => None
  }
  assert_eq(sent, Some(@json.Json::string("codebuddy")))
  let decoded = @protocol.decode_client_event(wire.stringify())
  assert_eq(decoded, Some(event))
}

///|
test "hello without backend or workspace decodes as defaults" {
  let decoded = @protocol.decode_client_event(
    "{\"type\":\"session.hello\",\"requestId\":\"c-1\",\"protocolVersion\":\"0.6.4\",\"capabilities\":[]}",
  )
  assert_eq(
    decoded,
    Some(
      @protocol.ClientEvent::Hello(
        request_id="c-1",
        protocol_version="0.6.4",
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
    ),
  )
}

///|
test "hello with all model selections round trips" {
  let event = @protocol.ClientEvent::Hello(
    request_id="c-3",
    protocol_version=@protocol.protocol_version,
    capabilities=[@protocol.capability_model_select],
    backend="acp",
    workspace="",
    agent="",
    realtime_model=Some("qwen-audio-3.1-realtime-plus"),
    realtime_voice=Some("longanqian_v3.1"),
    acp_model=Some("opencode/deepseek-v4.1-flash-free"),
    voice_pipeline=Some("segmented"),
    asr_model=None,
    tts_model=None,
    tts_voice=None,
  )
  let wire = @protocol.encode_client_event(event)
  match wire {
    @json.Json::Object(map) => {
      assert_eq(
        map.get("realtimeModel"),
        Some(@json.Json::string("qwen-audio-3.1-realtime-plus")),
      )
      assert_eq(
        map.get("realtimeVoice"),
        Some(@json.Json::string("longanqian_v3.1")),
      )
      assert_eq(
        map.get("acpModel"),
        Some(@json.Json::string("opencode/deepseek-v4.1-flash-free")),
      )
      assert_eq(map.get("voicePipeline"), Some(@json.Json::string("segmented")))
    }
    _ => fail("hello must be an object")
  }
  let decoded = @protocol.decode_client_event(wire.stringify())
  assert_eq(decoded, Some(event))
}

///|
test "hello without model selections omits the keys and decodes as None" {
  let event = @protocol.ClientEvent::Hello(
    request_id="c-4",
    protocol_version=@protocol.protocol_version,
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
  )
  let wire = @protocol.encode_client_event_string(event)
  assert_false(wire.contains("realtimeModel"))
  assert_false(wire.contains("realtimeVoice"))
  assert_false(wire.contains("acpModel"))
  assert_false(wire.contains("voicePipeline"))
  assert_eq(@protocol.decode_client_event(wire), Some(event))
}

///|
test "hello with empty model fields normalizes to None" {
  let raw = "{\"type\":\"session.hello\",\"requestId\":\"c-5\",\"protocolVersion\":\"0.7.0\",\"capabilities\":[],\"realtimeModel\":\"\",\"realtimeVoice\":\"\",\"acpModel\":\"\",\"voicePipeline\":\"\",\"asrModel\":\"\",\"ttsModel\":\"\",\"ttsVoice\":\"\",\"futureKey\":true}"
  let expected = @protocol.ClientEvent::Hello(
    request_id="c-5",
    protocol_version="0.7.0",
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
  )
  // Unknown keys are ignored, not fatal.
  assert_eq(@protocol.decode_client_event(raw), Some(expected))
  let encoded = @protocol.encode_client_event(
    @protocol.ClientEvent::Hello(
      request_id="c-5",
      protocol_version="0.7.0",
      capabilities=[],
      backend="",
      workspace="",
      agent="",
      realtime_model=Some(""),
      realtime_voice=Some(""),
      acp_model=Some(""),
      voice_pipeline=Some(""),
      asr_model=Some(""),
      tts_model=Some(""),
      tts_voice=Some(""),
    ),
  )
  assert_eq(@protocol.decode_client_event(encoded.stringify()), Some(expected))
}

///|
test "model select and pipeline select capabilities are advertised" {
  assert_true(
    @protocol.all_capabilities().contains(@protocol.capability_model_select),
  )
  assert_true(
    @protocol.all_capabilities().contains(@protocol.capability_pipeline_select),
  )
}

///|
test "hello with a pipeline selection round trips" {
  let event = @protocol.ClientEvent::Hello(
    request_id="c-6",
    protocol_version=@protocol.protocol_version,
    capabilities=[
      @protocol.capability_model_select, @protocol.capability_pipeline_select,
    ],
    backend="acp",
    workspace="",
    agent="",
    realtime_model=None,
    realtime_voice=None,
    acp_model=None,
    voice_pipeline=Some("segmented"),
    asr_model=None,
    tts_model=None,
    tts_voice=None,
  )
  let wire = @protocol.encode_client_event(event)
  match wire {
    @json.Json::Object(map) =>
      assert_eq(map.get("voicePipeline"), Some(@json.Json::string("segmented")))
    _ => fail("hello must be an object")
  }
  assert_eq(@protocol.decode_client_event(wire.stringify()), Some(event))
}

///|
test "hello without voicePipeline decodes as None and ignores unknown keys" {
  let raw = "{\"type\":\"session.hello\",\"requestId\":\"c-7\",\"protocolVersion\":\"0.12.0\",\"capabilities\":[\"realtime.pipeline-select\"],\"futurePipelineKey\":\"x\"}"
  let expected = @protocol.ClientEvent::Hello(
    request_id="c-7",
    protocol_version="0.12.0",
    capabilities=[@protocol.capability_pipeline_select],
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
  )
  assert_eq(@protocol.decode_client_event(raw), Some(expected))
}

///|
test "segmented select capability is advertised" {
  assert_true(
    @protocol.all_capabilities().contains(@protocol.capability_segmented_select),
  )
}

///|
test "hello with segmented selections round trips" {
  let event = @protocol.ClientEvent::Hello(
    request_id="c-8",
    protocol_version=@protocol.protocol_version,
    capabilities=[
      @protocol.capability_model_select, @protocol.capability_segmented_select,
    ],
    backend="acp",
    workspace="",
    agent="",
    realtime_model=None,
    realtime_voice=None,
    acp_model=None,
    voice_pipeline=None,
    asr_model=Some("qwen3-asr-flash-realtime"),
    tts_model=Some("qwen3-tts-flash-realtime"),
    tts_voice=Some("Cherry"),
  )
  let wire = @protocol.encode_client_event(event)
  match wire {
    @json.Json::Object(map) => {
      assert_eq(
        map.get("asrModel"),
        Some(@json.Json::string("qwen3-asr-flash-realtime")),
      )
      assert_eq(
        map.get("ttsModel"),
        Some(@json.Json::string("qwen3-tts-flash-realtime")),
      )
      assert_eq(map.get("ttsVoice"), Some(@json.Json::string("Cherry")))
    }
    _ => fail("hello must be an object")
  }
  let decoded = @protocol.decode_client_event(wire.stringify())
  assert_eq(decoded, Some(event))
}

///|
test "hello without segmented selections omits the keys and decodes as None" {
  let event = @protocol.ClientEvent::Hello(
    request_id="c-9",
    protocol_version=@protocol.protocol_version,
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
  )
  let wire = @protocol.encode_client_event_string(event)
  assert_false(wire.contains("asrModel"))
  assert_false(wire.contains("ttsModel"))
  assert_false(wire.contains("ttsVoice"))
  assert_eq(@protocol.decode_client_event(wire), Some(event))
}

///|
test "audio append round trip" {
  let event = @protocol.ClientEvent::AudioAppend(
    data="AAEC",
    format="pcm16",
    sample_rate=16000,
    channels=1,
  )
  let decoded = @protocol.decode_client_event(
    @protocol.encode_client_event_string(event),
  )
  assert_eq(decoded, Some(event))
}

///|
test "interrupt encodes to the documented shape" {
  let encoded = @protocol.encode_client_event(@protocol.ClientEvent::Interrupt)
  let expected = @json.parse("{\"type\":\"session.interrupt\"}")
  assert_eq(encoded, expected)
}

///|
test "unknown events are ignored" {
  let expected : @protocol.ClientEvent? = None
  let decoded = @protocol.decode_client_event("{\"type\":\"future.thing\"}")
  assert_eq(decoded, expected)
}

///|
test "missing type is a protocol error" {
  let decoded = Ok(@protocol.decode_client_event("{}")) catch {
    error => Err(error)
  }
  assert_true(decoded is Err(@protocol.MissingField("type")))
}

///|
test "unsupported major version is rejected" {
  let raw = "{\"type\":\"session.hello\",\"requestId\":\"c-1\",\"protocolVersion\":\"1.0.0\",\"capabilities\":[]}"
  let decoded = Ok(@protocol.decode_client_event(raw)) catch {
    error => Err(error)
  }
  assert_true(decoded is Err(@protocol.UnsupportedVersion("1.0.0")))
}

///|
test "non pcm16 audio is rejected" {
  let raw = "{\"type\":\"input.audio.append\",\"data\":\"AAEC\",\"format\":\"opus\",\"sampleRate\":16000,\"channels\":1}"
  let decoded = Ok(@protocol.decode_client_event(raw)) catch {
    error => Err(error)
  }
  assert_true(
    decoded is Err(@protocol.InvalidField("format", "only pcm16 is supported")),
  )
}

///|
test "server audio delta round trip" {
  let event = @protocol.ServerEvent::AudioDelta(
    session_id="s-1",
    data="AAEC",
    format="pcm16",
    sample_rate=24000,
    channels=1,
  )
  let decoded = @protocol.decode_server_event(
    @protocol.encode_server_event_string(event),
  )
  assert_eq(decoded, Some(event))
}

///|
test "task updated round trip" {
  let event = @protocol.ServerEvent::TaskUpdated(
    session_id="s-1",
    task_id="t-1",
    status="running",
    text="partial",
    step="reading gateway/server.mbt",
    goal_id="g-1",
    depends_on=["t-0"],
    blocked_by=[],
    result_ref="",
    plan_step_id="s1",
  )
  let decoded = @protocol.decode_server_event(
    @protocol.encode_server_event_string(event),
  )
  assert_eq(decoded, Some(event))
}

///|
test "task updated encodes goal, dependencies, and result reference" {
  let event = @protocol.ServerEvent::TaskUpdated(
    session_id="s-1",
    task_id="t-2",
    status="blocked",
    text="",
    step="",
    goal_id="g-1",
    depends_on=["t-1"],
    blocked_by=["t-1"],
    result_ref="",
    plan_step_id="s2",
  )
  match @protocol.encode_server_event(event) {
    @json.Json::Object(map) => {
      assert_eq(map.get("goalId"), Some(@json.Json::string("g-1")))
      assert_eq(
        map.get("dependsOn"),
        Some(@json.Json::array([@json.Json::string("t-1")])),
      )
      assert_eq(
        map.get("blockedBy"),
        Some(@json.Json::array([@json.Json::string("t-1")])),
      )
      assert_eq(map.get("resultRef"), Some(@json.Json::string("")))
    }
    _ => fail("task.updated must be an object")
  }
}

///|
test "task updated without graph fields decodes as a standalone task" {
  let decoded = @protocol.decode_server_event(
    "{\"type\":\"task.updated\",\"sessionId\":\"s-1\",\"taskId\":\"t-1\",\"status\":\"running\",\"text\":\"partial\"}",
  )
  match decoded {
    Some(
      @protocol.ServerEvent::TaskUpdated(
        goal_id~,
        depends_on~,
        blocked_by~,
        result_ref~,
        ..
      ),
    ) => {
      assert_eq(goal_id, "")
      assert_eq(depends_on, [])
      assert_eq(blocked_by, [])
      assert_eq(result_ref, "")
    }
    _ => fail("expected task.updated")
  }
}

///|
test "task graph capability is advertised" {
  assert_true(
    @protocol.all_capabilities().contains(@protocol.capability_task_graph),
  )
}

///|
test "plan graph capability is advertised" {
  assert_true(
    @protocol.all_capabilities().contains(@protocol.capability_plan_graph),
  )
}

///|
test "goal updated round trip keeps the full outline" {
  let event = @protocol.ServerEvent::GoalUpdated(
    session_id="s-1",
    goal_id="g-1",
    state="running",
    text="改登录",
    plan_version=1,
    steps=[
      @protocol.GoalStep::{
        step_id: "s1",
        task_id: "t-1",
        instruction: "改接口",
        status: "completed",
        depends_on: [],
      },
      @protocol.GoalStep::{
        step_id: "s2",
        task_id: "t-2",
        instruction: "改页面",
        status: "running",
        depends_on: ["s1"],
      },
    ],
  )
  let decoded = @protocol.decode_server_event(
    @protocol.encode_server_event_string(event),
  )
  assert_eq(decoded, Some(event))
}

///|
test "goal updated encodes the documented shape" {
  let event = @protocol.ServerEvent::GoalUpdated(
    session_id="s-1",
    goal_id="g-1",
    state="planned",
    text="改登录",
    plan_version=0,
    steps=[
      @protocol.GoalStep::{
        step_id: "t-1",
        task_id: "t-1",
        instruction: "整包执行",
        status: "queued",
        depends_on: [],
      },
    ],
  )
  match @protocol.encode_server_event(event) {
    @json.Json::Object(map) => {
      assert_eq(map.length(), 7)
      assert_eq(map.get("type"), Some(@json.Json::string("goal.updated")))
      assert_eq(map.get("goalId"), Some(@json.Json::string("g-1")))
      assert_eq(map.get("state"), Some(@json.Json::string("planned")))
      assert_eq(map.get("planVersion"), Some(@json.Json::number(0.0)))
      match map.get("steps") {
        Some(@json.Json::Array(steps)) =>
          match steps[0] {
            @json.Json::Object(step) => {
              assert_eq(step.length(), 5)
              assert_eq(step.get("stepId"), Some(@json.Json::string("t-1")))
              assert_eq(step.get("taskId"), Some(@json.Json::string("t-1")))
              assert_eq(
                step.get("instruction"),
                Some(@json.Json::string("整包执行")),
              )
              assert_eq(step.get("status"), Some(@json.Json::string("queued")))
              assert_eq(step.get("dependsOn"), Some(@json.Json::array([])))
            }
            _ => fail("a step must be an object")
          }
        _ => fail("steps must be an array")
      }
    }
    _ => fail("goal.updated must be an object")
  }
}

///|
test "goal updated ignores unknown fields and missing optional fields" {
  let decoded = @protocol.decode_server_event(
    "{\"type\":\"goal.updated\",\"sessionId\":\"s-1\",\"goalId\":\"g-1\",\"state\":\"planning\",\"steps\":[],\"futureField\":true}",
  )
  match decoded {
    Some(@protocol.ServerEvent::GoalUpdated(text~, plan_version~, steps~, ..)) => {
      assert_eq(text, "")
      assert_eq(plan_version, 0)
      assert_eq(steps, [])
    }
    _ => fail("expected goal.updated")
  }
}

///|
test "task updated carries an optional plan step id" {
  let decoded = @protocol.decode_server_event(
    "{\"type\":\"task.updated\",\"sessionId\":\"s-1\",\"taskId\":\"t-1\",\"status\":\"running\",\"text\":\"\",\"planStepId\":\"s1\"}",
  )
  match decoded {
    Some(@protocol.ServerEvent::TaskUpdated(plan_step_id~, ..)) =>
      assert_eq(plan_step_id, "s1")
    _ => fail("expected task.updated")
  }
  let legacy = @protocol.decode_server_event(
    "{\"type\":\"task.updated\",\"sessionId\":\"s-1\",\"taskId\":\"t-1\",\"status\":\"running\",\"text\":\"\"}",
  )
  match legacy {
    Some(@protocol.ServerEvent::TaskUpdated(plan_step_id~, ..)) =>
      assert_eq(plan_step_id, "")
    _ => fail("expected task.updated")
  }
}

///|
test "task updated without step still decodes" {
  let decoded = @protocol.decode_server_event(
    "{\"type\":\"task.updated\",\"sessionId\":\"s-1\",\"taskId\":\"t-1\",\"status\":\"running\",\"text\":\"partial\"}",
  )
  match decoded {
    Some(@protocol.ServerEvent::TaskUpdated(step~, ..)) => assert_eq(step, "")
    _ => fail("expected task.updated")
  }
}

///|
test "task updated queued round trip" {
  let event = @protocol.ServerEvent::TaskUpdated(
    session_id="s-1",
    task_id="t-2",
    status="queued",
    text="",
    step="",
    goal_id="",
    depends_on=[],
    blocked_by=[],
    result_ref="",
    plan_step_id="",
  )
  let decoded = @protocol.decode_server_event(
    @protocol.encode_server_event_string(event),
  )
  assert_eq(decoded, Some(event))
}

///|
test "permission request round trip" {
  let event = @protocol.ServerEvent::PermissionRequest(
    session_id="s-1",
    request_id="p-1",
    task_id="t-1",
    operation="execute",
    description="run `moon test`",
    timeout_ms=60000,
  )
  let decoded = @protocol.decode_server_event(
    @protocol.encode_server_event_string(event),
  )
  assert_eq(decoded, Some(event))
}

///|
test "permission resolved round trip" {
  let event = @protocol.ServerEvent::PermissionResolved(
    session_id="s-1",
    request_id="p-1",
    decision="allow_once",
    source="client",
  )
  let decoded = @protocol.decode_server_event(
    @protocol.encode_server_event_string(event),
  )
  assert_eq(decoded, Some(event))
}

///|
test "permission respond round trip" {
  let event = @protocol.ClientEvent::PermissionRespond(
    request_id="p-1",
    decision="allow_session",
  )
  let decoded = @protocol.decode_client_event(
    @protocol.encode_client_event_string(event),
  )
  assert_eq(decoded, Some(event))
}

///|
test "permission decision tokens are validated by the gateway" {
  let decoded = @protocol.decode_client_event(
    "{\"type\":\"permission.respond\",\"requestId\":\"p-1\",\"decision\":\"always\"}",
  )
  match decoded {
    Some(@protocol.ClientEvent::PermissionRespond(decision~, ..)) =>
      assert_eq(decision, "always")
    _ => fail("expected permission.respond")
  }
}

///|
test "playback clear round trip" {
  let event = @protocol.ServerEvent::PlaybackClear(
    session_id="s-1",
    reason="user_interruption",
  )
  let decoded = @protocol.decode_server_event(
    @protocol.encode_server_event_string(event),
  )
  assert_eq(decoded, Some(event))
}

///|
test "unknown error codes are preserved" {
  let event = @protocol.ServerEvent::Error(
    code=@protocol.ErrorCode::Unknown("future_error"),
    message="not yet classified",
    retryable=false,
  )
  let decoded = @protocol.decode_server_event(
    @protocol.encode_server_event_string(event),
  )
  assert_eq(decoded, Some(event))
}
