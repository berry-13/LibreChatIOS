import CoreTransferable
import DesignKit
import LibreChatDomain
import SwiftUI

/// Hard ceiling for whole-file imports: server limits produce their own
/// precise rejections, but nothing may materialize an unbounded file.
/// File-scope (not MainActor-isolated) so the Transferable import closure
/// can enforce it from any executor.
let maximumPhotoImportBytes = 200 * 1_048_576

/// Copies a provider photo in bounded chunks so a panorama, RAW, or hostile
/// provider can never materialize unbounded temporary storage: the copy aborts
/// (and cleans up) the moment the import ceiling is crossed.
private func boundedPhotoCopy(from source: URL, to destination: URL, limit: Int) throws {
    guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    let output = try FileHandle(forWritingTo: destination)
    var written = 0
    do {
        while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
            written += chunk.count
            if written > limit { throw PhotoImportTooLarge(limit: limit) }
        }
        try output.close()
    } catch {
        try? output.close()
        try? FileManager.default.removeItem(at: destination)
        throw error
    }
}

/// Photos-library providers advertise image content, not raw URL
/// transferables, so the picker loads through an image FileRepresentation
/// that hands back a bounded, deletable file copy.
struct PhotoAssetFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .image) { asset in
            SentTransferredFile(asset.url)
        } importing: { received in
            let extensionSuffix = received.file.pathExtension.isEmpty
                ? "img" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory
                .appending(path: "photo-import-\(UUID().uuidString).\(extensionSuffix)")
            try boundedPhotoCopy(
                from: received.file,
                to: copy,
                limit: maximumPhotoImportBytes
            )
            return Self(url: copy)
        }
    }
}
