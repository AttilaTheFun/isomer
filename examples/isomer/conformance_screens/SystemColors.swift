import SwiftUI

/// The two of UIKit's colours these screens name, `Color(.systemBackground)`:
/// Isomer has no UIKit. Their light values, as every screen that uses them is
/// a light one.
struct UIColor {
    let red, green, blue: Double

    static let systemBackground = UIColor(red: 1, green: 1, blue: 1)
    static let secondarySystemBackground = UIColor(red: 242 / 255, green: 242 / 255, blue: 247 / 255)
}

extension Color {
    init(_ color: UIColor) {
        self.init(red: color.red, green: color.green, blue: color.blue)
    }
}
