// AudioWorklet processor entry. The class shell is the smallest possible
// extern edge to `registerProcessor`; all PCM conversion is MoonBit code.

///|
let samples : Array[Byte] = []

///|
let post : Ref[((Bytes) -> Unit)?] = Ref(None)

///|
#cfg(target="js")
extern "js" fn register_processor(
  name : String,
  on_frames : (FixedArray[Double]) -> Unit,
  set_post : ((Bytes) -> Unit) -> Unit,
) =
  #| (name, on_frames, set_post) => {
  #|   class PcmCapture extends AudioWorkletProcessor {
  #|     constructor() {
  #|       super();
  #|       set_post((bytes) => this.port.postMessage(bytes));
  #|     }
  #|     process(inputs) {
  #|       const channel = inputs[0] && inputs[0][0];
  #|       if (channel) on_frames(channel);
  #|       return true;
  #|     }
  #|   }
  #|   registerProcessor(name, PcmCapture);
  #| }

///|
fn capture(frames : FixedArray[Double]) -> Unit {
  for index = 0; index < frames.length(); index = index + 1 {
    let value = frames[index]
    let clamped = if value < -1.0 {
      -1.0
    } else if value > 1.0 {
      1.0
    } else {
      value
    }
    let pcm = if clamped < 0.0 {
      (clamped * 32768.0).to_int()
    } else {
      (clamped * 32767.0).to_int()
    }
    samples.push((pcm & 0xffff).to_byte())
    samples.push(((pcm >> 8) & 0xff).to_byte())
  }
  if samples.length() >= 3200 {
    let bytes = Bytes::from_array(samples)
    match post.val {
      Some(publish) => publish(bytes)
      None => ()
    }
    samples.clear()
  }
}

///|
fn main {
  register_processor("pcm-capture", capture, fn(publish) {
    post.val = Some(publish)
  })
}
