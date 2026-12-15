///|
/// Replace any secret value that may have leaked into an error string.
fn redact(text : String, secrets : Array[String]) -> String {
  let mut value = text
  for secret in secrets {
    if secret != "" {
      value = value.replace_all(old=secret, new="[REDACTED]")
    }
  }
  value
}

///|
fn excerpt(text : String, limit : Int32) -> String {
  if text.length() <= limit {
    text
  } else if limit <= 0 {
    ""
  } else {
    text[:limit - 1].to_owned() + "…"
  }
}

///|
fn bool_text(value : Bool) -> String {
  if value {
    "true"
  } else {
    "false"
  }
}

///|
fn silence_pcm16(sample_rate : Int32, millis : Int32) -> Bytes {
  let samples = sample_rate * millis / 1000
  let raw : FixedArray[Byte] = FixedArray::make(samples * 2, b'\x00')
  Bytes::from_iter(raw.iter())
}

///|
fn read_sample(pcm : Bytes, index : Int32, total : Int32) -> Int32 {
  let clamped = if index >= total {
    total - 1
  } else if index < 0 {
    0
  } else {
    index
  }
  let lo = pcm[clamped * 2].to_int()
  let hi = pcm[clamped * 2 + 1].to_int()
  let raw = lo | (hi << 8)
  if raw >= 32768 {
    raw - 65536
  } else {
    raw
  }
}

///|
/// Linear interpolation from 24 kHz PCM16 mono to 16 kHz PCM16 mono. Only used
/// by the smoke program to feed synthesized speech into the ASR stream.
fn downsample_24k_to_16k(pcm : Bytes) -> Bytes {
  let total = pcm.length() / 2
  if total <= 1 {
    return b""
  }
  let out_samples = total * 2 / 3
  let raw : FixedArray[Byte] = FixedArray::make(out_samples * 2, b'\x00')
  for j = 0; j < out_samples; j = j + 1 {
    let src = j * 3
    let base = src / 2
    let frac = src % 2
    let s0 = read_sample(pcm, base, total)
    let s1 = read_sample(pcm, base + 1, total)
    let mut value = if frac == 0 { s0 } else { s0 + (s1 - s0) / 2 }
    if value > 32767 {
      value = 32767
    }
    if value < -32768 {
      value = -32768
    }
    let unsigned = if value < 0 { value + 65536 } else { value }
    raw.unsafe_write_uint16_le(j * 2, unsigned.to_uint16())
  }
  Bytes::from_iter(raw.iter())
}

///|
/// (a) Stream one short Chinese prompt through the OpenAI-compatible client.
async fn run_llm_smoke(
  loaded : @config.LoadedConfig,
  secrets : Array[String],
) -> Bool {
  let base_url = loaded.get_or("OPENROUTER_BASE_URL", "")
  let model = loaded.get_or("OPENROUTER_MODEL", "")
  let api_key = loaded.get_or("OPENROUTER_API_KEY", "")
  if base_url == "" || model == "" || api_key == "" {
    println(
      "[smoke] (a) llm skipped: OPENROUTER_BASE_URL/MODEL/API_KEY missing",
    )
    return false
  }
  let client = @llm.ChatClient::new(
    base_url~,
    api_key~,
    model~,
    timeout_ms=60000,
  )
  let port : &@ports.LlmPort = client as &@ports.LlmPort
  let request : @ports.LlmStreamRequest = {
    turns: [
      @ports.LlmTurn::Text(
        role=@ports.LlmRole::System,
        content="你是一个简洁的中文助手。",
      ),
      @ports.LlmTurn::Text(
        role=@ports.LlmRole::User,
        content="用一句话回答：1加1等于几？",
      ),
    ],
    model: None,
    tools: [],
  }
  let started = @async.now()
  let stream = port.stream(request)
  let mut deltas = 0
  let mut chars = 0
  let mut completed = false
  let mut failure = ""
  let deadline = started + 60000L
  for ;; {
    let remaining = (deadline - @async.now()).to_int()
    if remaining <= 0 {
      break
    }
    match @async.with_timeout_opt(remaining, () => stream.next_event()) {
      None => break
      Some(None) => break
      Some(Some(@ports.LlmStreamEvent::TextDelta(text~))) => {
        deltas = deltas + 1
        chars = chars + text.length()
      }
      Some(Some(@ports.LlmStreamEvent::ToolCallDelta(..))) => ()
      Some(Some(@ports.LlmStreamEvent::Completed(..))) => {
        completed = true
        break
      }
      Some(Some(@ports.LlmStreamEvent::Failed(code~, message~, retryable~))) => {
        failure = " code=" +
          code +
          " retryable=" +
          bool_text(retryable) +
          " message=" +
          redact(message, secrets)
        break
      }
    }
  }
  stream.close()
  let elapsed = @async.now() - started
  println(
    "[smoke] (a) llm completed=" +
    bool_text(completed) +
    " deltas=" +
    deltas.to_string() +
    " chars=" +
    chars.to_string() +
    " elapsed_ms=" +
    elapsed.to_string() +
    failure,
  )
  completed && deltas > 0 && chars > 0
}

///|
/// (b) Synthesize one sentence through the realtime TTS adapter.
/// Returns the 24 kHz PCM16 bytes, or empty bytes on failure.
async fn run_tts_smoke(
  loaded : @config.LoadedConfig,
  secrets : Array[String],
) -> Bytes {
  let api_key = match loaded.get("DASHSCOPE_API_KEY") {
    Some(value) if value != "" => value
    _ => return b""
  }
  let started = @async.now()
  let tts = @tts.DashScopeTts::open(
    @tts.TtsConfig::new(api_key~, read_timeout_ms=30000, open_timeout_ms=15000),
  ) catch {
    error => {
      println(
        "[smoke] (b) tts open failed code=" +
        error.code() +
        " message=" +
        redact(error.message(), secrets),
      )
      return b""
    }
  }
  tts.send_text("你好，这是一次测试。")
  tts.commit()
  let samples : Array[Byte] = []
  let mut chunks = 0
  let mut base64_chars = 0
  let mut completed = false
  let mut failure = ""
  let deadline = @async.now() + 30000L
  for ;; {
    let remaining = (deadline - @async.now()).to_int()
    if remaining <= 0 {
      break
    }
    match @async.with_timeout_opt(remaining, () => tts.next_event()) {
      None => break
      Some(None) => break
      Some(Some(@ports.TtsEvent::Audio(chunk))) => {
        chunks = chunks + 1
        base64_chars = base64_chars + chunk.data.length()
        let decoded = @base64.decode(chunk.data) catch { _ => b"" }
        for i = 0; i < decoded.length(); i = i + 1 {
          samples.push(decoded[i])
        }
      }
      Some(Some(@ports.TtsEvent::Completed)) => {
        completed = true
        break
      }
      Some(Some(@ports.TtsEvent::Failed(code~, message~, retryable~))) => {
        failure = " code=" +
          code +
          " retryable=" +
          bool_text(retryable) +
          " message=" +
          redact(message, secrets)
        break
      }
    }
  }
  tts.close()
  let pcm = Bytes::from_array(samples)
  let elapsed = @async.now() - started
  println(
    "[smoke] (b) tts completed=" +
    bool_text(completed) +
    " chunks=" +
    chunks.to_string() +
    " base64_chars=" +
    base64_chars.to_string() +
    " pcm24_bytes=" +
    pcm.length().to_string() +
    " elapsed_ms=" +
    elapsed.to_string() +
    failure,
  )
  if completed && pcm.length() > 0 {
    pcm
  } else {
    b""
  }
}

///|
/// Feed 16 kHz PCM16 chunks (speech then trailing silence) into an ASR port.
async fn feed_asr(asr : @asr.DashScopeAsr, pcm16 : Bytes) -> Unit {
  let mut offset = 0
  while offset < pcm16.length() {
    let end = if offset + 3200 > pcm16.length() {
      pcm16.length()
    } else {
      offset + 3200
    }
    asr.send_audio(@base64.encode(pcm16[offset:end]))
    offset = end
    @async.sleep(100)
  }
  let silence = silence_pcm16(16000, 800)
  let mut pos = 0
  while pos < silence.length() {
    let end = if pos + 3200 > silence.length() {
      silence.length()
    } else {
      pos + 3200
    }
    asr.send_audio(@base64.encode(silence[pos:end]))
    pos = end
    @async.sleep(100)
  }
}

///|
/// (c) Feed TTS speech into the ASR stream and wait for a final transcript.
async fn run_asr_smoke(
  loaded : @config.LoadedConfig,
  pcm16 : Bytes,
  secrets : Array[String],
) -> Bool {
  let api_key = match loaded.get("DASHSCOPE_API_KEY") {
    Some(value) if value != "" => value
    _ => return false
  }
  let started = @async.now()
  let asr = @asr.DashScopeAsr::open(
    @asr.AsrConfig::new(api_key~, read_timeout_ms=20000, open_timeout_ms=15000),
  ) catch {
    error => {
      println(
        "[smoke] (c) asr open failed code=" +
        error.code() +
        " message=" +
        redact(error.message(), secrets),
      )
      return false
    }
  }
  feed_asr(asr, pcm16)
  let mut partials = 0
  let mut last_partial = ""
  let mut final_text = ""
  let mut failure = ""
  let deadline = @async.now() + 20000L
  for ;; {
    let remaining = (deadline - @async.now()).to_int()
    if remaining <= 0 {
      break
    }
    match @async.with_timeout_opt(remaining, () => asr.next_event()) {
      None => break
      Some(None) => break
      Some(Some(@ports.AsrEvent::SpeechStarted)) => ()
      Some(Some(@ports.AsrEvent::Transcript(transcript))) =>
        if transcript.is_final {
          final_text = transcript.text
          break
        } else {
          partials = partials + 1
          last_partial = transcript.text
        }
      Some(Some(@ports.AsrEvent::Failed(code~, message~, retryable~))) => {
        failure = " code=" +
          code +
          " retryable=" +
          bool_text(retryable) +
          " message=" +
          redact(message, secrets)
        break
      }
    }
  }
  asr.close()
  let elapsed = @async.now() - started
  println(
    "[smoke] (c) asr partials=" +
    partials.to_string() +
    " final_nonempty=" +
    bool_text(final_text != "") +
    " final=" +
    excerpt(final_text, 100) +
    " elapsed_ms=" +
    elapsed.to_string() +
    failure,
  )
  if last_partial != "" && final_text == "" {
    println("[smoke] (c) last_partial=" + excerpt(last_partial, 100))
  }
  final_text != ""
}

///|
/// (d) Run the real ASR -> OpenRouter chat -> TTS segmented pipeline.
async fn run_full_smoke(
  loaded : @config.LoadedConfig,
  pcm16 : Bytes,
  secrets : Array[String],
) -> Unit {
  let dashscope_key = match loaded.get("DASHSCOPE_API_KEY") {
    Some(value) if value != "" => value
    _ => return
  }
  let base_url = loaded.get_or("OPENROUTER_BASE_URL", "")
  let model = loaded.get_or("OPENROUTER_MODEL", "")
  let openrouter_key = loaded.get_or("OPENROUTER_API_KEY", "")
  if base_url == "" || model == "" || openrouter_key == "" {
    println("[smoke] (d) skipped: OPENROUTER_* missing")
    return
  }
  let asr = @asr.DashScopeAsr::open(
    @asr.AsrConfig::new(
      api_key=dashscope_key,
      read_timeout_ms=20000,
      open_timeout_ms=15000,
    ),
  ) catch {
    error => {
      println(
        "[smoke] (d) asr open failed code=" +
        error.code() +
        " message=" +
        redact(error.message(), secrets),
      )
      return
    }
  }
  let tts = @tts.DashScopeTts::open(
    @tts.TtsConfig::new(
      api_key=dashscope_key,
      read_timeout_ms=30000,
      open_timeout_ms=15000,
    ),
  ) catch {
    error => {
      asr.close()
      println(
        "[smoke] (d) tts open failed code=" +
        error.code() +
        " message=" +
        redact(error.message(), secrets),
      )
      return
    }
  }
  let llm = @llm.ChatClient::new(
    base_url~,
    api_key=openrouter_key,
    model~,
    timeout_ms=60000,
  )
  let provider = @segmented.SegmentedProvider::new(
    asr as &@ports.AsrPort,
    llm as &@ports.LlmPort,
    tts as &@ports.TtsPort,
    @segmented.SegmentedConfig::new(
      session_id="smoke",
      instructions="你是一个简洁的中文语音助手。",
    ),
  )
  @async.with_task_group() <| group => {
    provider.start(group)
    let started = @async.now()
    // Feed the same 16 kHz speech used by (c), plus trailing silence so the
    // server VAD closes the utterance.
    let mut offset = 0
    while offset < pcm16.length() {
      let end = if offset + 3200 > pcm16.length() {
        pcm16.length()
      } else {
        offset + 3200
      }
      provider.send_audio(@base64.encode(pcm16[offset:end]))
      offset = end
      @async.sleep(100)
    }
    let silence = silence_pcm16(16000, 800)
    let mut pos = 0
    while pos < silence.length() {
      let end = if pos + 3200 > silence.length() {
        silence.length()
      } else {
        pos + 3200
      }
      provider.send_audio(@base64.encode(silence[pos:end]))
      pos = end
      @async.sleep(100)
    }
    let mut user_partial = 0
    let mut user_final = 0
    let mut assistant_partial = 0
    let mut assistant_final = 0
    let mut user_partial_last = ""
    let mut user_final_text = ""
    let mut assistant_partial_last = ""
    let mut assistant_final_text = ""
    let mut audio_delta = 0
    let mut audio_bytes = 0
    let mut playback_clear = 0
    let mut clear_reason = ""
    let mut errors = 0
    let mut last_error = ""
    let mut tool_calls = 0
    let mut other_events = 0
    let deadline = started + 60000L
    for ;; {
      let remaining = (deadline - @async.now()).to_int()
      if remaining <= 0 {
        println("[smoke] (d) total timeout reached")
        break
      }
      let ready = user_final > 0 && assistant_final > 0 && audio_delta > 0
      let wait_ms = if ready { 3000 } else { remaining }
      match @async.with_timeout_opt(wait_ms, () => provider.next_event()) {
        None => break
        Some(None) => break
        Some(Some(event)) =>
          match event {
            @ports.RealtimeEvent::Forward(event~) =>
              match event {
                @protocol.ServerEvent::TranscriptPartial(role~, text~, ..) =>
                  if role == "user" {
                    user_partial = user_partial + 1
                    user_partial_last = text
                  } else {
                    assistant_partial = assistant_partial + 1
                    assistant_partial_last = text
                  }
                @protocol.ServerEvent::TranscriptFinal(role~, text~, ..) =>
                  if role == "user" {
                    user_final = user_final + 1
                    user_final_text = text
                  } else {
                    assistant_final = assistant_final + 1
                    assistant_final_text = text
                  }
                @protocol.ServerEvent::AudioDelta(data~, ..) => {
                  audio_delta = audio_delta + 1
                  let decoded = @base64.decode(data) catch { _ => b"" }
                  audio_bytes = audio_bytes + decoded.length()
                }
                @protocol.ServerEvent::PlaybackClear(reason~, ..) => {
                  playback_clear = playback_clear + 1
                  clear_reason = reason
                }
                @protocol.ServerEvent::Error(code~, message~, retryable~) => {
                  errors = errors + 1
                  last_error = "code=" +
                    code.to_code() +
                    " retryable=" +
                    bool_text(retryable) +
                    " message=" +
                    redact(message, secrets)
                  break
                }
                _ => other_events = other_events + 1
              }
            @ports.RealtimeEvent::ToolCall(name~, arguments~, ..) => {
              tool_calls = tool_calls + 1
              last_error = "tool_call=" +
                name +
                " args=" +
                excerpt(arguments, 60)
            }
          }
      }
    }
    provider.close()
    let elapsed = @async.now() - started
    println(
      "[smoke] (d) full user_partial=" +
      user_partial.to_string() +
      " user_final=" +
      user_final.to_string() +
      " assistant_partial=" +
      assistant_partial.to_string() +
      " assistant_final=" +
      assistant_final.to_string() +
      " audio_delta=" +
      audio_delta.to_string() +
      " audio_bytes=" +
      audio_bytes.to_string() +
      " playback_clear=" +
      playback_clear.to_string() +
      " errors=" +
      errors.to_string() +
      " tool_calls=" +
      tool_calls.to_string() +
      " other=" +
      other_events.to_string() +
      " elapsed_ms=" +
      elapsed.to_string(),
    )
    if user_partial_last != "" {
      println(
        "[smoke] (d) user_partial_last=" + excerpt(user_partial_last, 100),
      )
    }
    if user_final_text != "" {
      println("[smoke] (d) user_final=" + excerpt(user_final_text, 100))
    }
    if assistant_partial_last != "" {
      println(
        "[smoke] (d) assistant_partial_last=" +
        excerpt(assistant_partial_last, 100),
      )
    }
    if assistant_final_text != "" {
      println(
        "[smoke] (d) assistant_final=" + excerpt(assistant_final_text, 100),
      )
    }
    if clear_reason != "" {
      println("[smoke] (d) last_clear_reason=" + clear_reason)
    }
    if last_error != "" {
      println("[smoke] (d) last_error=" + last_error)
    }
  }
}

///|
/// Real-network smoke for the segmented voice pipeline: LLM stream, TTS, ASR,
/// then the full ASR -> chat -> TTS provider. Secrets are loaded from
/// `.majiwari/config.env` and never printed.
async fn main {
  let loaded = @config.load_config()
  let dashscope_key = match loaded.get("DASHSCOPE_API_KEY") {
    Some(value) if value != "" => value
    _ => {
      println("[smoke] DASHSCOPE_API_KEY is not set; aborting")
      return
    }
  }
  let openrouter_key = loaded.get_or("OPENROUTER_API_KEY", "")
  let secrets : Array[String] = [dashscope_key, openrouter_key]
  println("[smoke] config root=" + loaded.root)
  let _ = run_llm_smoke(loaded, secrets)
  let pcm24 = run_tts_smoke(loaded, secrets)
  if pcm24.length() == 0 {
    println("[smoke] tts produced no audio; skipping ASR and full pipeline")
    return
  }
  let pcm16 = downsample_24k_to_16k(pcm24)
  println(
    "[smoke] downsampled pcm24_bytes=" +
    pcm24.length().to_string() +
    " pcm16_bytes=" +
    pcm16.length().to_string(),
  )
  let _ = run_asr_smoke(loaded, pcm16, secrets)
  run_full_smoke(loaded, pcm16, secrets)
  println("[smoke] done")
}
