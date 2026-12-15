# Gesture Studio

Play a melody with one hand or sing into a live band. In **Live → Conduct**, choose **Hand** to play the note lanes or **Voice** to sing. Move your hand vertically to set the mix level. The note and chord readouts show what the band is following.

**Demo** plays the included vocal performance. You can click the note pads in Hand mode before opening the camera. **Songs** opens a recording from disk for chord analysis, harmony generation, and WAV export.

## Build

Requires Apple Silicon, macOS 15 or later, and the Xcode command-line tools.

```sh
./build-app.sh
open 'build/Gesture Studio.app'
```

The build also produces `build/Gesture Studio.zip`. Camera access is used for hand tracking. Voice mode uses the microphone and starts monitoring muted on built-in speakers.

In Live, **Device setup** shows the camera and microphone permissions and the devices macOS has selected. Use **Open Privacy Settings** when permission is denied. After changing access or reconnecting a device, return to Gesture Studio and use **Recheck**, then start or retry the affected device. In Songs, the camera setup is available from the hand controls when the camera needs attention. Both setup views work without starting capture.

## Test

```sh
./test.sh                # offline gesture, audio, and song regressions
./test.sh --audio-smoke  # also start the muted native output graph and bundled demo
```

The offline suite runs without an audio device or sensor access. The smoke test needs a macOS sound output and leaves the camera and microphone off. For a hardware check, start Hand mode with one hand in view. Move across the note lanes, raise and lower your hand, then take it out of frame. Test Voice separately with headphones and verify that the sung note, chords, and mute control respond.

Demo audio credits are in [Demo Credits.txt](Resources/Demo%20Credits.txt).
