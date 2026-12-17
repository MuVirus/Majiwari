///|
/// A provider double for the embedded test: records what the session sent and
/// replays injected upstream events. It holds no socket of any kind.
struct EmbeddedProbe {
  sent_audio : Ref[Array[String]]
  sent_text : Ref[Array[String]]
  events : @aqueue.Queue[@ports.RealtimeEvent?]
}

///|
fn EmbeddedProbe::new() -> EmbeddedProbe {
  {
    sent_audio: Ref([]),
    sent_text: Ref([]),
    events: @aqueue.Queue(kind=Unbounded),
  }
}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn send_audio(
  self,
  data,
) {
  self.sent_audio.val.push(data)
}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn send_text(self, text) {
  self.sent_text.val.push(text)
}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn interrupt(_self) {

}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn close(_self) {

}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn next_event(self) {
  self.events.get()
}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn send_tool_result(
  _self,
  _call_id,
  _output,
  _continue_turn,
) {

}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn send_background_result(
  _self,
  _text,
) {

}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn inject_context(
  _self,
  _text,
) {

}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn input_sample_rate(
  _self,
) {
  16000
}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn output_sample_rate(
  _self,
) {
  24000
}

///|
pub impl @ports.RealtimeProvider for EmbeddedProbe with fn capability(_self) {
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
/// The logical session runs end to end over an in-process channel with no
/// socket, HTTP, or WebSocket package in the session module: handshake,
/// `session.ready`, client text/audio input, forwarded upstream events, and
/// orderly close.
async test "session runs over an in-process channel without a socket" {
  let channel = InProcessChannel::new()
  let provider = EmbeddedProbe::new()
  let open_provider : ProviderFactory = fn(
    _session_id,
    _tools,
    _selection,
    _instructions,
    _pipeline,
  ) {
    Ok(provider as &@ports.RealtimeProvider)
  }
  let profile = TestProfile::new()
  let limiter = SessionLimiter::new(0)
  let config = SessionConfig::new(
    max_tasks_per_session=4,
    max_running_tasks=2,
    progress_flush_ms=1000,
    progress_announce_ms=0,
    plan_timeout_ms=20000,
    workspaces=Workspaces::disabled(),
    backends=BackendCatalog::disabled(),
    selections=SelectionCatalog::disabled(),
    max_backends=0,
  )
  let done : @aqueue.Queue[Unit] = @aqueue.Queue(kind=Blocking(1))
  let ready_session : Ref[String] = Ref("")
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      run_session(
        channel as &@ports.NorthboundChannel,
        open_provider,
        profile as &@ports.ApplicationProfile,
        limiter,
        config,
      )
      done.put(())
    }
    channel.push_client_event(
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
    match channel.recv_event() {
      Some(
        @protocol.ServerEvent::Ready(
          request_id~,
          session_id~,
          protocol_version~,
          capabilities~,
          backend~,
          ..
        ),
      ) => {
        assert_eq(request_id, "c-1")
        assert_true(session_id.length() > 0)
        assert_eq(protocol_version, @protocol.protocol_version)
        assert_eq(backend, "none")
        assert_true(capabilities.contains(@protocol.capability_text_in))
        ready_session.val = session_id
      }
      _ => fail("expected session.ready over the in-process channel")
    }
    channel.push_client_event(@protocol.ClientEvent::Text(text="hello"))
    channel.push_client_event(
      @protocol.ClientEvent::AudioAppend(
        data="ZGF0YQ==",
        format="pcm16",
        sample_rate=16000,
        channels=1,
      ),
    )
    for _ in 0..<100 {
      if provider.sent_text.val.length() > 0 &&
        provider.sent_audio.val.length() > 0 {
        break
      }
      @async.sleep(5)
    }
    assert_eq(provider.sent_text.val, ["hello"])
    assert_eq(provider.sent_audio.val, ["ZGF0YQ=="])
    let forwarded = @protocol.ServerEvent::TranscriptFinal(
      session_id=ready_session.val,
      role="assistant",
      text="你好",
    )
    provider.events.put(Some(@ports.RealtimeEvent::Forward(event=forwarded)))
    match channel.recv_event() {
      Some(event) => assert_eq(event, forwarded)
      None => fail("expected the forwarded provider event")
    }
    channel.push_client_event(@protocol.ClientEvent::Close)
    let closed = try
      @async.with_timeout_opt(5000) <| () => {
        done.get()
        true
      }
    catch {
      _ => None
    }
    assert_true(closed == Some(true))
    assert_true(channel.is_closed())
  }
}
