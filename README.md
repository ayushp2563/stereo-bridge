# Stereo Bridge

Stereo Bridge is a native Mac app that sends audio to speakers from different brands. Use the iPhone as the player, with AirPlay to the Mac, and let the Mac send separate **Left**, **Right**, or **Both** mixes to the speakers. Each output has its own volume and up to 500 ms of added delay.

## Run it

Requires macOS 15 or later. To build from source, install Xcode 16 or newer (or the matching command-line tools) and run:

```sh
./scripts/build-app.sh
open "dist/Stereo Bridge.app"
```

Use the packaged `.app` rather than `swift run`: its bundle includes the purpose string needed for macOS system-audio permission. Pass `--universal` to `build-app.sh` to build for Apple silicon and Intel together. The script signs locally for development; it does not notarize the app for distribution.

## Connect your speakers

1. Pair the UE MEGABOOM and each Soundcore Select 4 Go **directly to the Mac** in System Settings → Bluetooth. If the Soundcores are already linked as a True Wireless Stereo pair, unlink them first to give each unit its own control. Confirm all three appear as connected sound outputs on the Mac.
2. Select the connected speakers in Stereo Bridge. Try the two Soundcores on **Left** and **Right**, and the MEGABOOM on **Center** at a lower volume. Center averages the stereo channels and sends that mono mix to the speaker. **Both** preserves stereo on a stereo endpoint and averages the channels on a mono endpoint. A speaker may also downmix stereo internally.
3. Use **Speaker Test → Channel Check** to try the assignments. A low tone marks Left and a higher tone marks Right. Center will play both tones. If two speakers have identical names, enable them one at a time to identify which is which. For alignment, use **Sync Pulse** as explained below.
4. On the Mac, enable **AirPlay Receiver** in System Settings → General → AirDrop & Handoff (or AirDrop & Continuity, depending on macOS). Keep the iPhone and Mac on the same Wi-Fi network. Play audio on the iPhone, select the Mac in the AirPlay picker, then start Stereo Bridge in **Mac audio / AirPlay** mode. In Spotify or YouTube, use the AirPlay picker from the iPhone’s Control Center if the app’s device picker doesn’t show the Mac.
5. On first live playback, allow Stereo Bridge under System Settings → Privacy & Security → **Screen & System Audio Recording** (or **System Audio Recording Only**), then restart the bridge if prompted. The app forwards Mac system audio while running; it does not save it or send it to any online service. Stop the bridge to restore normal playback.

Spotify and YouTube AirPlay playback and simultaneous streaming to the three physical speakers are hardware checks for the target Mac and iPhone. Speaker Test does not depend on AirPlay or the system-audio permission. If a speaker test works but the live meter stays silent, first play media directly on the Mac, then check AirPlay using the iPhone's Music or Podcasts app before trying the original source. See [Apple’s AirPlay Receiver setup](https://support.apple.com/guide/iphone/stream-video-and-audio-from-your-iphone-iphd668e80e6/ios).

### Playing from a Mac browser

If YouTube Music is already playing in Brave (or another Mac browser), use **Mac Audio / AirPlay**. You don’t need an iPhone or AirPlay for this. Leave **Capture all Mac outputs (adds delay)** off for normal playback. The bridge taps the Mac’s current stereo output directly when possible; the status bar names the captured output while the bridge is running. If a source playing on a separate output isn’t captured, or AirPlay is silent, stop, enable **Capture all Mac outputs**, and restart. If you change the Mac’s default output, restart the bridge so it can tap the new route.

If Start fails, try **Speaker Test** with the same enabled speakers. If that also fails, try one speaker at a time, then add the others; this helps distinguish an incompatible individual route from a limit on simultaneous Bluetooth connections. Copy the full error, including the format details if shown.

### Three speakers and movie audio

The bridge routes a stereo source. **Center** is a blend of Left and Right, not a separate dialogue channel, and the app does not decode Dolby or send rear or height channels. Use **Both** instead of Center if you want to send the full stereo signal to an output.

If opening three Bluetooth streams causes dropouts, try **three speakers on two Mac connections**. [Link the two matching Soundcore Select 4 Go speakers as a TWS pair](https://service.soundcore.com/article-description/Soundcore-Select-4-Go-FAQ), connect only the primary Soundcore to the Mac, and set that output to **Both**. Soundcore then splits Left and Right across the pair. Connect the MEGABOOM separately and set it to **Center**. This gives up individual bridge controls for the two Soundcores, but still uses all three speakers and avoids asking the Mac for three simultaneous Bluetooth audio streams. It does not guarantee that the MEGABOOM will stay in sync.

To compare the speakers' timing, click **Reset Added Delay**, then select **Speaker Test → Sync Pulse** and start with your speakers enabled. The app sends the same short pulse to every speaker regardless of its channel assignment. If it sounds like multiple hits, listen from your seat and add delay to the speaker you hear first. Compare two speakers at a time if it’s hard to tell them apart. Turn down the Center if it dominates after switching back to Mac Audio.

This aligns speakers to the slowest one; it does not reduce your total sound delay or synchronize the speakers' own wireless buffers. If the spacing between hits changes from pulse to pulse or a speaker fades when all three are active, a fixed delay can’t fix it. For movie lip-sync, a shared-clock wired system or a matched wireless home-theater system is a better fit than three independent Bluetooth outputs.

### If a speaker is silent or the sound is muffled

1. Stop the bridge and select that speaker in System Settings → Sound → Output. Play the same track directly in Brave. If it is also silent there, check the speaker’s own volume and Bluetooth connection before changing bridge settings.
2. In Stereo Bridge, enable only that speaker, select **Both**, reset any added delay, and run **Speaker Test → Channel Check**. Then enable the others. While running with more than one output, **Solo** mutes the other app outputs temporarily and leaves their settings intact. **Sending audio** means the bridge wrote a signal into that output’s Core Audio buffers; it cannot tell whether the Bluetooth speaker actually played it. **No output buffers** means macOS isn’t giving the app usable buffers for that speaker. Include this indicator and the displayed rate when reporting a problem.
3. If music sounds clear on one speaker but hollow when several play, start with the two Soundcores on **Left** and **Right**, leaving the MEGABOOM off. With more than one speaker reproducing the same signal, different arrival times can make it sound hollow or doubled. Add delay only to the earlier speaker; **Reset Added Delay** returns selected outputs to zero. If one speaker sounds muffled even when playing alone, check System Settings → Sound → Input for a Bluetooth microphone in use and try switching input to the Mac’s microphone.
4. Added delay can line up speakers with each other, but cannot undo Bluetooth playback delay relative to video.

## Limits

- The Mac must expose a separate mono or stereo device for each independently controlled speaker. Pairing alone does not guarantee simultaneous playback. If a third output does not start reliably, test two outputs first.
- The app uses Core Audio drift compensation, but Bluetooth speakers introduce their own buffering. The delay sliders can hold back earlier speakers; they cannot speed up slower ones or guarantee perfect alignment after a reconnect. AirPlay and Bluetooth can also add noticeable video lip-sync delay.
- On the development Mac, a 48 kHz virtual loopback test measured about 22 ms added by tapping the active output versus 87 ms with an all-outputs tap. These figures do not include Bluetooth playback or iPhone AirPlay and are not estimates for physical speakers.
- When a route disconnects or changes format, reconnect it and restart the bridge. If macOS changes a Bluetooth speaker to a hands-free profile, close apps using the speaker’s microphone, select the Mac microphone as the input, and reconnect the speaker.

## Development

```sh
swift test
STEREO_BRIDGE_TEST_OUTPUT='BlackHole 2ch' swift test
```

The second command opts into a Core Audio smoke test that opens the named output and plays the test tone. You can substitute an output name on your Mac. Tests exercise routing, mono mixdown, delay, live control transitions, and rejection of an unexpected or mirrored aggregate channel layout.

The bridge uses a private [Core Audio process tap](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) that excludes its own output. By default it taps the current device’s native stereo stream without asking Core Audio to mix across outputs. It falls back to the global stereo tap when direct capture is unsupported. A private aggregate device exposes separate hardware channels and supplies one render callback. The bridge handles floating-point and signed-integer PCM and interpolates if the device or tap returns a different frame count within the same I/O cycle. It doesn't change your devices' sample rates, install a virtual driver, or change the Mac’s default output.
