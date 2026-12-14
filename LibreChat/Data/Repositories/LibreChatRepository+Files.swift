import Foundation
import LibreChatDomain
import LibreChatProtocol

extension LibreChatRepository {
    func fileLibrary() async throws -> FileLibrarySnapshot {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let records = try await runtime.restClient.send(LibreChatFilesAPI.catalog())
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw LibreChatProtocolError.unsupported(
                "The active LibreChat account changed while files were being loaded."
            )
        }
        return LibreChatFileCatalogMapper.snapshot(from: records)
    }

    func filePreview(fileID: String) async throws -> FilePreviewSnapshot {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let response = try await runtime.restClient.send(
            LibreChatFilesAPI.preview(fileID: fileID)
        )
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw LibreChatProtocolError.unsupported(
                "The active LibreChat account changed while the file preview was being loaded."
            )
        }
        return try response.domainModel(expectedFileID: fileID)
    }

    func downloadFile(_ item: FileLibraryItem) async throws -> DownloadedLibraryFile {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        let requestedTransferEpoch = fileTransferEpoch
        let downloaded = try await fileTransfer.downloadLibraryFile(
            item,
            profileID: requestedProfileID,
            accountID: requestedAccountID
        )
        guard profile.id == requestedProfileID,
              accountID == requestedAccountID,
              fileTransferEpoch == requestedTransferEpoch else {
            try? FileManager.default.removeItem(at: downloaded.localURL)
            throw LibreChatProtocolError.unsupported(
                "The file download no longer belongs to the active app session."
            )
        }
        return downloaded
    }

    func deleteFile(_ item: FileLibraryItem) async throws -> FileLibraryDeletionResult {
        let requestedProfileID = profile.id
        let requestedAccountID = try activeAccountID()
        // The identity rules for owner deletion still apply; the request is the
        // web's move to Trash, which a restore can undo.
        _ = try LibreChatFilesAPI.delete(item)
        let request = LibreChatFileTrashAPI.moveToTrash(fileID: item.id)
        guard fileDeletionIDs.insert(item.id).inserted else {
            throw FileLibraryError.deletionInProgress
        }
        defer { fileDeletionIDs.remove(item.id) }

        var attempt: FileLibraryDeletionResult.Attempt = .accepted
        do {
            _ = try await runtime.restClient.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if error.isUnauthorized { throw error }
            if case LibreChatProtocolError.httpStatus(403, _, _) = error { throw error }
            if case LibreChatProtocolError.httpStatus(let status, _, _) = error,
               (400..<500).contains(status) {
                attempt = .rejected
            } else {
                attempt = .deliveryUncertain
            }
        }

        let records: [LibreChatFileDTO]
        do {
            records = try await runtime.restClient.send(LibreChatFilesAPI.catalog())
        } catch {
            if error.isUnauthorized { throw error }
            throw FileLibraryError.deletionVerificationRequired
        }

        guard profile.id == requestedProfileID,
              accountID == requestedAccountID else {
            throw LibreChatProtocolError.unsupported(
                "The active LibreChat account changed while the file deletion was being verified."
            )
        }

        let snapshot = LibreChatFileCatalogMapper.snapshot(from: records)
        let disposition: FileLibraryDeletionResult.Disposition = records.contains {
            $0.fileID == item.id
        } ? .retained : .deleted
        return FileLibraryDeletionResult(
            disposition: disposition,
            attempt: attempt,
            snapshot: snapshot
        )
    }

    /// Fetches raw bytes for a server-hosted entity image (agent avatars,
    /// spec and endpoint icons) through the profile's authenticated transport.
    /// Servers with secure image links reject plain image requests without the
    /// session's refresh cookie, so same-origin assets ride the cookie jar;
    /// other-origin assets (public CDNs) use a plain fetch.
    func imageData(at url: URL) async throws -> Data {
        let maximumImageBytes = 25 * 1_048_576
        let baseComponents = URLComponents(url: profile.baseURL, resolvingAgainstBaseURL: false)
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        func defaultPort(for scheme: String?) -> Int {
            scheme?.lowercased() == "http" ? 80 : 443
        }
        if let components,
           let baseComponents,
           components.scheme?.lowercased() == baseComponents.scheme?.lowercased(),
           components.host?.lowercased() == baseComponents.host?.lowercased(),
           (components.port ?? defaultPort(for: components.scheme))
               == (baseComponents.port ?? defaultPort(for: baseComponents.scheme)) {
            var basePath = baseComponents.path
            if basePath.hasSuffix("/") { basePath.removeLast() }
            var fullPath = components.path
            var pathEscapesDeploymentBase = false
            // The base path must match exactly or up to a "/" boundary:
            // `/librechat-assets` shares a prefix with base `/librechat`
            // but lives outside the deployment.
            let insideBase = basePath.isEmpty
                || fullPath == basePath
                || fullPath.hasPrefix(basePath + "/")
            if insideBase {
                fullPath = String(fullPath.dropFirst(basePath.count))
            } else {
                // The image lives at the origin root, outside a deployment
                // subpath: the transport must target the origin, not append
                // the path to the profile base.
                pathEscapesDeploymentBase = !basePath.isEmpty
            }
            let path = fullPath.hasPrefix("/") ? String(fullPath.dropFirst()) : fullPath
            var originComponents = URLComponents()
            originComponents.scheme = components.scheme
            originComponents.host = components.host
            originComponents.port = components.port
            originComponents.path = "/"
            func fetch(authorized: Bool, originBase: URL?) async throws -> Data {
                let response = try await runtime.restClient.downloadResponse(
                    method: .get,
                    path: path,
                    // The transport escapes query items itself; handing over
                    // the percent-encoded form would double-escape signature
                    // parameters and break authenticated image fetches.
                    queryItems: components.queryItems ?? [],
                    authorized: authorized,
                    baseURL: originBase,
                    byteLimit: maximumImageBytes
                )
                defer { try? FileManager.default.removeItem(at: response.localURL) }
                let byteCount = ((try? FileManager.default.attributesOfItem(
                    atPath: response.localURL.path
                ))?[.size] as? NSNumber)?.intValue ?? 0
                guard byteCount <= maximumImageBytes else {
                    throw LibreChatProtocolError.unsupported(
                        "That image is too large to display (\(byteCount) bytes)."
                    )
                }
                return try Data(contentsOf: response.localURL)
            }
            let originBase: URL? = pathEscapesDeploymentBase ? originComponents.url : nil
            // Bearer middleware deployments need the header; cookie-only and
            // anonymous share-file deployments reject it, retry anonymously.
            do {
                return try await fetch(authorized: true, originBase: originBase)
            } catch let LibreChatProtocolError.httpStatus(status, _, _)
                    where status == 401 || status == 403 {
                return try await fetch(authorized: false, originBase: originBase)
            } catch LibreChatProtocolError.unauthorized {
                // Signed-out viewers have no credential at all: the initial
                // authorized attempt fails before any request is sent.
                return try await fetch(authorized: false, originBase: originBase)
            }
        }
        // External URLs stream through the same byte cap, but enforced
        // while bytes arrive, so a hostile origin cannot fill temporary
        // storage before the post-completion check would run.
        let request = URLRequest(url: url)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse,
           http.expectedContentLength > maximumImageBytes {
            throw LibreChatProtocolError.unsupported(
                "That image is too large to display (\(http.expectedContentLength) bytes)."
            )
        }
        let staging = FileManager.default.temporaryDirectory
            .appending(path: "LibreChatExternalImages", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let localURL = staging.appending(path: UUID().uuidString)
        try Data().write(to: localURL)
        defer { try? FileManager.default.removeItem(at: localURL) }
        let handle = try FileHandle(forWritingTo: localURL)
        do {
            var buffered = Data()
            var received = 0
            for try await byte in bytes {
                buffered.append(byte)
                received += 1
                if buffered.count >= 256 * 1_024 {
                    try handle.write(contentsOf: buffered)
                    buffered.removeAll(keepingCapacity: true)
                }
                if received > maximumImageBytes {
                    try? handle.close()
                    try? FileManager.default.removeItem(at: localURL)
                    throw LibreChatProtocolError.unsupported(
                        "That image is too large to display (\(received) bytes)."
                    )
                }
            }
            if !buffered.isEmpty {
                try handle.write(contentsOf: buffered)
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: localURL)
            throw error
        }
        return try Data(contentsOf: localURL)
    }
}

extension LibreChatRepository {
    func trashedFiles(cursor: String?) async throws -> TrashPageDTO {
        _ = try activeAccountID()
        return try await runtime.restClient.send(LibreChatFileTrashAPI.list(cursor: cursor))
    }

    func restoreTrashedFile(id: String) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatFileTrashAPI.restore(fileID: id))
    }

    func purgeTrashedFile(id: String) async throws {
        _ = try activeAccountID()
        _ = try await runtime.restClient.send(LibreChatFileTrashAPI.purge(fileID: id))
    }

    /// One page of the composer's file library. Rows that do not map to an
    /// attachable file are skipped rather than failing the page.
    func fileCatalogPage(
        search: String,
        view: LibreChatFileCatalogAPI.View,
        cursor: String?
    ) async throws -> (files: [UploadedFile], nextCursor: String?) {
        _ = try activeAccountID()
        let page = try await runtime.restClient.send(
            LibreChatFileCatalogAPI.page(search: search, view: view, cursor: cursor)
        )
        return (page.files.compactMap { try? $0.domainModel() }, page.nextCursor)
    }
}
