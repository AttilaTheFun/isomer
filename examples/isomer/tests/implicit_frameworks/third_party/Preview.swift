// A third-party library that previews files with Quick Look, written for
// Apple's platforms: it imports QuickLook and SwiftUI, and its BUILD file
// names neither.
import Foundation
import QuickLook
import SwiftUI

/// A list of files, one previewed when tapped.
public struct FilePreviews: View {
    let files: [URL]
    @State private var previewed: URL?

    public init(files: [URL]) {
        self.files = files
    }

    public var body: some View {
        VStack(spacing: 8) {
            ForEach(files, id: \.self) { file in
                Button(file.lastPathComponent) { previewed = file }
            }
        }
        .quickLookPreview($previewed, in: files)
    }
}
