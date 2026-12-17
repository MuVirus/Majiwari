// Outbound envelopes. Each function builds JSON only; the shell owns the
// socket and decides when to send. Protocol types and constants come from
// `MuVirus/protocol`, so the wire shape has one implementation.

///|
/// Capabilities the portable client core speaks. A shell may add a conditional
/// capability (for example `realtime.model-select`) before sending `hello`.
pub fn base_capabilities() -> Array[String] {
  [
    @protocol.capability_audio_in, @protocol.capability_audio_out, @protocol.capability_text_in,
    @protocol.capability_interrupt, @protocol.capability_playback_clear, @protocol.capability_task,
    @protocol.capability_task_graph, @protocol.capability_plan_graph, @protocol.capability_permission,
    @protocol.capability_workspace, @protocol.capability_backend, @protocol.capability_agent_select,
  ]
}

///|
/// The `session.hello` envelope. The agent field is optional: an older gateway
/// does not advertise it, so the caller passes `None` and the key is omitted
/// instead of sending an empty string the peer may reject.
pub fn encode_hello(
  request_id~ : String,
  capabilities~ : Array[String],
  backend~ : String,
  workspace~ : String,
  agent~ : String?,
  realtime_model~ : String? = None,
  realtime_voice~ : String? = None,
  acp_model~ : String? = None,
  voice_pipeline~ : String? = None,
  asr_model~ : String? = None,
  tts_model~ : String? = None,
  tts_voice~ : String? = None,
) -> Json {
  // A gateway that does not advertise `realtime.model-select` must receive the
  // exact hello it used to get, even if the shell kept a value on screen.
  let supported = capabilities.contains(@protocol.capability_model_select)
  let model = if supported { realtime_model } else { None }
  let voice = if supported { realtime_voice } else { None }
  let acp = if supported { acp_model } else { None }
  // Pipeline selection has its own capability: an older gateway keeps its
  // deployment default even when the shell has a pipeline on screen.
  let pipeline = if capabilities.contains(@protocol.capability_pipeline_select) {
    voice_pipeline
  } else {
    None
  }
  // Segmented-pipeline selections have their own capability too: an older
  // gateway keeps the process defaults even when the shell has values on
  // screen.
  let segmented = if capabilities.contains(
      @protocol.capability_segmented_select,
    ) {
    (asr_model, tts_model, tts_voice)
  } else {
    (None, None, None)
  }
  let encoded = @protocol.encode_client_event(
    @protocol.ClientEvent::Hello(
      request_id~,
      protocol_version=@protocol.protocol_version,
      capabilities~,
      backend~,
      workspace~,
      agent=agent.unwrap_or(""),
      realtime_model=model,
      realtime_voice=voice,
      acp_model=acp,
      voice_pipeline=pipeline,
      asr_model=segmented.0,
      tts_model=segmented.1,
      tts_voice=segmented.2,
    ),
  )
  match (encoded, agent) {
    (Json::Object(fields), None) => {
      fields.remove("agent")
      Json::object(fields)
    }
    _ => encoded
  }
}

///|
/// `input.text`: one text turn.
pub fn encode_text_input(text~ : String) -> Json {
  @protocol.encode_client_event(@protocol.ClientEvent::Text(text~))
}

///|
/// `input.audio.append`: one PCM16 chunk already encoded as base64.
pub fn encode_audio_append(
  data~ : String,
  sample_rate~ : Int32,
  channels~ : Int32,
) -> Json {
  @protocol.encode_client_event(
    @protocol.ClientEvent::AudioAppend(
      data~,
      format="pcm16",
      sample_rate~,
      channels~,
    ),
  )
}

///|
/// `permission.respond`: one of `allow_once`, `allow_task`, `allow_session`,
/// `deny`.
pub fn encode_permission_reply(
  request_id~ : String,
  decision~ : String,
) -> Json {
  @protocol.encode_client_event(
    @protocol.ClientEvent::PermissionRespond(request_id~, decision~),
  )
}

///|
/// `session.interrupt`: stop the current reply. Background tasks are not
/// affected; the contract has no client event for cancelling one.
pub fn encode_interrupt() -> Json {
  @protocol.encode_client_event(@protocol.ClientEvent::Interrupt)
}

///|
/// `session.close`: end the session cleanly.
pub fn encode_session_close() -> Json {
  @protocol.encode_client_event(@protocol.ClientEvent::Close)
}

///|
/// A background task is cancelled by the model through the
/// `cancel_agent_task` tool, not by a client wire event. Returning `None` keeps
/// shells from inventing one; the doc comment is the contract.
pub fn encode_task_cancel(task_id~ : String) -> Json? {
  ignore(task_id)
  None
}

///|
/// Serialize an envelope for a text transport.
pub fn envelope_to_string(envelope : Json) -> String {
  envelope.stringify()
}
