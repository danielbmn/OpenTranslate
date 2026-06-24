import SwiftUI

@main
struct OpenTranslateApp: App {
    init() {
        MLXMemoryGate.configureAtLaunch()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
