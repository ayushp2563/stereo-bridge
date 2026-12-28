# Stereo Bridge

Stereo Bridge is a native Mac app that sends audio to speakers from different brands. Play from a Mac browser, or AirPlay from an iPhone to the Mac, and choose what each speaker plays: **Left**, **Center**, **Right**, **Both**, or **Surround**. **Movie Surround** gives dialogue its own speaker, and **Auto Sync** uses the Mac's microphone to line the speakers up. Each output also has its own volume, bass, treble, and up to 500 ms of added delay.

## Download

Get the app and install steps from the [Stereo Bridge website](https://ayushp2563.github.io/stereo-bridge/).

## Build from source

Requires macOS 15 or later. To build from source, install Xcode 16 or newer (or the matching command-line tools) and run:

```sh
./scripts/build-app.sh
open "dist/Stereo Bridge.app"
```

Use the packaged `.app` rather than `swift run`: its bundle includes the purpose string needed for macOS system-audio permission. Pass `--universal` to `build-app.sh` to build for Apple silicon and Intel together. The script signs locally for development. To update the download on the website, see [Publishing](Packaging/PUBLISHING.md).

## Connect your speakers

1. Link the two Soundcore Select 4 Go speakers [as a TWS pair](https://service.soundcore.com/article-description/Soundcore-Select-4-Go-FAQ), then connect the pair and the UE MEGABOOM to the Mac in System Settings → Bluetooth. The linked pair shows up as one output. This uses two Bluetooth audio streams instead of three, which is less likely to drop out.
2. In Stereo Bridge, enable both outputs. Set the Soundcore pair to **Both**, not Left or Right: the pair splits the two sides itself. Set the MEGABOOM to **Center** and put it between them.
3. Start the bridge, put the Mac where you sit, and click **Auto Sync**. See below for details.
4. On the Mac, enable **AirPlay Receiver** in System Settings → General → AirDrop & Handoff (or AirDrop & Continuity, depending on macOS). Keep the iPhone and Mac on the same Wi-Fi network. Play audio on the iPhone, select the Mac in the AirPlay picker, then start Stereo Bridge in **Mac audio / AirPlay** mode. In Spotify or YouTube, use the AirPlay picker from the iPhone’s Control Center if the app’s device picker doesn’t show the Mac.
5. On first live playback, allow Stereo Bridge under System Settings → Privacy & Security → **Screen & System Audio Recording** (or **System Audio Recording Only**), then restart the bridge if prompted. The app forwards Mac system audio while running; it does not save it or send it to any online service. Stop the bridge to restore normal playback.

Spotify and YouTube AirPlay playback and simultaneous streaming to the three physical speakers are hardware checks for the target Mac and iPhone. Speaker Test does not depend on AirPlay or the system-audio permission. If a speaker test works but the live meter stays silent, first play media directly on the Mac, then check AirPlay using the iPhone's Music or Podcasts app before trying the original source. See [Apple’s AirPlay Receiver setup](https://support.apple.com/guide/iphone/stream-video-and-audio-from-your-iphone-iphd668e80e6/ios).

### Playing from a Mac browser

If YouTube Music is already playing in Brave (or another Mac browser), use **Mac Audio / AirPlay**. You don’t need an iPhone or AirPlay for this. Leave **Capture all Mac outputs (adds delay)** off for normal playback. The bridge taps the Mac’s current stereo output directly when possible; the status bar names the captured output while the bridge is running. If a source playing on a separate output isn’t captured, or AirPlay is silent, stop, enable **Capture all Mac outputs**, and restart. If you change the Mac’s default output, restart the bridge so it can tap the new route.

If Start fails, try **Speaker Test** with the same enabled speakers. If that also fails, try one speaker at a time, then add the others; this helps distinguish an incompatible individual route from a limit on simultaneous Bluetooth connections. Copy the full error, including the format details if shown.

### Movie Surround

Movie Surround works on any stereo source. It finds the sound that is the same in Left and Right, which in films is mostly dialogue, sends it to the **Center** speaker, and turns it down in the other speakers. It also widens the stereo sides and adds room ambience. The slider sets how strong this is.

- **Center** plays dialogue and bass.
- **Left**, **Right**, and **Both** play the stereo sides and ambience. Use **Both** for a linked pair.
- **Surround** plays only ambience, for a speaker beside or behind you.

If no speaker is on Center, dialogue stays in the other speakers. With Movie Surround off, Center is a plain blend of Left and Right. The app does not decode Dolby Atmos or discrete 5.1 tracks, because macOS hands it a stereo mix.

### Auto Sync

Auto Sync mutes your audio for a few seconds, plays chirps through each speaker in turn, and times them with the Mac's built-in microphone. It then delays the faster speakers to match the slowest one. Allow the microphone when macOS asks. Recordings stay in memory and are discarded after each measurement. macOS may also ask for the microphone at Start if a selected output has its own input, such as a USB audio interface. The app turns that input off.

- Run it again after you reconnect or move a speaker, because Bluetooth delay can change. **Run Auto Sync every time the bridge starts** does this for you.
- If it reports that a speaker was not heard, turn that speaker up, move the Mac closer, and keep the room quiet. If it reports an unsteady delay, reconnect that speaker; a fixed delay can't correct one that keeps changing.
- To check by ear, use **Speaker Test → Sync Pulse**.

**For video,** leave **Video mode** on. The first start asks for the Mac password and installs a silent output named Stereo Bridge Video. The bridge makes that the Mac’s sound output and reports the speaker delay, so a browser can hold the picture until the sound is heard. Run Auto Sync, then pause and play the video again. Stop the bridge to restore the previous output. If Video mode is off, choose the slowest speaker as the Mac’s sound output instead. Some players ignore the reported delay.

### If a speaker is silent or the sound is muffled

1. Stop the bridge and select that speaker in System Settings → Sound → Output. Play the same track directly in Brave. If it is also silent there, check the speaker’s own volume and Bluetooth connection before changing bridge settings.
2. In Stereo Bridge, enable only that speaker, select **Both**, reset any added delay, and run **Speaker Test → Channel Check**. Then enable the others. While running with more than one output, **Solo** mutes the other app outputs temporarily and leaves their settings intact. **Sending audio** means the bridge wrote a signal into that output’s Core Audio buffers; it cannot tell whether the Bluetooth speaker actually played it. **No output buffers** means macOS isn’t giving the app usable buffers for that speaker. Include this indicator and the displayed rate when reporting a problem.
3. If music sounds clear on one speaker but hollow when several play, run **Auto Sync**. When several speakers play the same sound at different times, it can sound hollow or doubled. **Reset Added Delay** returns selected outputs to zero. Use each speaker's **Bass** and **Treble** to match its tone to the others. If one speaker sounds muffled even when playing alone, check System Settings → Sound → Input for a Bluetooth microphone in use and try switching input to the Mac’s microphone.
4. Added delay can line up speakers with each other, but cannot undo Bluetooth playback delay relative to video.

## Limits

- The Mac must expose a separate mono or stereo device for each independently controlled speaker. Pairing alone does not guarantee simultaneous playback. If a third output does not start reliably, test two outputs first.
- The app uses Core Audio drift compensation, but Bluetooth speakers introduce their own buffering. Added delay can hold back earlier speakers; it cannot speed up slower ones, so the total delay is that of the slowest speaker. AirPlay and Bluetooth can also add noticeable video lip-sync delay.
- On the development Mac, a 48 kHz virtual loopback test measured about 22 ms added by tapping the active output versus 87 ms with an all-outputs tap. These figures do not include Bluetooth playback or iPhone AirPlay and are not estimates for physical speakers.
- If one selected speaker cannot start, the bridge plays the others and names the one it skipped. When a speaker disconnects or reconnects, the bridge restarts with the selected speakers that are connected. If macOS changes a Bluetooth speaker to a hands-free profile, close apps using the speaker’s microphone, select the Mac microphone as the input, and reconnect the speaker.

## Development

```sh
swift test
STEREO_BRIDGE_TEST_OUTPUT='BlackHole 2ch' swift test
```

The second command opts into a Core Audio smoke test that opens the named output and plays the test tone. You can substitute an output name on your Mac. Tests exercise routing, mono mixdown, delay, dialogue separation, tone controls, chirp timing with echoes and noise, live control transitions, and rejection of an unexpected or mirrored aggregate channel layout.

The bridge uses a private [Core Audio process tap](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) that excludes its own output. By default it taps the current device’s native stereo stream without asking Core Audio to mix across outputs. It falls back to the global stereo tap when direct capture is unsupported. A tap of Stereo Bridge Video stays silent, so the bridge uses that global tap whenever this device is the Mac output. A private aggregate device exposes separate hardware channels and supplies one render callback. The bridge handles floating-point and signed-integer PCM and interpolates if the device or tap returns a different frame count within the same I/O cycle. It doesn't change your speakers' sample rates. Video mode installs `StereoBridgeVideo.driver`, a silent clock based on Apple’s NullAudio sample, and selects it as the Mac output while the bridge is running. The driver source is in `Driver/`.
