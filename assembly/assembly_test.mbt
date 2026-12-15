///|
fn live_streaming() -> @ports.Streaming {
  { enabled: true, incremental: true, }
}

///|
fn audio_format(sample_rate : Int32) -> @ports.AudioFormat {
  { sample_rate, channels: 1, encoding: "pcm16", chunk_duration_ms: Some(100), }
}

///|
fn part(
  direction~ : @ports.Direction,
  modality~ : @ports.Modality,
  streaming~ : @ports.Streaming = live_streaming(),
  interim_results~ : Bool = false,
  vad_owner~ : @ports.VadOwner = @ports.VadOwner::NoVad,
  tools~ : Bool = false,
  interruptible~ : Bool = true,
  input_format~ : @ports.MediaFormat? = None,
  output_format~ : @ports.MediaFormat? = None,
  supports_subtitles~ : Bool = false,
  supports_annotations~ : Bool = false,
  output_shape~ : @ports.OutputShape = @ports.OutputShape::FreeText,
  renderable~ : Bool = false,
) -> @ports.Capability {
  @ports.Capability::{
    direction,
    modality,
    streaming,
    tools,
    interruptible,
    input_format,
    output_format,
    interim_results,
    vad_owner,
    vad_preset: None,
    timestamps: @ports.TimestampGranularity::NoTimestamps,
    cumulative_replace: false,
    supports_subtitles,
    output_shape,
    supports_annotations,
    renderable,
  }
}

///|
fn realtime_model() -> @ports.Capability {
  part(
    direction=@ports.Direction::Duplex,
    modality=@ports.Modality::Voice,
    interim_results=true,
    vad_owner=@ports.VadOwner::Server,
    tools=true,
    input_format=Some(@ports.MediaFormat::Audio(audio_format(16000))),
    output_format=Some(@ports.MediaFormat::Audio(audio_format(24000))),
  )
}

///|
fn asr(
  interruptible~ : Bool = true,
  vad_owner~ : @ports.VadOwner = @ports.VadOwner::Server,
) -> @ports.Capability {
  part(
    direction=@ports.Direction::Input,
    modality=@ports.Modality::Voice,
    interim_results=true,
    vad_owner~,
    interruptible~,
    input_format=Some(@ports.MediaFormat::Audio(audio_format(16000))),
  )
}

///|
fn llm(streaming~ : @ports.Streaming = live_streaming()) -> @ports.Capability {
  part(
    direction=@ports.Direction::Duplex,
    modality=@ports.Modality::Text,
    streaming~,
    tools=true,
  )
}

///|
fn tts() -> @ports.Capability {
  part(
    direction=@ports.Direction::Output,
    modality=@ports.Modality::Voice,
    output_format=Some(@ports.MediaFormat::Audio(audio_format(24000))),
  )
}

///|
fn vad_part() -> @ports.Capability {
  part(
    direction=@ports.Direction::Input,
    modality=@ports.Modality::Voice,
    vad_owner=@ports.VadOwner::Local,
  )
}

///|
/// One live realtime part covers audio in, audio out, transcript and dialogue,
/// so no segmented pipeline is assembled.
test "a single realtime model passes through directly" {
  let model = realtime_model()
  match @assembly.assemble([model]) {
    @assembly.AssemblyOutcome::Direct(chosen) => assert_eq(chosen, model)
    _ => fail("a realtime model should pass through directly")
  }
}

///|
/// A tool-less realtime model still holds the dialogue itself and passes
/// through directly.
test "a tool-less realtime model passes through directly" {
  let model = part(
    direction=@ports.Direction::Duplex,
    modality=@ports.Modality::Voice,
    interim_results=true,
    vad_owner=@ports.VadOwner::Server,
    tools=false,
    input_format=Some(@ports.MediaFormat::Audio(audio_format(16000))),
    output_format=Some(@ports.MediaFormat::Audio(audio_format(24000))),
  )
  match @assembly.assemble([model]) {
    @assembly.AssemblyOutcome::Direct(chosen) => assert_eq(chosen, model)
    _ => fail("a tool-less realtime model should pass through directly")
  }
}

///|
/// ASR, text model and TTS with server-owned VAD form a segmented session.
test "segmented parts with server VAD assemble" {
  let asr_part = asr()
  let llm_part = llm()
  let tts_part = tts()
  match @assembly.assemble([asr_part, llm_part, tts_part]) {
    @assembly.AssemblyOutcome::Segmented(plan) => {
      assert_eq(plan.audio_input, asr_part)
      assert_eq(plan.dialogue, llm_part)
      assert_eq(plan.audio_output, tts_part)
      assert_eq(plan.vad, @assembly.VadSource::ProvidedByInput)
    }
    _ => fail("complete segmented parts should assemble")
  }
}

///|
/// Without server-owned VAD, a standalone VAD part fills the slot.
test "segmented parts with a standalone VAD assemble" {
  let asr_part = asr(vad_owner=@ports.VadOwner::NoVad)
  let llm_part = llm()
  let tts_part = tts()
  let vad_component = vad_part()
  match @assembly.assemble([asr_part, llm_part, tts_part, vad_component]) {
    @assembly.AssemblyOutcome::Segmented(plan) =>
      assert_eq(plan.vad, @assembly.VadSource::Standalone(vad_component))
    _ => fail("segmented parts plus a VAD part should assemble")
  }
}

///|
/// ASR without server VAD and no standalone VAD reports the missing VAD role.
test "an ASR without server VAD and no VAD part reports missing VAD" {
  match
    @assembly.assemble([asr(vad_owner=@ports.VadOwner::Local), llm(), tts()]) {
    @assembly.AssemblyOutcome::Unassemblable(deficits) =>
      assert_true(deficits.contains(@assembly.Deficit::MissingVad))
    _ => fail("missing VAD should not assemble")
  }
}

///|
/// Without a text model there is no dialogue part.
test "missing dialogue reports the missing role" {
  match @assembly.assemble([asr(), tts()]) {
    @assembly.AssemblyOutcome::Unassemblable(deficits) =>
      assert_true(deficits.contains(@assembly.Deficit::MissingDialogue))
    _ => fail("missing dialogue should not assemble")
  }
}

///|
/// Without a TTS part there is no audio output.
test "missing audio output reports the missing role" {
  match @assembly.assemble([asr(), llm()]) {
    @assembly.AssemblyOutcome::Unassemblable(deficits) =>
      assert_true(deficits.contains(@assembly.Deficit::MissingAudioOutput))
    _ => fail("missing audio output should not assemble")
  }
}

///|
/// A part that cannot be interrupted is rejected with the specific gap.
test "a non-interruptible part is rejected for the live pipeline" {
  match @assembly.assemble([asr(interruptible=false), llm(), tts()]) {
    @assembly.AssemblyOutcome::Unassemblable(deficits) =>
      assert_true(
        deficits.contains(
          @assembly.Deficit::PartNotLive(
            @assembly.PartRole::AudioInput,
            @assembly.LiveGap::NotInterruptible,
          ),
        ),
      )
    _ => fail("a non-interruptible part should not assemble")
  }
}

///|
/// A non-streaming dialogue part is rejected with the specific gap.
test "a non-streaming part is rejected for the live pipeline" {
  let slow_llm = llm(streaming={ enabled: false, incremental: false, })
  match @assembly.assemble([asr(), slow_llm, tts()]) {
    @assembly.AssemblyOutcome::Unassemblable(deficits) =>
      assert_true(
        deficits.contains(
          @assembly.Deficit::PartNotLive(
            @assembly.PartRole::Dialogue,
            @assembly.LiveGap::NotStreaming,
          ),
        ),
      )
    _ => fail("a non-streaming part should not assemble")
  }
}

///|
/// A non-incremental part is rejected as not live.
test "a non-incremental part is rejected for the live pipeline" {
  let slow_llm = llm(streaming={ enabled: true, incremental: false, })
  match @assembly.assemble([asr(), slow_llm, tts()]) {
    @assembly.AssemblyOutcome::Unassemblable(deficits) =>
      assert_true(
        deficits.contains(
          @assembly.Deficit::PartNotLive(
            @assembly.PartRole::Dialogue,
            @assembly.LiveGap::NotIncremental,
          ),
        ),
      )
    _ => fail("a non-incremental part should not assemble")
  }
}

///|
/// A non-interruptible realtime model is not a direct pass and is rejected.
test "a non-interruptible realtime model is rejected" {
  let model = part(
    direction=@ports.Direction::Duplex,
    modality=@ports.Modality::Voice,
    interim_results=true,
    vad_owner=@ports.VadOwner::Server,
    tools=true,
    interruptible=false,
    input_format=Some(@ports.MediaFormat::Audio(audio_format(16000))),
    output_format=Some(@ports.MediaFormat::Audio(audio_format(24000))),
  )
  match @assembly.assemble([model]) {
    @assembly.AssemblyOutcome::Unassemblable(deficits) =>
      assert_true(
        deficits.contains(
          @assembly.Deficit::PartNotLive(
            @assembly.PartRole::AudioInput,
            @assembly.LiveGap::NotInterruptible,
          ),
        ),
      )
    _ => fail("a non-interruptible realtime model should not assemble")
  }
}

///|
fn subtitle_output() -> @ports.Capability {
  part(
    direction=@ports.Direction::Output,
    modality=@ports.Modality::Text,
    supports_subtitles=true,
    renderable=true,
  )
}

///|
fn structured_output() -> @ports.Capability {
  part(
    direction=@ports.Direction::Output,
    modality=@ports.Modality::Text,
    output_shape=@ports.OutputShape::Structured,
    renderable=true,
  )
}

///|
/// One content item fans out to every form it needs: voice and subtitles go
/// to two output parts at the same time.
test "output planning fans one content item out to voice and subtitles" {
  let voice = tts()
  let captions = subtitle_output()
  let demand : @assembly.OutputDemand = {
    forms: [
      @assembly.PresentationForm::Voice,
      @assembly.PresentationForm::Subtitles,
    ],
    shape: @ports.OutputShape::FreeText,
  }
  match @assembly.plan_output([voice, captions], demand) {
    @assembly.OutputAssembly::Planned(plan) => {
      assert_eq(plan.assignments.length(), 2)
      assert_eq(plan.assignments[0].form, @assembly.PresentationForm::Voice)
      assert_eq(plan.assignments[0].part, voice)
      assert_eq(plan.assignments[1].form, @assembly.PresentationForm::Subtitles)
      assert_eq(plan.assignments[1].part, captions)
    }
    _ => fail("voice and subtitles should both be assigned")
  }
}

///|
/// A form no part can present is reported by the missing form, not as a
/// generic failure.
test "output planning reports the missing presentation form" {
  let demand : @assembly.OutputDemand = {
    forms: [
      @assembly.PresentationForm::Voice,
      @assembly.PresentationForm::Subtitles,
    ],
    shape: @ports.OutputShape::FreeText,
  }
  match @assembly.plan_output([tts()], demand) {
    @assembly.OutputAssembly::Unassignable(deficits) => {
      assert_eq(deficits.length(), 1)
      assert_eq(
        deficits[0],
        @assembly.Deficit::MissingOutputForm(
          @assembly.PresentationForm::Subtitles,
        ),
      )
    }
    _ => fail("missing subtitles should be reported")
  }
}

///|
/// Matching reads capability declarations: a structured demand needs a part
/// that declares structured output, and an input-only part is never chosen.
test "output planning matches declared output capabilities" {
  let free_text_tts = tts()
  let structured = structured_output()
  let structured_demand : @assembly.OutputDemand = {
    forms: [@assembly.PresentationForm::Text],
    shape: @ports.OutputShape::Structured,
  }
  match @assembly.plan_output([free_text_tts, structured], structured_demand) {
    @assembly.OutputAssembly::Planned(plan) => {
      assert_eq(plan.assignments.length(), 1)
      assert_eq(plan.assignments[0].part, structured)
    }
    _ => fail("the structured part should match a structured demand")
  }
  let free_demand : @assembly.OutputDemand = {
    forms: [@assembly.PresentationForm::Text],
    shape: @ports.OutputShape::FreeText,
  }
  // An input-only text model cannot present output.
  let input_text = part(
    direction=@ports.Direction::Input,
    modality=@ports.Modality::Text,
  )
  match @assembly.plan_output([input_text], free_demand) {
    @assembly.OutputAssembly::Unassignable(deficits) =>
      assert_eq(
        deficits[0],
        @assembly.Deficit::MissingOutputForm(@assembly.PresentationForm::Text),
      )
    _ => fail("an input-only part must not present output")
  }
}

///|
/// An output candidate that cannot join the live pipeline reports the gap.
test "output planning rejects a non-live output part with its gap" {
  let silent = part(
    direction=@ports.Direction::Output,
    modality=@ports.Modality::Voice,
    interruptible=false,
    output_format=Some(@ports.MediaFormat::Audio(audio_format(24000))),
  )
  let demand : @assembly.OutputDemand = {
    forms: [@assembly.PresentationForm::Voice],
    shape: @ports.OutputShape::FreeText,
  }
  match @assembly.plan_output([silent], demand) {
    @assembly.OutputAssembly::Unassignable(deficits) =>
      assert_true(
        deficits.contains(
          @assembly.Deficit::PartNotLive(
            @assembly.PartRole::Output,
            @assembly.LiveGap::NotInterruptible,
          ),
        ),
      )
    _ => fail("a non-interruptible output part should not be assigned")
  }
}
