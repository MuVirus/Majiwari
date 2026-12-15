///|
/// A role one part plays in a segmented live voice session.
#derive(Eq, Debug)
pub(all) enum PartRole {
  /// Audio in, transcript out (an ASR part).
  AudioInput
  /// Dialogue and tool calls (a text-model part).
  Dialogue
  /// Transcript in, audio out (a TTS part).
  AudioOutput
  /// A standalone voice-activity detector.
  Vad
  /// An output part: turns semantic content into a presentation form.
  Output
  /// A presentation part: renders or forwards output for the client.
  Presentation
}

///|
/// Why a part cannot take part in the live pipeline.
///
/// These are the three fields `Capability::supports_live_pipeline()`
/// reads, reported separately so a rejection says what is actually missing.
#derive(Eq, Debug)
pub(all) enum LiveGap {
  /// `streaming.enabled` is false: the part answers one request at a time.
  NotStreaming
  /// `streaming.incremental` is false: output arrives only at the end.
  NotIncremental
  /// `interruptible` is false: work in flight cannot be cancelled.
  NotInterruptible
}

///|
/// One capability or role that keeps a part set from assembling a complete
/// live voice session.
#derive(Eq, Debug)
pub(all) enum Deficit {
  /// No part declares an input audio format.
  MissingAudioInput
  /// No part can hold the dialogue turn (text modality or tool calling).
  MissingDialogue
  /// No part declares an output audio format.
  MissingAudioOutput
  /// The audio input part has no server-owned VAD and no standalone VAD part
  /// is present.
  MissingVad
  /// No output part can present this content form.
  MissingOutputForm(PresentationForm)
  /// A part for the role exists but fails the live-pipeline requirements.
  PartNotLive(PartRole, LiveGap)
}

///|
/// Where the segmented session's turn boundary comes from.
#derive(Eq, Debug)
pub(all) enum VadSource {
  /// The audio input part declares `vad_owner = Server` and runs its own VAD.
  ProvidedByInput
  /// A standalone VAD part fills the slot.
  Standalone(@ports.Capability)
}

///|
/// The parts chosen for an ASR -> dialogue -> TTS segmented session.
#derive(Eq, Debug)
pub(all) struct SegmentedAssembly {
  audio_input : @ports.Capability
  dialogue : @ports.Capability
  audio_output : @ports.Capability
  vad : VadSource
}

///|
/// What a set of self-reported capabilities can become.
#derive(Eq, Debug)
pub(all) enum AssemblyOutcome {
  /// One part already covers audio in, audio out, dialogue and the live
  /// pipeline; no segmented pipeline is needed.
  Direct(@ports.Capability)
  /// Separate parts fill the input, dialogue, output and VAD roles.
  Segmented(SegmentedAssembly)
  /// The set cannot form a complete session; every deficit is listed.
  Unassemblable(Array[Deficit])
}

///|
/// True when the part declares an audio shape it reads.
fn has_audio_input(capability : @ports.Capability) -> Bool {
  match capability.input_format {
    Some(@ports.MediaFormat::Audio(_)) => true
    _ => false
  }
}

///|
/// True when the part declares an audio shape it writes.
fn has_audio_output(capability : @ports.Capability) -> Bool {
  match capability.output_format {
    Some(@ports.MediaFormat::Audio(_)) => true
    _ => false
  }
}

///|
/// True when the part can hold the dialogue turn.
///
/// `Capability` has no dedicated dialogue flag: a text-modality model is
/// a dialogue part, any part that declares tool calling can also drive
/// the turn, and a duplex voice part carries the spoken dialogue itself
/// (including a tool-less realtime model).
fn has_dialogue(capability : @ports.Capability) -> Bool {
  capability.tools ||
  capability.modality == @ports.Modality::Text ||
  (
    capability.direction == @ports.Direction::Duplex &&
    capability.modality == @ports.Modality::Voice
  )
}

///|
/// A standalone VAD part in the current capability domain.
///
/// `Capability` has no kind tag, so a VAD part is the part that fills no
/// model role (no audio in, no audio out, no dialogue) and declares
/// `vad_owner = Local`. This is an explicit assumption until VAD slots get a
/// first-class representation.
fn is_standalone_vad(capability : @ports.Capability) -> Bool {
  !has_audio_input(capability) &&
  !has_audio_output(capability) &&
  !has_dialogue(capability) &&
  capability.vad_owner == @ports.VadOwner::Local
}

///|
/// Why a part fails `supports_live_pipeline()`, or `None` when it passes.
fn live_gap(capability : @ports.Capability) -> LiveGap? {
  if !capability.streaming.enabled {
    Some(NotStreaming)
  } else if !capability.streaming.incremental {
    Some(NotIncremental)
  } else if !capability.interruptible {
    Some(NotInterruptible)
  } else {
    None
  }
}

///|
/// One part covers the whole live session by itself: audio in, audio out,
/// dialogue, and all three live-pipeline properties.
fn is_direct_capable(capability : @ports.Capability) -> Bool {
  has_audio_input(capability) &&
  has_audio_output(capability) &&
  has_dialogue(capability) &&
  capability.supports_live_pipeline()
}

///|
/// Outcome of looking for one role among the parts.
#derive(Eq, Debug)
enum RolePick {
  Picked(@ports.Capability)
  NotLive(LiveGap)
  Absent
}

///|
/// Find a live part for one role.
///
/// Prefer any candidate that passes `supports_live_pipeline()`; when
/// candidates exist but all fail, report the first failure so the deficit
/// names the missing property rather than only the role.
fn pick_live_part(
  parts : Array[@ports.Capability],
  matches : (@ports.Capability) -> Bool,
) -> RolePick {
  let gaps : Array[LiveGap] = []
  for part in parts {
    if matches(part) {
      match live_gap(part) {
        None => return Picked(part)
        Some(gap) => gaps.push(gap)
      }
    }
  }
  if gaps.is_empty() {
    Absent
  } else {
    NotLive(gaps[0])
  }
}

///|
/// Decide what a set of self-reported part capabilities can assemble.
///
/// Only capability declarations are read: no vendor name, model name or
/// hardcoded input-kind table. A single live part that covers audio in,
/// audio out and dialogue is a direct pass; otherwise the parts are matched
/// to the segmented roles (audio input, dialogue, audio output) and the VAD
/// slot is filled from the input part when it declares server-owned VAD, or
/// from a standalone VAD part otherwise. Every role must be live, and every
/// missing capability is listed rather than collapsed into one failure.
pub fn assemble(parts : Array[@ports.Capability]) -> AssemblyOutcome {
  for part in parts {
    if is_direct_capable(part) {
      return Direct(part)
    }
  }

  let deficits : Array[Deficit] = []

  let audio_input = match pick_live_part(parts, fn(c) { has_audio_input(c) }) {
    Picked(part) => Some(part)
    NotLive(gap) => {
      deficits.push(PartNotLive(AudioInput, gap))
      None
    }
    Absent => {
      deficits.push(MissingAudioInput)
      None
    }
  }

  let dialogue = match pick_live_part(parts, fn(c) { has_dialogue(c) }) {
    Picked(part) => Some(part)
    NotLive(gap) => {
      deficits.push(PartNotLive(Dialogue, gap))
      None
    }
    Absent => {
      deficits.push(MissingDialogue)
      None
    }
  }

  let audio_output = match
    pick_live_part(parts, fn(c) { has_audio_output(c) }) {
    Picked(part) => Some(part)
    NotLive(gap) => {
      deficits.push(PartNotLive(AudioOutput, gap))
      None
    }
    Absent => {
      deficits.push(MissingAudioOutput)
      None
    }
  }

  // VAD is only meaningful once there is an audio input part: server-owned
  // VAD is provided by that part, anything else needs a standalone VAD part.
  let mut vad : VadSource? = None
  match audio_input {
    None => ()
    Some(input) =>
      if input.vad_owner.is_upstream() {
        vad = Some(ProvidedByInput)
      } else {
        match pick_live_part(parts, fn(c) { is_standalone_vad(c) }) {
          Picked(part) => vad = Some(Standalone(part))
          NotLive(gap) => deficits.push(PartNotLive(Vad, gap))
          Absent => deficits.push(MissingVad)
        }
      }
  }

  if deficits.is_empty() {
    match (audio_input, dialogue, audio_output, vad) {
      (Some(audio_input), Some(dialogue), Some(audio_output), Some(vad)) =>
        Segmented({ audio_input, dialogue, audio_output, vad, })
      _ => Unassemblable(deficits)
    }
  } else {
    Unassemblable(deficits)
  }
}
