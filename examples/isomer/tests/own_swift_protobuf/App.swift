// An app that uses SwiftProtobuf itself, beside Isomer's SwiftUI.
import SwiftProtobuf
import SwiftUI

@main
struct OwnSwiftProtobufApp: App {
    private var message: String {
        let stamp = Google_Protobuf_Timestamp.with { $0.seconds = 1_798_000_000 }
        guard let bytes: [UInt8] = try? stamp.serializedBytes(),
              let read = try? Google_Protobuf_Timestamp(serializedBytes: bytes)
        else { return "unreadable" }
        return (try? read.jsonString()) ?? "no JSON"
    }

    var body: some Scene {
        WindowGroup { Text(message) }
    }
}
