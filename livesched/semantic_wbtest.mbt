///|
/// Partial and final user semantic events open, update and close one turn;
/// assistant transcripts update the latest event without touching user turns.
test "semantic intake tracks user turns across partial and final events" {
  let sched = test_scheduler("s-1", 4, true)
  let initial = sched.semantic_state()
  assert_eq(initial.current_turn, 0)
  assert_eq(initial.finalized_turns, 0)
  assert_eq(initial.phase, SemanticTurnPhase::Idle)
  assert_eq(initial.latest, None)
  sched.ingest_semantic(
    @ports.SemanticEvent::transcript("你好", false, role="user"),
  )
  let partial = sched.semantic_state()
  assert_eq(partial.current_turn, 1)
  assert_eq(partial.finalized_turns, 0)
  assert_eq(partial.phase, SemanticTurnPhase::Partial)
  assert_eq(partial.final_text, "")
  sched.ingest_semantic(
    @ports.SemanticEvent::transcript("你好世界", true, role="user"),
  )
  let final_state = sched.semantic_state()
  assert_eq(final_state.current_turn, 1)
  assert_eq(final_state.finalized_turns, 1)
  assert_eq(final_state.phase, SemanticTurnPhase::Final)
  assert_eq(final_state.final_text, "你好世界")
  // An assistant transcript is semantic content too, but it describes output
  // rather than a user turn: it only refreshes `latest`.
  sched.ingest_semantic(
    @ports.SemanticEvent::transcript("我听到了", true, role="assistant"),
  )
  let after_assistant = sched.semantic_state()
  assert_eq(after_assistant.current_turn, 1)
  assert_eq(after_assistant.finalized_turns, 1)
  assert_eq(after_assistant.phase, SemanticTurnPhase::Final)
  assert_eq(after_assistant.final_text, "你好世界")
  match after_assistant.latest {
    Some(event) => {
      assert_eq(event.text, "我听到了")
      assert_eq(event.role, "assistant")
    }
    None => fail("the latest semantic event must be recorded")
  }
  // A user partial after a final opens the next turn and clears the old text.
  sched.ingest_semantic(
    @ports.SemanticEvent::transcript("再来一次", false, role="user"),
  )
  let next_turn = sched.semantic_state()
  assert_eq(next_turn.current_turn, 2)
  assert_eq(next_turn.finalized_turns, 1)
  assert_eq(next_turn.phase, SemanticTurnPhase::Partial)
  assert_eq(next_turn.final_text, "")
}

///|
/// Explicit turn ids split turns while partials are still arriving, and every
/// modality enters through the same call with its own metadata intact.
test "explicit turn ids and non-transcript modalities share the semantic entry" {
  let sched = test_scheduler("s-1", 4, true)
  sched.ingest_semantic({
    text: "A",
    is_final: false,
    start_ms: Some(100),
    end_ms: Some(200),
    confidence: Some(88),
    modality: @ports.Modality::Sign,
    stream_id: "cam-1",
    turn_id: "turn-1",
    role: "user",
  })
  let first = sched.semantic_state()
  assert_eq(first.current_turn, 1)
  assert_eq(first.phase, SemanticTurnPhase::Partial)
  assert_eq(first.turn_id, "turn-1")
  match first.latest {
    Some(event) => {
      assert_eq(event.modality, @ports.Modality::Sign)
      assert_eq(event.confidence, Some(88))
      assert_eq(event.start_ms, Some(100))
      assert_eq(event.end_ms, Some(200))
    }
    None => fail("sign semantic content must enter the same entry")
  }
  sched.ingest_semantic({
    text: "A done",
    is_final: true,
    start_ms: Some(100),
    end_ms: Some(400),
    confidence: Some(90),
    modality: @ports.Modality::Sign,
    stream_id: "cam-1",
    turn_id: "turn-1",
    role: "user",
  })
  let final_state = sched.semantic_state()
  assert_eq(final_state.current_turn, 1)
  assert_eq(final_state.finalized_turns, 1)
  assert_eq(final_state.phase, SemanticTurnPhase::Final)
  assert_eq(final_state.final_text, "A done")
  // A new explicit turn id starts a second turn directly from partial arrival.
  sched.ingest_semantic({
    text: "caption",
    is_final: false,
    start_ms: None,
    end_ms: None,
    confidence: Some(70),
    modality: @ports.Modality::Image,
    stream_id: "frame-1",
    turn_id: "turn-2",
    role: "user",
  })
  let second = sched.semantic_state()
  assert_eq(second.current_turn, 2)
  assert_eq(second.finalized_turns, 1)
  assert_eq(second.phase, SemanticTurnPhase::Partial)
  assert_eq(second.turn_id, "turn-2")
  match second.latest {
    Some(event) => assert_eq(event.modality, @ports.Modality::Image)
    None => fail("image caption must enter the same entry")
  }
}

///|
/// The ASR helper lifts text, boundary, timings and confidence unchanged.
test "from_asr lifts timings and confidence into a semantic event" {
  let transcript : @ports.AsrTranscript = {
    text: "识别结果",
    is_final: true,
    start_ms: Some(10),
    end_ms: Some(20),
    confidence: Some(95),
  }
  let event = @ports.SemanticEvent::from_asr(transcript, stream_id="mic-1")
  assert_eq(event.text, "识别结果")
  assert_eq(event.is_final, true)
  assert_eq(event.start_ms, Some(10))
  assert_eq(event.end_ms, Some(20))
  assert_eq(event.confidence, Some(95))
  assert_eq(event.modality, @ports.Modality::Voice)
  assert_eq(event.stream_id, "mic-1")
  assert_eq(event.turn_id, "")
  assert_eq(event.role, "user")
}

///|
/// Semantic intake records orchestration state only: interrupt clearing and
/// result preservation keep their existing rules.
async test "semantic intake does not change announcement drain rules" {
  let sched = test_scheduler("s-1", 4, true)
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Progress, text: "still working", }),
  )
  sched.announcements.put(
    Some({ kind: @ports.AnnouncementKind::Result, text: "done", }),
  )
  sched.ingest_semantic(
    @ports.SemanticEvent::transcript("新的一句话", true, role="user"),
  )
  // Intake alone leaves queued announcements untouched; an interrupt still
  // drops only progress and keeps the result.
  sched.clear_progress_announcements()
  assert_eq(sched.next_announcement(), Some("done"))
  assert_eq(sched.semantic_state().final_text, "新的一句话")
}
