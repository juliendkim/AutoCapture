import SwiftUI

@main
struct AutoCaptureApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .fixedSize()
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentSize)
    }
}
