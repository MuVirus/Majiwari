///|
/// The assistant answer must reach the client once even when the upstream
/// sends both `response.audio_transcript.done` and `response.text.done`.
test "one final per response id across audio and text" {
  let dedupe = AssistantTranscriptGuard::new()
  assert_true(dedupe.accept_final("r-1", "audio", "你好"))
  assert_false(dedupe.accept_final("r-1", "text", "你好"))
}

///|
/// Without a response id, the two `done` frames are byte-identical and arrive
/// back to back; the content window must still collapse them to one final.
test "a double done without a response id emits one final" {
  let dedupe = AssistantTranscriptGuard::new()
  assert_true(dedupe.accept_final("", "audio", "答案"))
  assert_false(dedupe.accept_final("", "text", "答案"))
}

///|
/// Two independent responses may each answer with the same short text. The
/// generation boundary keeps both: only a double `done` inside one response is
/// a duplicate.
test "the same id-less text in two responses is kept" {
  let dedupe = AssistantTranscriptGuard::new()
  dedupe.on_response_started()
  assert_true(dedupe.accept_final("", "audio", "好的"))
  dedupe.on_response_started()
  assert_true(dedupe.accept_final("", "audio", "好的"))
}

///|
/// A double `done` inside one response still collapses to one final.
test "a double done in the same generation emits one final" {
  let dedupe = AssistantTranscriptGuard::new()
  dedupe.on_response_started()
  assert_true(dedupe.accept_final("", "audio", "好的"))
  assert_false(dedupe.accept_final("", "text", "好的"))
}

///|
/// A final that arrives after `PlaybackClear` belongs to a response the user
/// already interrupted; it must not open a new line. The next response starts
/// with a fresh dedupe state.
test "a late final after an interrupt is dropped until the next response" {
  let dedupe = AssistantTranscriptGuard::new()
  dedupe.on_response_started()
  dedupe.on_interrupt()
  assert_false(dedupe.accept_final("r-1", "audio", "迟到的回答"))
  dedupe.on_response_started()
  assert_true(dedupe.accept_final("r-2", "audio", "新的回答"))
}

///|
/// Deltas from the two channels must not both accumulate into the partial, or
/// the same sentence would appear twice before the final even arrives.
test "partials stay on one channel per response" {
  let dedupe = AssistantTranscriptGuard::new()
  assert_true(dedupe.accept_partial("audio", "你"))
  assert_false(dedupe.accept_partial("text", "你好"))
  dedupe.on_response_started()
  assert_true(dedupe.accept_partial("text", "你好"))
}

///|
/// An empty audio fragment must not lock the response: if it did, the text
/// channel's partials and final would both be dropped.
test "an empty partial does not lock the channel" {
  let dedupe = AssistantTranscriptGuard::new()
  assert_true(dedupe.accept_partial("audio", ""))
  assert_true(dedupe.accept_partial("text", "答"))
  assert_true(dedupe.accept_final("r-1", "text", "答案"))
}

///|
/// `audio_transcript` is preferred, but an empty audio final must not swallow
/// the answer: the text channel supplies it.
test "an empty audio final lets the text final through" {
  let dedupe = AssistantTranscriptGuard::new()
  assert_true(dedupe.accept_partial("audio", "你"))
  assert_false(dedupe.accept_final("r-1", "audio", ""))
  assert_true(dedupe.accept_final("r-1", "text", "答案"))
}

///|
/// When the locked audio channel never delivers a final, the text final is the
/// only answer the client will ever get; the lock must not reject it.
test "a locked channel without a final does not block the other final" {
  let dedupe = AssistantTranscriptGuard::new()
  assert_true(dedupe.accept_partial("audio", "你"))
  assert_true(dedupe.accept_final("r-1", "text", "答案"))
}

///|
/// The channel field of each transcript frame drives the guard; a regression
/// here would merge audio and text into one channel or miss the lock entirely.
test "normalize_incoming_meta maps transcript channels" {
  let audio = normalize_incoming_meta(
    "{\"type\":\"response.audio_transcript.delta\",\"delta\":\"你\",\"response_id\":\"r-1\"}",
  )
  assert_eq(audio.1, "r-1")
  assert_eq(audio.2, "audio")
  let output_audio = normalize_incoming_meta(
    "{\"type\":\"response.output_audio_transcript.done\",\"transcript\":\"你好\"}",
  )
  assert_eq(output_audio.2, "audio")
  let text = normalize_incoming_meta(
    "{\"type\":\"response.text.done\",\"text\":\"你好\",\"response_id\":\"r-1\"}",
  )
  assert_eq(text.1, "r-1")
  assert_eq(text.2, "text")
  let other = normalize_incoming_meta(
    "{\"type\":\"conversation.item.input_audio_transcription.completed\",\"transcript\":\"问\"}",
  )
  assert_eq(other.2, "")
}
