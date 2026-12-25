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
    @State private var picking = false
    @State private var item: PhotosPickerItem?

    var body: some View {
        Button(item == nil ? "Choose" : "Choose Another") { picking = true }
            .photosPicker(isPresented: $picking, selection: $item, matching: .images)
    }
}
