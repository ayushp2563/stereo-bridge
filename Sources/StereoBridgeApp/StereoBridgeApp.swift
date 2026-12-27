import SwiftUI

@main
struct StereoBridgeApp: App {
    var body: some Scene {
        Window("Stereo Bridge", id: "bridge") {
            BridgeView()
        }
        .defaultSize(width: 720, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            // The default item opens an empty "Help isn't available" alert.
            CommandGroup(replacing: .help) {
                if let website = Self.website {
                    Link("Stereo Bridge Help", destination: website.appending(path: "support.html"))
                    Link("Privacy Policy", destination: website.appending(path: "privacy.html"))
                }
            }
        }
    }

    /// Set by `scripts/release.sh`; development builds have no website.
    private static let website = (Bundle.main.object(forInfoDictionaryKey: "StereoBridgeWebsite") as? String)
        .flatMap(URL.init(string:))
}
