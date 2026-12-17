///|
/// Audio goes in through ASR; user partials/finals leave before the model
/// starts; assistant text streams immediately while TTS commits whole
/// sentences, and the final transcript is emitted only after the model
/// completes.
async test "streaming voice pipeline fans out ASR, model text and TTS audio" {
  let asr = FakeAsr::new()
  asr.script_audio([transcript("你", false), transcript("你好", true)])
  let tts = FakeTts::new()
  let llm = FakeLlm::new([[@ports.LlmStreamEvent::TextDelta(text="今天")]])
  @async.with_task_group() <| group => {
    let provider = SegmentedProvider::new(
      asr as &@ports.AsrPort,
      llm as &@ports.LlmPort,
      tts as &@ports.TtsPort,
      test_config(tools=[test_tool()]),
    )
    provider.start(group)
    provider.send_audio("AAAA")
    assert_eq(asr.sent_audio.val, ["AAAA"])
    assert_eq(expect_forward(provider), user_partial("你"))
    assert_eq(expect_forward(provider), user_final("你好"))

    let stream = wait_for_stream(llm, 1)
    // The first token streams the partial immediately; TTS holds the text
    // until the sentence closes instead of synthesizing a fragment.
    assert_eq(expect_forward(provider), assistant_partial("今天"))
    assert_true(tts.sent.val.is_empty())
    assert_eq(tts.commits.val, 0)

    // The sentence closes: one commit synthesizes it whole.
    stream.push(@ports.LlmStreamEvent::TextDelta(text="天气很好。"))
    assert_eq(
      expect_forward(provider),
      assistant_partial("今天天气很好。"),
    )
    assert_eq(
      expect_forward(provider),
      audio_delta("audio:今天天气很好。"),
    )

    // Only completion emits the single final.
    stream.push(@ports.LlmStreamEvent::Completed(model=None))
    assert_eq(
      expect_forward(provider),
      assistant_final("今天天气很好。"),
    )

    assert_eq(llm.requests.val.length(), 1)
    let request = llm.requests.val[0]
    assert_eq(
      request.turns[0],
      @ports.LlmTurn::Text(
        role=@ports.LlmRole::System,
        content="You are a concise assistant.",
      ),
    )
    assert_eq(
      request.turns[1],
      @ports.LlmTurn::Text(role=@ports.LlmRole::User, content="你好"),
    )
    assert_eq(request.tools.length(), 1)
    assert_eq(tts.sent.val, ["今天天气很好。"])
    assert_eq(tts.commits.val, 1)
    provider.close()
  }
}

///|
/// Tool call deltas aggregate by id, emit one `ToolCall`, and answering it
/// continues the model turn with the recorded assistant/tool turns.
async test "tool calls aggregate, answer, and continue with a final reply" {
  let asr = FakeAsr::new()
  let tts = FakeTts::new()
  let llm = FakeLlm::new([
    [
      @ports.LlmStreamEvent::ToolCallDelta(
        id=Some("call_1"),
        name=Some("delegate_goal"),
        arguments_delta="{\"goal\"",
      ),
      @ports.LlmStreamEvent::ToolCallDelta(
        id=Some("call_1"),
        name=None,
        arguments_delta=":\"run\"}",
      ),
      @ports.LlmStreamEvent::Completed(model=Some("test-model")),
    ],
    [
      @ports.LlmStreamEvent::TextDelta(text="已交办"),
      @ports.LlmStreamEvent::Completed(model=None),
    ],
  ])
  @async.with_task_group() <| group => {
    let provider = SegmentedProvider::new(
      asr as &@ports.AsrPort,
      llm as &@ports.LlmPort,
      tts as &@ports.TtsPort,
      test_config(tools=[test_tool()]),
    )
    provider.start(group)
    provider.send_text("帮我办")
    match expect_event(provider) {
      @ports.RealtimeEvent::ToolCall(call_id~, name~, arguments~) => {
        assert_eq(call_id, "call_1")
        assert_eq(name, "delegate_goal")
        assert_eq(arguments, "{\"goal\":\"run\"}")
      }
      _ => fail("expected a ToolCall event")
    }
    assert_eq(llm.requests.val.length(), 1)
    assert_true(tts.sent.val.is_empty())

    provider.send_tool_result("call_1", "accepted", true)
    let _ = wait_for_stream(llm, 2)
    expect_single_token_reply(provider, "已交办")

    let second = llm.requests.val[1]
    assert_eq(second.turns.length(), 4)
    assert_eq(
      second.turns[2],
      @ports.LlmTurn::ToolCalls(calls=[
        @ports.LlmToolCall::{
          id: "call_1",
          name: "delegate_goal",
          arguments: "{\"goal\":\"run\"}",
        },
      ]),
    )
    assert_eq(
      second.turns[3],
      @ports.LlmTurn::ToolResult(
        call_id="call_1",
        name="delegate_goal",
        content="accepted",
      ),
    )
    provider.close()
  }
}

///|
/// `continue_turn = false` records the tool result without starting a reply;
/// the recorded result still reaches the next turn.
async test "tool result with continue_turn false stays silent" {
  let asr = FakeAsr::new()
  let tts = FakeTts::new()
  let llm = FakeLlm::new([
    [
      @ports.LlmStreamEvent::ToolCallDelta(
        id=Some("call_1"),
        name=Some("delegate_goal"),
        arguments_delta="{}",
      ),
      @ports.LlmStreamEvent::Completed(model=None),
    ],
    [
      @ports.LlmStreamEvent::TextDelta(text="好"),
      @ports.LlmStreamEvent::Completed(model=None),
    ],
  ])
  @async.with_task_group() <| group => {
    let provider = SegmentedProvider::new(
      asr as &@ports.AsrPort,
      llm as &@ports.LlmPort,
      tts as &@ports.TtsPort,
      test_config(tools=[test_tool()]),
    )
    provider.start(group)
    provider.send_text("办事")
    match expect_event(provider) {
      @ports.RealtimeEvent::ToolCall(call_id~, ..) =>
        assert_eq(call_id, "call_1")
      _ => fail("expected a ToolCall event")
    }
    provider.send_tool_result("call_1", "quiet result", false)
    @async.sleep(20)
    assert_eq(llm.streams.val.length(), 1)
    expect_no_event(provider)

    provider.send_text("继续")
    let _ = wait_for_stream(llm, 2)
    expect_single_token_reply(provider, "好")
    let second = llm.requests.val[1]
    assert_eq(
      second.turns[3],
      @ports.LlmTurn::ToolResult(
        call_id="call_1",
        name="delegate_goal",
        content="quiet result",
      ),
    )
    provider.close()
  }
}

///|
/// Interrupt cancels ASR, the in-flight model stream and TTS; late events of
/// the cancelled stream and audio from TTS are dropped, and a later turn runs
/// normally.
async test "interrupt cancels all stages and drops late output" {
  let asr = FakeAsr::new()
  let tts = FakeTts::new()
  let llm = FakeLlm::new([
    [@ports.LlmStreamEvent::TextDelta(text="第一段。")],
    [
      @ports.LlmStreamEvent::TextDelta(text="新回复"),
      @ports.LlmStreamEvent::Completed(model=None),
    ],
  ])
  @async.with_task_group() <| group => {
    let provider = SegmentedProvider::new(
      asr as &@ports.AsrPort,
      llm as &@ports.LlmPort,
      tts as &@ports.TtsPort,
      test_config(),
    )
    provider.start(group)
    provider.send_text("开始")
    let stream = wait_for_stream(llm, 1)
    assert_eq(expect_forward(provider), assistant_partial("第一段。"))
    assert_eq(expect_forward(provider), audio_delta("audio:第一段。"))

    provider.interrupt()
    assert_eq(asr.interrupts.val, 1)
    assert_true(stream.cancelled.val)
    assert_true(tts.interrupts.val >= 1)

    stream.push(@ports.LlmStreamEvent::TextDelta(text="迟到"))
    stream.push(@ports.LlmStreamEvent::Completed(model=None))
    tts.emit(
      @ports.TtsEvent::Audio({ data: "stale-audio", format: test_tts_format(), }),
    )
    expect_no_event(provider, timeout_ms=40)

    provider.send_text("继续")
    let stream2 = wait_for_stream(llm, 2)
    assert_eq(stream2.cancels.val, 0)
    expect_single_token_reply(provider, "新回复")
    provider.close()
  }
}

///|
/// Server VAD speech start during a reply triggers a user interruption:
/// playback clears, the model stream is cancelled, and the new utterance is
/// still recognized without cancelling ASR.
async test "server VAD speech start clears playback and starts the next turn" {
  let asr = FakeAsr::new()
  let tts = FakeTts::new()
  let llm = FakeLlm::new([
    [@ports.LlmStreamEvent::TextDelta(text="回答。")],
    [
      @ports.LlmStreamEvent::TextDelta(text="新回答"),
      @ports.LlmStreamEvent::Completed(model=None),
    ],
  ])
  @async.with_task_group() <| group => {
    let provider = SegmentedProvider::new(
      asr as &@ports.AsrPort,
      llm as &@ports.LlmPort,
      tts as &@ports.TtsPort,
      test_config(),
    )
    provider.start(group)
    provider.send_text("问题")
    let stream = wait_for_stream(llm, 1)
    assert_eq(expect_forward(provider), assistant_partial("回答。"))
    assert_eq(expect_forward(provider), audio_delta("audio:回答。"))

    asr.push(@ports.AsrEvent::SpeechStarted)
    match expect_forward(provider) {
      @protocol.ServerEvent::PlaybackClear(reason~, ..) =>
        assert_eq(reason, "user_interruption")
      _ => fail("speech start should clear playback first")
    }
    assert_true(stream.cancelled.val)
    assert_eq(asr.interrupts.val, 0)
    assert_true(tts.interrupts.val >= 1)

    asr.push(transcript("下一", false))
    asr.push(transcript("下一句", true))
    assert_eq(expect_forward(provider), user_partial("下一"))
    assert_eq(expect_forward(provider), user_final("下一句"))
    let _ = wait_for_stream(llm, 2)
    expect_single_token_reply(provider, "新回答")
    assert_eq(asr.interrupts.val, 0)
    provider.close()
  }
}

///|
/// `send_text` starts a turn, `inject_context` adds an internal note without
/// speaking or calling the model, and `send_background_result` queues a spoken
/// turn that sees the note and the prior assistant reply.
async test "text turn, context injection and background result compose history" {
  let asr = FakeAsr::new()
  let tts = FakeTts::new()
  let llm = FakeLlm::new([
    [
      @ports.LlmStreamEvent::TextDelta(text="回复一"),
      @ports.LlmStreamEvent::Completed(model=None),
    ],
    [
      @ports.LlmStreamEvent::TextDelta(text="后台完成"),
      @ports.LlmStreamEvent::Completed(model=None),
    ],
  ])
  @async.with_task_group() <| group => {
    let provider = SegmentedProvider::new(
      asr as &@ports.AsrPort,
      llm as &@ports.LlmPort,
      tts as &@ports.TtsPort,
      test_config(),
    )
    provider.start(group)
    provider.send_text("你好")
    let _ = wait_for_stream(llm, 1)
    expect_single_token_reply(provider, "回复一")
    assert_eq(llm.requests.val.length(), 1)

    provider.inject_context("计划已就绪")
    @async.sleep(20)
    assert_eq(llm.requests.val.length(), 1)
    expect_no_event(provider)

    provider.send_background_result("任务完成")
    let _ = wait_for_stream(llm, 2)
    expect_single_token_reply(provider, "后台完成")

    let second = llm.requests.val[1]
    assert_eq(second.turns.length(), 5)
    assert_eq(
      second.turns[1],
      @ports.LlmTurn::Text(role=@ports.LlmRole::User, content="你好"),
    )
    assert_eq(
      second.turns[2],
      @ports.LlmTurn::Text(role=@ports.LlmRole::Assistant, content="回复一"),
    )
    assert_eq(
      second.turns[3],
      @ports.LlmTurn::Text(
        role=@ports.LlmRole::User,
        content="[内部提示]\n计划已就绪",
      ),
    )
    assert_eq(
      second.turns[4],
      @ports.LlmTurn::Text(
        role=@ports.LlmRole::User,
        content="[后台任务结果]\n任务完成",
      ),
    )
    provider.close()
  }
}

///|
/// The composite capability and sample rates are derived from the ASR, TTS
/// and text output declarations, not hard-coded.
test "capability and sample rates are composed from stage declarations" {
  let asr = FakeAsr::new(
    capability=test_asr_capability(sample_rate=16000, vad_preset="stage_vad"),
  )
  let tts = FakeTts::new(capability=test_tts_capability(sample_rate=24000))
  let llm = FakeLlm::new([])
  let provider = SegmentedProvider::new(
    asr as &@ports.AsrPort,
    llm as &@ports.LlmPort,
    tts as &@ports.TtsPort,
    test_config(tools=[test_tool()]),
  )
  assert_eq(provider.input_sample_rate(), 16000)
  assert_eq(provider.output_sample_rate(), 24000)
  let cap = provider.capability()
  assert_eq(cap.direction, @ports.Direction::Duplex)
  assert_eq(cap.modality, @ports.Modality::Voice)
  assert_eq(cap.streaming, { enabled: true, incremental: true, })
  assert_true(cap.tools)
  assert_true(cap.interruptible)
  assert_eq(
    cap.input_format,
    test_asr_capability(sample_rate=16000, vad_preset="stage_vad").input_format,
  )
  assert_eq(
    cap.output_format,
    test_tts_capability(sample_rate=24000).output_format,
  )
  assert_true(cap.interim_results)
  assert_eq(cap.vad_owner, @ports.VadOwner::Server)
  assert_eq(cap.vad_preset, Some("stage_vad"))
  assert_eq(cap.timestamps, @ports.TimestampGranularity::NoTimestamps)
  assert_false(cap.cumulative_replace)
  assert_true(cap.supports_subtitles)
  assert_eq(cap.output_shape, @ports.OutputShape::FreeText)
  assert_false(cap.supports_annotations)
  assert_true(cap.renderable)
  assert_true(cap.supports_live_pipeline())

  let no_tools = SegmentedProvider::new(
    asr as &@ports.AsrPort,
    llm as &@ports.LlmPort,
    tts as &@ports.TtsPort,
    test_config(),
  )
  assert_false(no_tools.capability().tools)

  // Declared rates flow through unchanged when the stages differ.
  let asr8 = FakeAsr::new(capability=test_asr_capability(sample_rate=8000))
  let tts48 = FakeTts::new(capability=test_tts_capability(sample_rate=48000))
  let provider2 = SegmentedProvider::new(
    asr8 as &@ports.AsrPort,
    llm as &@ports.LlmPort,
    tts48 as &@ports.TtsPort,
    test_config(),
  )
  assert_eq(provider2.input_sample_rate(), 8000)
  assert_eq(provider2.output_sample_rate(), 48000)
}

///|
/// Closing twice closes each stage once, cancels the in-flight model stream
/// and makes `next_event` and later calls no-ops.
async test "close is idempotent and ends the session" {
  let asr = FakeAsr::new()
  let tts = FakeTts::new()
  let llm = FakeLlm::new([[]])
  @async.with_task_group() <| group => {
    let provider = SegmentedProvider::new(
      asr as &@ports.AsrPort,
      llm as &@ports.LlmPort,
      tts as &@ports.TtsPort,
      test_config(),
    )
    provider.start(group)
    provider.send_text("hi")
    let stream = wait_for_stream(llm, 1)
    provider.close()
    provider.close()
    assert_eq(asr.closes.val, 1)
    assert_eq(tts.closes.val, 1)
    assert_true(stream.cancelled.val)
    assert_true(stream.closes.val >= 1)
    match next_result(provider, 100) {
      Closed => ()
      _ => fail("next_event should end after close")
    }
    provider.send_audio("late")
    provider.send_text("late")
    provider.inject_context("late")
    provider.send_background_result("late")
    provider.send_tool_result("x", "y", true)
    provider.interrupt()
    assert_true(asr.sent_audio.val.is_empty())
    assert_eq(asr.closes.val, 1)
    assert_eq(tts.closes.val, 1)
  }
}

///|
/// A port whose pending read is not woken by `close` must still let the
/// provider close: the pumps are cancelled and awaited before the ports close.
async test "close cancels pumps whose ports do not wake on close" {
  let asr = FakeAsr::new(wake_on_close=false)
  let tts = FakeTts::new(wake_on_close=false)
  let llm = FakeLlm::new([[]])
  let finished = @async.with_timeout_opt(1000, () => {
    @async.with_task_group() <| group => {
      let provider = SegmentedProvider::new(
        asr as &@ports.AsrPort,
        llm as &@ports.LlmPort,
        tts as &@ports.TtsPort,
        test_config(),
      )
      provider.start(group)
      @async.sleep(20)
      provider.close()
      assert_eq(asr.closes.val, 1)
      assert_eq(tts.closes.val, 1)
    }
  })
  assert_true(finished is Some(_))
}

///|
/// Gateway pumps call in from different tasks; concurrent send_audio and
/// inject_context calls do not corrupt state or deadlock.
async test "concurrent gateway-style calls are safe" {
  let asr = FakeAsr::new()
  let tts = FakeTts::new()
  let llm = FakeLlm::new([])
  @async.with_task_group() <| group => {
    let provider = SegmentedProvider::new(
      asr as &@ports.AsrPort,
      llm as &@ports.LlmPort,
      tts as &@ports.TtsPort,
      test_config(),
    )
    provider.start(group)
    for i in 0..<4 {
      let data = "A" + i.to_string()
      let p = provider
      group.spawn_bg(no_wait=true) <| () => { p.send_audio(data) }
    }
    let p2 = provider
    group.spawn_bg(no_wait=true) <| () => {
      for _ in 0..<4 {
        p2.inject_context("note")
      }
    }
    let mut tries = 0
    while asr.sent_audio.val.length() < 4 && tries < 500 {
      @async.sleep(1)
      tries = tries + 1
    }
    assert_eq(asr.sent_audio.val.length(), 4)
    provider.close()
    assert_eq(asr.closes.val, 1)
  }
}

///|
/// An interrupt must not drop a tool call the consumer has not read yet: the
/// session still has to answer it and the accepted work must start. The
/// cancelled turn must also leave no pending call behind, or every later
/// receipt would stop continuing its own turn and the session would go silent.
async test "an interrupt keeps a queued tool call and never poisons later turns" {
  let asr = FakeAsr::new()
  let tts = FakeTts::new()
  let llm = FakeLlm::new([
    [
      @ports.LlmStreamEvent::ToolCallDelta(
        id=Some("call_1"),
        name=Some("delegate_goal"),
        arguments_delta="{}",
      ),
      @ports.LlmStreamEvent::Completed(model=None),
    ],
    [
      @ports.LlmStreamEvent::ToolCallDelta(
        id=Some("call_2"),
        name=Some("delegate_goal"),
        arguments_delta="{}",
      ),
      @ports.LlmStreamEvent::Completed(model=None),
    ],
    [
      @ports.LlmStreamEvent::TextDelta(text="已交办"),
      @ports.LlmStreamEvent::Completed(model=None),
    ],
  ])
  @async.with_task_group() <| group => {
    let provider = SegmentedProvider::new(
      asr as &@ports.AsrPort,
      llm as &@ports.LlmPort,
      tts as &@ports.TtsPort,
      test_config(tools=[test_tool()]),
    )
    provider.start(group)
    provider.send_text("帮我查")
    let stream = wait_for_stream(llm, 1)
    stream.push(
      @ports.LlmStreamEvent::ToolCallDelta(
        id=Some("call_1"),
        name=Some("delegate_goal"),
        arguments_delta="{}",
      ),
    )
    stream.push(@ports.LlmStreamEvent::Completed(model=None))
    // Let the round finish so the call sits unread in the event queue.
    @async.sleep(20)

    // The interrupt arrives before the consumer read the queued tool call.
    provider.interrupt()
    match expect_event(provider) {
      @ports.RealtimeEvent::ToolCall(call_id~, name~, ..) => {
        assert_eq(call_id, "call_1")
        assert_eq(name, "delegate_goal")
      }
      _ => fail("the queued tool call must survive an interrupt")
    }

    // The turn was cancelled: the late result is recorded but starts no reply.
    provider.send_tool_result("call_1", "accepted", true)
    @async.sleep(20)
    assert_eq(llm.streams.val.length(), 1)
    expect_no_event(provider)

    // A later call still continues its own turn: the cancelled call left
    // nothing pending.
    provider.send_text("再办")
    let _ = wait_for_stream(llm, 2)
    match expect_event(provider) {
      @ports.RealtimeEvent::ToolCall(call_id~, ..) =>
        assert_eq(call_id, "call_2")
      _ => fail("expected the second tool call")
    }
    provider.send_tool_result("call_2", "accepted", true)
    let _ = wait_for_stream(llm, 3)
    expect_single_token_reply(provider, "已交办")
    provider.close()
  }
}
