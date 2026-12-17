import Foundation

/// A SharePoint Online site whose read-only picker scope matches its origin.
/// The LibreChat server exchanges the OpenID session on demand.
public struct SharePointSite: Equatable, Sendable {
    public let base: URL
    private let scope: String

    public init?(configuration: StartupConfigDTO, provider: String?) {
        guard provider == "openid", configuration.sharePointFilePickerEnabled == true,
              let raw = configuration.sharePointBaseUrl,
              let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil,
              let host = components.host?.lowercased(),
              host.range(of: #"^[a-z0-9-]+\.sharepoint\.com$"#, options: .regularExpression) != nil,
              let base = components.url, base.host?.lowercased() == host,
              let scope = configuration.sharePointPickerSharePointScope else { return nil }
        let scopes = scope.split(whereSeparator: { $0.isWhitespace })
        let allowed = ["https://\(host)/AllSites.Read", "https://\(host)/MyFiles.Read"]
        guard !scopes.isEmpty, scopes.allSatisfy({ allowed.contains(String($0)) }) else { return nil }
        self.base = base
        self.scope = scope
    }

    public var pickerRequest: APIRequest<SharePointAccess> {
        APIRequest(path: "api/auth/graph-token", queryItems: [URLQueryItem(name: "scopes", value: scope)])
    }

    /// Only keep a same-tenant site root from a pasted address.
    public func siteURL(_ siteAddress: String) throws -> URL {
        var url = base
        if !siteAddress.isEmpty {
            guard let site = URLComponents(string: siteAddress),
                  site.scheme == "https", let host = site.host?.lowercased(),
                  let tenant = base.host?.lowercased(),
                  site.user == nil, site.password == nil, site.port == nil,
                  let root = URL(string: "https://" + (base.host ?? "")) else {
                throw SharePointFailure.invalidListing
            }
            let segments = site.path.split(separator: "/").map(String.init)
            // A work OneDrive is a personal site on the tenant's My Site host.
            // Treat the pasted URL as an identifier, never as a token destination.
            if segments.first == "personal" {
                let myHost = tenant.hasSuffix("-my.sharepoint.com") ? tenant :
                    tenant.replacingOccurrences(of: ".sharepoint.com", with: "-my.sharepoint.com")
                guard host == myHost, segments.count >= 2,
                      Self.validID(segments[1]), let personal = URL(string: "https://" + myHost)
                else { throw SharePointFailure.invalidListing }
                return personal.appending(component: "personal").appending(component: segments[1])
            }
            guard host == tenant, segments.count >= 2, ["sites", "teams"].contains(segments[0].lowercased()),
                  segments[1] != ".", segments[1] != "..", !segments[1].contains("\\"),
                  !segments[1].contains("%") else { throw SharePointFailure.invalidListing }
            url = root.appending(component: segments[0]).appending(component: segments[1])
        }
        return url
    }

    /// Microsoft SharePoint REST v2. Never use a server-supplied webUrl or
    /// downloadUrl as an authenticated destination. Only pagination query
    /// parameters may be taken from a same-resource next link.
    public func listing(parent: SharePointItem?, next: String?, siteAddress: String = "") throws -> URL {
        let site = try siteURL(siteAddress)
        var url: URL
        if site.path.hasPrefix("/personal/"), let host = site.host {
            guard let origin = URL(string: "https://" + (base.host ?? "")) else {
                throw SharePointFailure.invalidListing
            }
            // Address the personal site by path on the configured REST v2
            // origin. Child requests are already scoped by the drive ID.
            url = origin.appending(path: "_api/v2.0")
            if parent == nil {
                url.append(path: "sites/\(host):\(site.path):")
            }
            url.append(path: "drives")
        } else {
            url = site.appending(path: "_api/v2.0/drives")
        }
        if let parent {
            let drive = parent.driveID
            guard Self.validID(drive) else { throw SharePointFailure.invalidListing }
            url.append(component: drive)
            switch parent.kind {
            case .library: url.append(path: "root/children")
            case .folder:
                guard Self.validID(parent.itemID) else { throw SharePointFailure.invalidListing }
                url.append(path: "items")
                url.append(component: parent.itemID)
                url.append(path: "children")
            case .file: throw SharePointFailure.invalidListing
            }
        }
        guard let next else { return url }
        guard let link = URLComponents(string: next), link.scheme == "https",
              link.host?.lowercased() == base.host?.lowercased(), link.port == nil,
              link.user == nil, link.password == nil, link.fragment == nil,
              link.path == url.path, let query = link.percentEncodedQuery,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw SharePointFailure.invalidListing
        }
        components.percentEncodedQuery = query
        guard let result = components.url else { throw SharePointFailure.invalidListing }
        return result
    }

    static func validID(_ value: String) -> Bool {
        value != "." && value != ".." &&
            value.range(of: #"^[A-Za-z0-9_!.\-]{1,512}$"#, options: .regularExpression) != nil
    }
}

public enum SharePointFailure: Error, Sendable {
    case invalidListing, accessDenied, unavailable, invalidFile
}

public struct SharePointAccess: Decodable, Sendable {
    private let access_token: String

    public func request(for site: SharePointSite, parent: SharePointItem?, next: String?, siteAddress: String) throws -> URLRequest {
        guard !access_token.isEmpty else { throw SharePointFailure.accessDenied }
        var request = URLRequest(url: try site.listing(parent: parent, next: next, siteAddress: siteAddress), timeoutInterval: 30)
        request.setValue("Bearer " + access_token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}

public struct SharePointItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case library, folder, file }
    public let kind: Kind
    public let name: String
    public let itemID: String
    public let driveID: String
    public let mimeType: String?
    public let size: Int?
    public var id: String { driveID + ":" + itemID }

    public var downloadQuery: [URLQueryItem] {
        get throws {
            guard kind == .file, SharePointSite.validID(driveID),
                  SharePointSite.validID(itemID) else { throw SharePointFailure.invalidFile }
            return [URLQueryItem(name: "driveId", value: driveID), URLQueryItem(name: "itemId", value: itemID)]
        }
    }
}

public struct SharePointPage: Sendable {
    public let items: [SharePointItem]
    public let next: String?

    public init(data: Data, parent: SharePointItem?) throws {
        guard let object = try JSONDecoder().decode(JSONValue.self, from: data).objectValue,
              let entries = object["value"]?.arrayValue else { throw SharePointFailure.invalidListing }
        next = object["@odata.nextLink"]?.stringValue
        items = entries.compactMap { entry in
            guard let value = entry.objectValue, let id = value["id"]?.stringValue, SharePointSite.validID(id),
                  let name = value["name"]?.stringValue, !name.isEmpty, name != ".", name != "..",
                  !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { return nil }
            let kind: SharePointItem.Kind
            if parent == nil { kind = .library }
            else if value["folder"]?.objectValue != nil { kind = .folder }
            else if value["file"]?.objectValue != nil { kind = .file }
            else { return nil }
            return SharePointItem(
                kind: kind, name: name, itemID: id, driveID: parent?.driveID ?? id,
                mimeType: value["file"]?.objectValue?["mimeType"]?.stringValue,
                size: value["size"]?.intValue
            )
        }
    }
}
