// Core Location, AVFoundation and QuickLook by their own names, with no
// dependency named: on Android and the web the toolchain supplies them,
// built resilient too.
public import AVFoundation
public import CoreLocation
public import Foundation
public import QuickLook
public import SwiftUI

public func resilientDistance(_ from: CLLocation, _ to: CLLocation) -> CLLocationDistance {
    from.distance(from: to)
}

public func resilientFormat(_ rate: Double) -> AVAudioFormat? {
    AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)
}

public func resilientPreview<Content: View>(_ content: Content, _ item: Binding<URL?>) -> some View {
    content.quickLookPreview(item)
}
