import CoreTransferable
import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A picked or dropped image, by its file's name.
struct DroppedImage: Transferable {
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            DroppedImage(name: received.file.lastPathComponent)
        }
    }
}

/// A view that takes one from the photo picker.
struct ImagePicker: View {
    @State private var item: PhotosPickerItem?
    @State private var name = "None"

    var body: some View {
        PhotosPicker("Choose", selection: $item, matching: .images)
            .onChange(of: item) { _, item in
                Task { @MainActor in
                    name = (try? await item?.loadTransferable(type: DroppedImage.self))?.name ?? "None"
                }
            }
        Text(name)
    }
}
