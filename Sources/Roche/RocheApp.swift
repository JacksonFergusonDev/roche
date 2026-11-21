import RocheCore
import SwiftUI

@main
struct RocheApp: App {
    var body: some Scene {
        MenuBarExtra("Roche", systemImage: "gauge.with.dots.needle.33percent") {
            Text("Roche is not built yet.")
            Divider()
            Button("Quit Roche") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}
