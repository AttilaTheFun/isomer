// The app: its own code names Isomer's SwiftUI (as every Isomer app does),
// and shows the third-party libraries' views, whose SwiftUI, QuickLook,
// CoreLocation and AVFoundation are the toolchain's implicit ones: one build
// of each, reached both ways.
import Foundation
import SwiftUI
import ThirdPartyGreeting
import ThirdPartyPreview
import ThirdPartyRecorder
import ThirdPartyWhereabouts

@main
struct ImplicitFrameworksApp: App {
    let whereabouts = Whereabouts()
    let recorder = Recorder()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 12) {
                Greeting(name: "Isomer")
                FilePreviews(files: [URL(fileURLWithPath: "/tmp/notes.txt")])
                Button("Where am I?") { whereabouts.start() }
                Button("Listen") { try? recorder.start { _ in } }
                Text("Speech format: \(Recorder.speechFormat.map { "\(Int($0.sampleRate)) Hz" } ?? "none")")
            }
        }
    }
}
