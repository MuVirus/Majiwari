// Minimal WebAudio bindings. All logic lives in MoonBit; these declarations
// are one-line FFI edges to the browser API.

///|
#cfg(target="js")
type AudioContext

///|
#cfg(target="js")
type AudioWorklet

///|
#cfg(target="js")
type AudioWorkletNode

///|
#cfg(target="js")
type MediaStream

///|
#cfg(target="js")
type MediaStreamTrack

///|
#cfg(target="js")
type MediaStreamAudioSourceNode

///|
#cfg(target="js")
type GainNode

///|
#cfg(target="js")
type AudioBuffer

///|
#cfg(target="js")
type AudioBufferSourceNode

///|
#cfg(target="js")
type Float32Channel

///|
#cfg(target="js")
pub extern "js" fn new_audio_context(rate : Int32) -> AudioContext =
  #| (rate) => new AudioContext({ sampleRate: rate })

///|
#cfg(target="js")
pub extern "js" fn audio_worklet(ctx : AudioContext) -> AudioWorklet =
  #| (ctx) => ctx.audioWorklet

///|
#cfg(target="js")
pub extern "js" fn add_worklet_module(
  worklet : AudioWorklet,
  url : String,
) -> @js.Promise[Unit] =
  #| (worklet, url) => worklet.addModule(url)

///|
#cfg(target="js")
pub extern "js" fn get_user_media(
  echo : Bool,
  noise : Bool,
  gain : Bool,
) -> @js.Promise[MediaStream] =
  #| (echo, noise, gain) => navigator.mediaDevices.getUserMedia({
  #|   audio: {
  #|     channelCount: 1,
  #|     echoCancellation: echo,
  #|     noiseSuppression: noise,
  #|     autoGainControl: gain,
  #|   },
  #| })

///|
#cfg(target="js")
pub extern "js" fn create_media_stream_source(
  ctx : AudioContext,
  stream : MediaStream,
) -> MediaStreamAudioSourceNode =
  #| (ctx, stream) => ctx.createMediaStreamSource(stream)

///|
#cfg(target="js")
pub extern "js" fn new_aworklet_node(
  ctx : AudioContext,
  name : String,
) -> AudioWorkletNode =
  #| (ctx, name) => new AudioWorkletNode(ctx, name)

///|
#cfg(target="js")
pub extern "js" fn create_gain(ctx : AudioContext) -> GainNode =
  #| (ctx) => ctx.createGain()

///|
#cfg(target="js")
pub extern "js" fn set_gain(gain : GainNode, value : Double) =
  #| (gain, value) => { gain.gain.value = value }

///|
#cfg(target="js")
pub extern "js" fn connect(from : @js.Value, to : @js.Value) =
  #| (from, to) => from.connect(to)

///|
#cfg(target="js")
pub extern "js" fn disconnect(node : @js.Value) =
  #| (node) => node.disconnect()

///|
#cfg(target="js")
pub extern "js" fn install_worklet_handler(
  node : AudioWorkletNode,
  handler : (Bytes) -> Unit,
) =
  #| (node, handler) => {
  #|   node.port.onmessage = (event) => {
  #|     const data = event.data;
  #|     handler(new Uint8Array(data.buffer, data.byteOffset, data.byteLength));
  #|   };
  #| }

///|
/// Install the worklet `onmessage` handler with a scheduler-aware emitter.
/// The JS event handler feeds each frame back through Rabbita's scheduler so
/// `MicFrame` reaches `update` instead of being discarded.
#cfg(target="js")
pub fn set_worklet_handler(
  node : AudioWorkletNode,
  emit : @cmd.Emit[Bytes],
) -> @cmd.Cmd {
  @cmd.custom_cmd(fn(scheduler) {
    install_worklet_handler(node, fn(bytes) { scheduler.add(emit(bytes)) })
  })
}

///|
#cfg(target="js")
pub extern "js" fn clear_worklet_handler(node : AudioWorkletNode) =
  #| (node) => { node.port.onmessage = null }

///|
#cfg(target="js")
pub extern "js" fn stream_tracks(
  stream : MediaStream,
) -> FixedArray[MediaStreamTrack] =
  #| (stream) => stream.getTracks()

///|
#cfg(target="js")
pub extern "js" fn stop_track(track : MediaStreamTrack) =
  #| (track) => track.stop()

///|
#cfg(target="js")
pub extern "js" fn track_label(track : MediaStreamTrack) -> String =
  #| (track) => track.label || ""

///|
#cfg(target="js")
pub extern "js" fn close_context(ctx : AudioContext) -> @js.Promise[Unit] =
  #| (ctx) => ctx.close()

///|
#cfg(target="js")
pub extern "js" fn audio_context_destination(ctx : AudioContext) -> @js.Value =
  #| (ctx) => ctx.destination

///|
#cfg(target="js")
pub extern "js" fn audio_node_value(node : @js.Value) -> @js.Value =
  #| (node) => node

///|
#cfg(target="js")
pub extern "js" fn create_audio_buffer(
  ctx : AudioContext,
  frames : Int32,
  rate : Int32,
) -> AudioBuffer =
  #| (ctx, frames, rate) => ctx.createBuffer(1, frames, rate)

///|
#cfg(target="js")
pub extern "js" fn channel_data(
  buffer : AudioBuffer,
  index : Int32,
) -> Float32Channel =
  #| (buffer, index) => buffer.getChannelData(index)

///|
#cfg(target="js")
pub extern "js" fn set_channel_sample(
  channel : Float32Channel,
  index : Int32,
  value : Double,
) =
  #| (channel, index, value) => { channel[index] = value }

///|
#cfg(target="js")
pub extern "js" fn create_buffer_source(
  ctx : AudioContext,
) -> AudioBufferSourceNode =
  #| (ctx) => ctx.createBufferSource()

///|
#cfg(target="js")
pub extern "js" fn set_source_buffer(
  source : AudioBufferSourceNode,
  buffer : AudioBuffer,
) =
  #| (source, buffer) => { source.buffer = buffer }

///|
#cfg(target="js")
pub extern "js" fn start_source(source : AudioBufferSourceNode, at : Double) =
  #| (source, at) => source.start(at)

///|
#cfg(target="js")
pub extern "js" fn stop_source(source : AudioBufferSourceNode) =
  #| (source) => { try { source.stop(); } catch (_) { /* already stopped */ } }

///|
#cfg(target="js")
pub extern "js" fn set_on_ended(
  source : AudioBufferSourceNode,
  handler : () -> Unit,
) =
  #| (source, handler) => { source.onended = () => handler() }

///|
#cfg(target="js")
pub extern "js" fn audio_current_time(ctx : AudioContext) -> Double =
  #| (ctx) => ctx.currentTime

///|
#cfg(target="js")
pub extern "js" fn buffer_duration(buffer : AudioBuffer) -> Double =
  #| (buffer) => buffer.duration
