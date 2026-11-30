import SwiftUI
import TMacsCore

@main
struct TMacsApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 8) {
            Text("TMacs").font(.largeTitle.bold())
            Text("Core \(TMacsCore.version)").foregroundStyle(.secondary)
        }
        .frame(minWidth: 480, minHeight: 320)
    }
}
