import BitSpringModel
import SwiftUI

// The main states on the stand-in core (FakeBackend's scenes), as `-demo` shows them in the apps.

/// The app in `scene`, started, on the face or tab asked for.
@MainActor
private func demoApp(_ scene: DemoScene, face: String = "signal", tab: AppTab = .player, sheet: AppSheet? = nil, language: String? = nil) -> some View {
    var settings: [String: JSONValue] = ["npFace": .string(face), "screen": .string(tab.rawValue)]
    if let language { settings["language"] = .string(language) }
    let model = AppModel.demo(scene, settings: settings)
    model.sheet = sheet
    model.start()
    return RootView(model: model)
}

#Preview("Signal, bit-perfect") { demoApp(.bitPerfect) }
#Preview("Cover, processed") { demoApp(.processed, face: "cover") }
#Preview("DSD over DoP") { demoApp(.dsd) }
#Preview("Nothing playing") { demoApp(.none) }
#Preview("Output error") { demoApp(.error) }
#Preview("Queue couldn't go on") { demoApp(.advance, face: "cover") }
#Preview("Queue with the mini player") { demoApp(.bitPerfect, tab: .queue) }
#Preview("Output sheet") { demoApp(.bitPerfect, sheet: .output) }
#Preview("Settings") { demoApp(.bitPerfect, sheet: .settings) }
#Preview("Sleep timer") { demoApp(.bitPerfect, sheet: .sleep) }
#Preview("Arabic") { demoApp(.bitPerfect, language: "ar") }
