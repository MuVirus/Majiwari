///|
/// One queued request to start a model turn.
pub(all) struct TurnRequest {
  generation : Int64
  /// User-role content to append when the turn starts; `None` uses history
  /// already appended by the caller.
  content : String?
  /// Background results survive an interrupt of the voice pipeline.
  survive_interrupt : Bool
}

///|
/// How one streaming model round ended.
priv enum RoundOutcome {
  Completed
  Failed(code~ : String, message~ : String, retryable~ : Bool)
  Stopped
}

///|
/// One tool call being assembled from incremental deltas.
priv struct ToolCallBuilder {
  id : String
  name : Ref[String]
  arguments : Ref[String]
}

///|
/// Aggregates `LlmStreamEvent::ToolCallDelta` by call id into complete calls.
priv struct ToolCallAccumulator {
  order : Array[String]
  calls : Map[String, ToolCallBuilder]
  last_key : Ref[String]
}

///|
fn ToolCallAccumulator::new() -> ToolCallAccumulator {
  { order: [], calls: Map([]), last_key: Ref(""), }
}

///|
fn ToolCallAccumulator::add(
  self : ToolCallAccumulator,
  id : String?,
  name : String?,
  arguments_delta : String,
) -> Unit {
  let incoming_id = match id {
    Some(value) => value
    None => ""
  }
  let mut key = if incoming_id != "" { incoming_id } else { self.last_key.val }
  if key == "" {
    key = "call-" + self.order.length().to_string()
  }
  if !self.calls.contains(key) {
    self.order.push(key)
    self.calls.set(key, ToolCallBuilder::{
      id: key,
      name: Ref(""),
      arguments: Ref(""),
    })
  }
  match self.calls.get(key) {
    Some(builder) => {
      match name {
        Some(value) if value != "" => builder.name.val = value
        _ => ()
      }
      if arguments_delta != "" {
        builder.arguments.val = builder.arguments.val + arguments_delta
      }
    }
    None => ()
  }
  self.last_key.val = key
}

///|
fn ToolCallAccumulator::finalize(
  self : ToolCallAccumulator,
) -> Array[@ports.LlmToolCall] {
  let result : Array[@ports.LlmToolCall] = []
  for key in self.order {
    match self.calls.get(key) {
      Some(builder) => {
        let name = builder.name.val
        let arguments = builder.arguments.val
        if name != "" || arguments != "" {
          result.push(@ports.LlmToolCall::{ id: builder.id, name, arguments, })
        }
      }
      None => ()
    }
  }
  result
}

///|
/// Consume queued turn requests one at a time. One model stream runs per turn;
/// the next turn waits until it completes, fails, emits tool calls, or is
/// cancelled by an interrupt.
async fn SegmentedProvider::conversation_loop(self : SegmentedProvider) -> Unit {
  for ;; {
    if self.closed.val {
      break
    }
    match self.turn_requests.get() {
      None => break
      Some(request) => {
        self.lock.acquire()
        if self.closed.val {
          self.lock.release()
          break
        }
        let current = self.generation.val
        if !request.survive_interrupt && request.generation != current {
          self.lock.release()
          continue
        }
        match request.content {
          Some(content) =>
            self.turns.val.push(
              @ports.LlmTurn::Text(role=@ports.LlmRole::User, content~),
            )
          None => ()
        }
        // A background turn that survived an interrupt runs in the new
        // generation, so a later interrupt still cancels it.
        let gen = self.generation.val
        self.turn_seq.val = self.turn_seq.val + 1
        let seq = self.turn_seq.val
        let turn_id = "turn-" + seq.to_string()
        let stream_id = "assistant-" + seq.to_string()
        let requests : Array[@ports.LlmTurn] = []
        for turn in self.turns.val {
          requests.push(turn)
        }
        let llm_request : @ports.LlmStreamRequest = {
          turns: requests,
          model: self.model,
          tools: self.tools,
        }
        self.current_stream_id.val = stream_id
        let stream = self.llm.stream(llm_request)
        self.active_stream.val = Some(stream)
        self.lock.release()
        self.run_round(gen, turn_id, stream_id, stream)
      }
    }
  }
}

///|
/// Drive one streaming model completion to its end and fan its text and
/// tool calls out to the session.
async fn SegmentedProvider::run_round(
  self : SegmentedProvider,
  gen : Int64,
  turn_id : String,
  stream_id : String,
  stream : &@ports.LlmStreamPort,
) -> Unit {
  let accumulator = ToolCallAccumulator::new()
  let mut assistant_text = ""
  let mut outcome : RoundOutcome = RoundOutcome::Stopped
  for ;; {
    if self.closed.val || self.generation.val != gen {
      break
    }
    match stream.next_event() {
      None => break
      Some(event) =>
        match event {
          @ports.LlmStreamEvent::TextDelta(text~) => {
            self.lock.acquire()
            if self.closed.val || self.generation.val != gen {
              self.lock.release()
              break
            }
            assistant_text = assistant_text + text
            let content : @ports.OutputContent = {
              kind: @ports.OutputKind::AssistantReply,
              stream_id,
              turn_id,
              payload: @ports.OutputPayload::Text(text),
              priority: @ports.OutputPriority::Normal,
              lifecycle: @ports.OutputLifecycle::TurnBound,
              task_id: None,
              goal_id: None,
              permission_id: None,
              language: self.language,
              interruptible: true,
            }
            // The TTS part buffers the delta until the sentence closes; the
            // text part streams the partial immediately.
            let _ = self.presenter.present(self.parts(), content)
            let text_part = self.text_part
            let text_port : &@ports.OutputPort = text_part as &@ports.OutputPort
            let mapped = self.presenter.drain(text_port)
            for server_event in mapped {
              self.emit(server_event)
            }
            self.lock.release()
          }
          @ports.LlmStreamEvent::ToolCallDelta(id~, name~, arguments_delta~) =>
            accumulator.add(id, name, arguments_delta)
          @ports.LlmStreamEvent::Completed(..) => {
            outcome = RoundOutcome::Completed
            break
          }
          @ports.LlmStreamEvent::Failed(code~, message~, retryable~) => {
            outcome = RoundOutcome::Failed(code~, message~, retryable~)
            break
          }
        }
    }
  }
  self.lock.acquire()
  if self.closed.val || self.generation.val != gen {
    self.lock.release()
    stream.close()
    return
  }
  match outcome {
    Completed => {
      let text_part = self.text_part
      text_part.finish(stream_id, turn_id)
      let text_port : &@ports.OutputPort = text_part as &@ports.OutputPort
      let mapped = self.presenter.drain(text_port)
      for server_event in mapped {
        self.emit(server_event)
      }
      // Speak the reply tail that never hit a sentence boundary; the part
      // counts the commit until its completion arrives.
      self.tts_part.flush(stream_id)
      let calls = accumulator.finalize()
      if assistant_text != "" {
        self.turns.val.push(
          @ports.LlmTurn::Text(
            role=@ports.LlmRole::Assistant,
            content=assistant_text,
          ),
        )
      }
      if !calls.is_empty() {
        self.turns.val.push(@ports.LlmTurn::ToolCalls(calls~))
        for call in calls {
          self.tool_call_names.val.set(call.id, call.name)
          self.pending_tool_calls.val.set(call.id, call.name)
        }
        for call in calls {
          self.events.put(
            Some(
              @ports.RealtimeEvent::ToolCall(
                call_id=call.id,
                name=call.name,
                arguments=call.arguments,
              ),
            ),
          )
        }
      }
      self.active_stream.val = None
    }
    Failed(code~, message~, retryable~) => {
      self.fail_round_locked(stream_id, turn_id, code, message, retryable)
      self.active_stream.val = None
    }
    Stopped => {
      self.fail_round_locked(
        stream_id, turn_id, "provider_unavailable", "text model stream ended before completion",
        true,
      )
      self.active_stream.val = None
    }
  }
  self.lock.release()
  stream.close()
}

///|
/// Stop the output parts of a failed stream and emit the mapped error.
async fn SegmentedProvider::fail_round_locked(
  self : SegmentedProvider,
  stream_id : String,
  turn_id : String,
  code : String,
  message : String,
  retryable : Bool,
) -> Unit {
  let text_part = self.text_part
  let text_port : &@ports.OutputPort = text_part as &@ports.OutputPort
  text_port.interrupt(stream_id)
  let tts_part = self.tts_part
  let tts_port : &@ports.OutputPort = tts_part as &@ports.OutputPort
  tts_port.interrupt(stream_id)
  let failed = @ports.OutputEvent::Failed(
    stream_id~,
    turn_id~,
    code~,
    message~,
    retryable~,
  )
  for mapped in self.presenter.route_event(failed) {
    self.emit(mapped)
  }
  self.current_stream_id.val = ""
}
