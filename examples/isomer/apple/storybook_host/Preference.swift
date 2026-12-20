// Compiled in both Apple configurations. The process reads its renderer
// once, while the picker always edits the choice for the next process.
import Foundation

enum StorybookPreference {
    static let key = "dev.isomer.storybook.graphics.nextRenderer"

    static var next: String {
        UserDefaults.standard.string(forKey: key) == "metal" ? "metal" : "component"
    }

    static func save(_ value: String) {
        guard value == "metal" || value == "component" else { return }
        UserDefaults.standard.set(value, forKey: key)
    }
}
