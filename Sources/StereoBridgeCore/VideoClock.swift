import CoreAudio
import Foundation

public struct SavedAudioOutput: Equatable, Sendable {
    public let uid: String

    public init(uid: String) {
        self.uid = uid
    }
}

/// A silent output that reports the speaker delay browsers should wait for.
/// Chromium adds `kAudioDevicePropertyLatency` to the playout time, so setting
/// this device as the Mac output holds the picture back by that delay.
public enum VideoClock {
    public static let deviceUID = "com.stereobridge.video"
    public static let deviceName = "Stereo Bridge Video"
    public static let driverName = "StereoBridgeVideo.driver"
    public static let maximumLatencyMilliseconds = 2_000

    public static var latencyFile: URL {
        URL(fileURLWithPath: "/Users/Shared/Stereo Bridge/video-latency")
    }

    public static func isAvailable() -> Bool {
        device() != nil
    }

    public static func currentOutputUID() -> String? {
        guard let current = try? HAL.defaultOutputDevice(),
              let uid = try? HAL.value(current, kAudioDevicePropertyDeviceUID, "" as CFString) else { return nil }
        return uid as String
    }

    public static func writtenLatencyMilliseconds() -> Int {
        guard let text = try? String(contentsOf: latencyFile, encoding: .utf8),
              let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return 0 }
        return min(max(value, 0), maximumLatencyMilliseconds)
    }

    public static func setLatency(milliseconds: Int) throws {
        let value = min(max(milliseconds, 0), maximumLatencyMilliseconds)
        let directory = latencyFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "\(value)\n".write(to: latencyFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: latencyFile.path)
    }

    /// Makes the clock the Mac output and reports `latencyMilliseconds`.
    /// Returns the output that was selected before, unless it was already the clock.
    public static func activate(latencyMilliseconds: Int) throws -> SavedAudioOutput? {
        guard let clock = device() else {
            throw AudioFailure("Stereo Bridge Video isn’t installed yet.")
        }
        try setLatency(milliseconds: latencyMilliseconds)
        let current = try HAL.defaultOutputDevice()
        let currentUID = try HAL.value(current, kAudioDevicePropertyDeviceUID, "" as CFString) as String
        try setDefaultOutput(clock)
        if currentUID == deviceUID || currentUID.isEmpty { return nil }
        return SavedAudioOutput(uid: currentUID)
    }

    public static func restore(_ saved: SavedAudioOutput?) {
        try? setLatency(milliseconds: 0)
        guard let saved, let clock = device(),
              let current = try? HAL.defaultOutputDevice(), current == clock,
              let previous = device(uid: saved.uid) else { return }
        try? setDefaultOutput(previous)
    }

    public static func install(driver: URL) async throws {
        if isAvailable() { return }
        guard FileManager.default.fileExists(atPath: driver.path) else {
            throw AudioFailure("This copy of Stereo Bridge doesn’t include the video driver.")
        }
        try installWithAdministrator(driver)
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if isAvailable() { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw AudioFailure("The video driver was installed, but macOS hasn’t loaded Stereo Bridge Video yet. Quit and reopen Stereo Bridge, then start again.")
    }

    static func device() -> AudioObjectID? {
        device(uid: deviceUID)
    }

    private static func device(uid: String) -> AudioObjectID? {
        guard let devices = try? HAL.ids(HAL.system, kAudioHardwarePropertyDevices) else { return nil }
        return devices.first { device in
            (try? HAL.value(device, kAudioDevicePropertyDeviceUID, "" as CFString) as String) == uid
                && (try? HAL.value(device, kAudioDevicePropertyDeviceIsAlive, UInt32(0))) == 1
        }
    }

    private static func setDefaultOutput(_ device: AudioObjectID) throws {
        var property = HAL.address(kAudioHardwarePropertyDefaultOutputDevice)
        var value = device
        try HAL.check(
            AudioObjectSetPropertyData(HAL.system, &property, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value),
            "Could not choose Stereo Bridge Video as the Mac’s sound output"
        )
    }

    private static func installWithAdministrator(_ driver: URL) throws {
        let script = FileManager.default.temporaryDirectory
            .appendingPathComponent("stereo-bridge-install-video-\(UUID().uuidString).sh")
        let body = """
        #!/bin/bash
        set -euo pipefail
        SRC=\(shellQuote(driver.path))
        DEST="/Library/Audio/Plug-Ins/HAL/\(driverName)"
        rm -rf "$DEST"
        cp -R "$SRC" "$DEST"
        chown -R root:wheel "$DEST"
        chmod -R go-w "$DEST"
        killall coreaudiod || true
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e",
            "do shell script \"/bin/bash \" & quoted form of \"\(script.path)\" with administrator privileges"
        ]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let detail = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if detail.localizedCaseInsensitiveContains("cancel") || process.terminationStatus == 1 && detail.isEmpty {
                throw AudioFailure("Video mode needs the Stereo Bridge Video driver. The Mac password prompt was cancelled.")
            }
            throw AudioFailure(detail.isEmpty
                ? "Could not install the Stereo Bridge Video driver."
                : "Could not install the Stereo Bridge Video driver. \(detail)")
        }
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
