///|
/// A presentation form one content item needs on the output side.
#derive(Eq, Debug)
pub(all) enum PresentationForm {
  /// Spoken audio.
  Voice
  /// Plain text.
  Text
  /// Text rendered as subtitles or captions.
  Subtitles
  /// Annotations such as screen markers or sign glosses.
  Annotations
}

///|
/// What one content item needs from the output side.
///
/// Every form is matched independently, so one content item may fan out to
/// several output parts (voice and subtitles at the same time).
#derive(Eq, Debug)
pub(all) struct OutputDemand {
  forms : Array[PresentationForm]
  /// Whether the content is free text or structured.
  shape : @ports.OutputShape
}

///|
/// One content form assigned to one output part.
#derive(Eq, Debug)
pub(all) struct OutputAssignment {
  form : PresentationForm
  part : @ports.Capability
}

///|
/// The output parts chosen for one content item.
#derive(Eq, Debug)
pub(all) struct OutputPlan {
  assignments : Array[OutputAssignment]
}

///|
/// What a set of output capabilities can present for one content demand.
#derive(Eq, Debug)
pub(all) enum OutputAssembly {
  /// Every requested form was assigned to a part.
  Planned(OutputPlan)
  /// At least one form could not be assigned; every deficit is listed.
  Unassignable(Array[Deficit])
}

///|
fn form_role(form : PresentationForm) -> PartRole {
  match form {
    Voice | Text => Output
    Subtitles | Annotations => Presentation
  }
}

///|
/// True when a part declares that it can present one form for one shape.
///
/// Only capability declarations are read: direction, modality/media format,
/// the output-shape declaration and the presentation feature flags.
fn can_present(
  capability : @ports.Capability,
  form : PresentationForm,
  shape : @ports.OutputShape,
) -> Bool {
  if capability.direction == @ports.Direction::Input {
    return false
  }
  if shape == @ports.OutputShape::Structured &&
    capability.output_shape != @ports.OutputShape::Structured {
    return false
  }
  match form {
    Voice => has_audio_output(capability)
    Text => capability.modality == @ports.Modality::Text
    Subtitles => capability.supports_subtitles
    Annotations => capability.supports_annotations
  }
}

///|
/// Assign one content demand to output parts.
///
/// This is the output mirror of `assemble`: one content item fans out to
/// one or more parts, one per required presentation form. A part that matches
/// the content demand but fails the live pipeline is reported as `PartNotLive`;
/// when no part matches a form at all, the deficit names the missing form.
/// The planner never branches on vendor or product names.
pub fn plan_output(
  parts : Array[@ports.Capability],
  demand : OutputDemand,
) -> OutputAssembly {
  let assignments : Array[OutputAssignment] = []
  let deficits : Array[Deficit] = []
  let seen : Array[PresentationForm] = []
  for form in demand.forms {
    if seen.contains(form) {
      continue
    }
    seen.push(form)
    match pick_live_part(parts, fn(c) { can_present(c, form, demand.shape) }) {
      Picked(part) => assignments.push({ form, part, })
      NotLive(gap) => deficits.push(PartNotLive(form_role(form), gap))
      Absent => deficits.push(MissingOutputForm(form))
    }
  }
  if deficits.is_empty() {
    Planned({ assignments, })
  } else {
    Unassignable(deficits)
  }
}
