///|
/// Phase of the user's current semantic turn at the scheduling layer.
#derive(Eq, Debug)
pub(all) enum SemanticTurnPhase {
  /// No user semantic content has arrived yet.
  Idle
  /// Partial content is arriving for the current turn.
  Partial
  /// A final semantic event closed the current turn.
  Final
}

///|
/// Orchestration-level view of semantic input seen by one session.
///
/// livesched records which turn is open and which text finalized it; it never
/// interprets the content or learns which device captured it. Assistant
/// transcripts update `latest` but never open or close a user turn.
#derive(Eq, Debug)
pub(all) struct SemanticState {
  /// 1-based index of the current user turn; 0 before any user content.
  current_turn : Int32
  /// Number of finalized user turns seen so far.
  finalized_turns : Int32
  /// Phase of the current user turn.
  phase : SemanticTurnPhase
  /// Explicit turn id of the current user turn; "" when implicit.
  turn_id : String
  /// Final text of the current user turn; "" before the turn finalizes.
  final_text : String
  /// Latest semantic event of any modality or role.
  latest : @ports.SemanticEvent?
}

///|
/// Advance the user-turn state with one semantic event.
///
/// A partial or final after a finalized turn starts a new turn; an explicit
/// `turn_id` change also starts one while partials are still arriving. A final
/// closes the current turn and records its text without opening another turn
/// for a later partial of the same explicit id.
fn advance_user_semantic(
  state : SemanticState,
  event : @ports.SemanticEvent,
) -> SemanticState {
  let same_explicit = event.turn_id != "" && event.turn_id == state.turn_id
  let new_turn = state.phase == SemanticTurnPhase::Idle ||
    (
      !same_explicit &&
      (event.turn_id != "" || state.phase == SemanticTurnPhase::Final)
    )
  let current_turn = if new_turn {
    state.current_turn + 1
  } else {
    state.current_turn
  }
  let turn_id = if event.turn_id != "" {
    event.turn_id
  } else if new_turn {
    ""
  } else {
    state.turn_id
  }
  let phase = if event.is_final {
    SemanticTurnPhase::Final
  } else {
    SemanticTurnPhase::Partial
  }
  let finalized_turns = if event.is_final {
    state.finalized_turns + 1
  } else {
    state.finalized_turns
  }
  let final_text = if event.is_final {
    event.text
  } else if new_turn {
    ""
  } else {
    state.final_text
  }
  {
    current_turn,
    finalized_turns,
    phase,
    turn_id,
    final_text,
    latest: Some(event),
  }
}

///|
/// Feed one semantic event into the scheduler's single input boundary.
///
/// This is the only semantic entry livesched reads; a transcript, image
/// caption, sign gloss or typed text all arrive here as the same shape. The
/// call is synchronous and keeps no media, model or transport handle.
pub fn Scheduler::ingest_semantic(
  self : Scheduler,
  event : @ports.SemanticEvent,
) -> Unit {
  let state = self.semantic.val
  let next = if event.role == "assistant" {
    {
      current_turn: state.current_turn,
      finalized_turns: state.finalized_turns,
      phase: state.phase,
      turn_id: state.turn_id,
      final_text: state.final_text,
      latest: Some(event),
    }
  } else {
    advance_user_semantic(state, event)
  }
  self.semantic.val = next
}

///|
/// Current orchestration-level semantic state. Reads are safe from any pump:
/// the state lives in a single `Ref` and is updated without blocking.
pub fn Scheduler::semantic_state(self : Scheduler) -> SemanticState {
  self.semantic.val
}
