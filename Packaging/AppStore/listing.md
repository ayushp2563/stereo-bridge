# App Store Connect answers

Copy these into App Store Connect. Replace the values in capitals.

## App information

| Field | Value |
| --- | --- |
| Platform | macOS |
| Name | Stereo Bridge |
| Subtitle | Play audio on every speaker |
| Bundle ID | com.stereobridge.mac |
| SKU | stereo-bridge-mac |
| Primary category | Music |
| Secondary category | Utilities |
| Privacy policy URL | WEBSITE_URL/privacy.html |
| Support URL | WEBSITE_URL/support.html |
| Marketing URL | WEBSITE_URL |
| Copyright | 2026 YOUR_NAME |

**Age rating:** the app has no content of its own, web access, chat, or purchases, so answer None or No throughout.

**App privacy:** choose "No, we do not collect data from this app." This is accurate while the app sends nothing off the Mac. Change it if you add analytics or crash reporting.

**Content rights:** the app does not contain, show, or access third-party content of its own. It plays what the user already has playing.

**Screenshots:** upload both files in `screenshots/`. They are 1280 × 800, a size Apple accepts for Mac.

## Promotional text

Turn the speakers you already own into one system. Send dialogue to the middle, stereo to the sides, and let Auto Sync line them up.

## Description

Stereo Bridge plays your Mac's audio on several speakers at the same time, even when they come from different brands.

CHOOSE WHAT EACH SPEAKER PLAYS
Set every speaker to Left, Center, Right, Both, or Surround. Each has its own volume, bass, treble, and delay.

MOVIE SURROUND
Movie Surround works with ordinary stereo sound. It moves dialogue to your center speaker, widens the stereo sides, and adds room ambience. Use the slider to set how strong it is.

AUTO SYNC
Bluetooth speakers play with different delays. Auto Sync plays a few short chirps, times them with your Mac's microphone, and holds back the faster speakers to match the slowest one.

CHECK YOUR SETUP
Test channels, compare timing, or solo one speaker while the others stay quiet.

PRIVATE
Audio is processed on your Mac as it plays. Nothing is saved or uploaded, and there is no account.

GOOD TO KNOW
- Requires macOS 15 or later.
- Each speaker must appear as its own output in macOS. A linked stereo pair appears as one output.
- The number of Bluetooth speakers that play reliably together depends on your Mac and speakers.
- Bluetooth adds delay, so video can be slightly out of step with sound.
- Movie Surround creates its effect from stereo. It does not decode multichannel surround formats.

## Keywords

bluetooth,multi,output,surround,sync,delay,audio,router,center,channel,music,movie,sound,mixer

## App Review notes

Stereo Bridge sends the Mac's audio to two or more outputs at once. No account is needed.

To test:
1. Connect a second output, such as a Bluetooth speaker or wired headphones, so that at least two outputs are listed. A single output also works for everything except Auto Sync.
2. Turn on the outputs. Play any audio on the Mac, then click Start.
3. macOS asks to allow system audio recording. This is needed to receive the audio that the app forwards to the outputs.
4. Click Auto Sync. macOS asks for the microphone. The app plays chirps through each speaker and uses the built-in microphone to measure their delay.

Without any other audio, choose Speaker Test, turn on an output, and click Start.

Audio is processed in memory and is never saved or sent anywhere. The window shows when the bridge is running and when Auto Sync is listening. The microphone is used only during Auto Sync. If a selected output has its own input, such as a USB audio interface, macOS may ask for the microphone at Start. The app disables that input.

The app uses public Core Audio process taps (AudioHardwareCreateProcessTap). It installs no driver, extension, or helper.

The privacy policy is in the Help menu.
