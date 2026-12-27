import SwiftUI

@main
struct StereoBridgeApp: App {
    var body: some Scene {
        Window("Stereo Bridge", id: "bridge") {
            BridgeView()
        }
        .defaultSize(width: 720, height: 820)
        .windowResizability(.contentMinSize)
    }
}
