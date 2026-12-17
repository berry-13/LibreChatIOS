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
                let myHost = personalHost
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
    public func listing(parent: SharePointItem?, next: String?, siteAddress: String = "",
                        location: SharePointLocation? = nil) throws -> URL {
        let site = try siteURL(siteAddress)
        var url: URL
        if let location, parent == nil {
            guard let origin = URL(string: "https://" + (base.host ?? "")) else {
                throw SharePointFailure.invalidListing
            }
            url = origin.appending(path: "_api/v2.0/sites/\(location.site)")
            if let list = location.list {
                url.append(path: "lists/\(list)")
                if let item = location.item {
                    url.append(path: "items/\(item)/driveItem")
                } else {
                    url.append(path: "drive/root/children")
                }
            } else {
                url.append(path: "drives")
            }
        } else if site.path.hasPrefix("/personal/"), let host = site.host {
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

    public func request(for site: SharePointSite, parent: SharePointItem?, next: String?, siteAddress: String,
                        location: SharePointLocation? = nil) throws -> URLRequest {
        try authorized(site.listing(parent: parent, next: next, siteAddress: siteAddress, location: location))
    }

    private func authorized(_ url: URL) throws -> URLRequest {
        guard !access_token.isEmpty else { throw SharePointFailure.accessDenied }
        var request = URLRequest(url: url, timeoutInterval: 30)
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

    public init(data: Data, parent: SharePointItem?, location: SharePointLocation? = nil) throws {
        let response = try JSONDecoder().decode(JSONValue.self, from: data)
        guard let object = response.objectValue else { throw SharePointFailure.invalidListing }
        let single = parent == nil && location?.item != nil
        guard let entries = single ? [response] : object["value"]?.arrayValue else {
            throw SharePointFailure.invalidListing
        }
        next = object["@odata.nextLink"]?.stringValue
        items = entries.compactMap { entry in
            guard let value = entry.objectValue, let id = value["id"]?.stringValue, SharePointSite.validID(id),
                  let name = value["name"]?.stringValue, !name.isEmpty, name != ".", name != "..",
                  !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { return nil }
            let kind: SharePointItem.Kind
            if parent == nil && location?.list == nil { kind = .library }
            else if value["folder"]?.objectValue != nil { kind = .folder }
            else if value["file"]?.objectValue != nil { kind = .file }
            else { return nil }
            let reference = value["parentReference"]?.objectValue?["driveId"]?.stringValue
            guard let drive = kind == .library ? id : (parent?.driveID ?? reference),
                  SharePointSite.validID(drive) else { return nil }
            return SharePointItem(
                kind: kind, name: name, itemID: id, driveID: drive,
                mimeType: value["file"]?.objectValue?["mimeType"]?.stringValue,
                size: value["size"]?.intValue
            )
        }
    }
}

/// Indexed scopes, permission trimmed by SharePoint Search. A search result
/// supplies identifiers only. Its URL is never the target of an authenticated request.
public enum SharePointDirectory: Hashable, Sendable {
    case organization, libraries, files
    static let pageSize = 40
}

public struct SharePointLocation: Hashable, Identifiable, Sendable {
    public let name: String
    public let path: String
    fileprivate let site: String
    fileprivate let list: String?
    fileprivate let item: Int?
    public var id: String { [site, list, item.map(String.init)].compactMap { $0 }.joined(separator: "/") }

    fileprivate init?(cells: [String: String], directory: SharePointDirectory, tenant: SharePointSite) {
        func guid(_ key: String) -> String? {
            guard let raw = cells[key]?.trimmingCharacters(in: CharacterSet(charactersIn: "{}")) else { return nil }
            return UUID(uuidString: raw)?.uuidString.lowercased()
        }
        guard let address = cells["path"], let url = URLComponents(string: address),
              url.scheme == "https", url.port == nil, url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), let origin = tenant.base.host?.lowercased(),
              host == origin || host == tenant.personalHost,
              let siteID = guid("siteid"), let webID = guid("webid") else { return nil }
        name = cells["title"].flatMap { $0.isEmpty ? nil : $0 } ?? url.path
        path = host + url.path
        site = "\(host),\(siteID),\(webID)"
        list = directory == .organization ? nil : guid("listid")
        item = directory == .files ? cells["listitemid"].flatMap(Int.init) : nil
        if directory != .organization && list == nil { return nil }
        if directory == .files && (item ?? 0) <= 0 { return nil }
    }
}

public struct SharePointDirectoryPage: Sendable {
    public let locations: [SharePointLocation]
    public let next: Int?

    public init(data: Data, directory: SharePointDirectory, start: Int, tenant: SharePointSite) throws {
        let root = try JSONDecoder().decode(JSONValue.self, from: data).objectValue
        let query = root?["d"]?.objectValue?["query"]?.objectValue ?? root
        let results = query?["PrimaryQueryResult"]?.objectValue?["RelevantResults"]?.objectValue
        func array(_ value: JSONValue?) -> [JSONValue]? {
            value?.arrayValue ?? value?.objectValue?["results"]?.arrayValue
        }
        guard let rows = array(results?["Table"]?.objectValue?["Rows"]),
              (0...50_000).contains(start), rows.count <= SharePointDirectory.pageSize else {
            throw SharePointFailure.invalidListing
        }
        var seen = Set<String>()
        locations = rows.compactMap { row in
            var fields: [String: String] = [:]
            for cell in array(row.objectValue?["Cells"]) ?? [] {
                guard let key = cell.objectValue?["Key"]?.stringValue?.lowercased(),
                      let value = cell.objectValue?["Value"] else { continue }
                fields[key] = value.stringValue ?? value.intValue.map(String.init)
            }
            guard let entry = SharePointLocation(cells: fields, directory: directory, tenant: tenant),
                  seen.insert(entry.id).inserted else { return nil }
            return entry
        }
        let offset = start + rows.count
        let more = results?["TotalRows"]?.intValue.map { $0 > offset } ?? (rows.count == SharePointDirectory.pageSize)
        next = more && !rows.isEmpty && offset <= 50_000 ? offset : nil
    }
}

extension SharePointSite {
    fileprivate var personalHost: String {
        let host = base.host?.lowercased() ?? ""
        return host.hasSuffix("-my.sharepoint.com") ? host :
            host.replacingOccurrences(of: ".sharepoint.com", with: "-my.sharepoint.com")
    }

    public func search(_ directory: SharePointDirectory, text: String, start: Int) throws -> URL {
        guard (0...50_000).contains(start), let host = base.host,
              var url = URLComponents(string: "https://\(host)/_api/search/query") else {
            throw SharePointFailure.invalidListing
        }
        let scope: String = switch directory {
        case .organization: "contentclass:STS_Site"
        case .libraries: "contentclass:STS_List_DocumentLibrary"
        case .files: "IsDocument:1 AND Path:\"https://\(personalHost)/personal/\""
        }
        // Literal title terms only. Keep both KQL operators and OData
        // string delimiters out of the supplied search text.
        let words = text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.prefix(10)
        let terms = words.map { " AND Title:\"\($0.prefix(64))*\"" }.joined()
        url.queryItems = [
            URLQueryItem(name: "querytext", value: "'\(scope)\(terms)'"),
            URLQueryItem(name: "selectproperties", value: "'Title,Path,SiteId,WebId,ListId,ListItemID'"),
            URLQueryItem(name: "trimduplicates", value: "false"),
            URLQueryItem(name: "rowlimit", value: String(SharePointDirectory.pageSize)),
            URLQueryItem(name: "startrow", value: String(start))
        ]
        guard let result = url.url else { throw SharePointFailure.invalidListing }
        return result
    }
}

extension SharePointAccess {
    public func searchRequest(for site: SharePointSite, directory: SharePointDirectory,
                              text: String, start: Int) throws -> URLRequest {
        var request = try authorized(site.search(directory, text: text, start: start))
        request.setValue("application/json;odata=nometadata", forHTTPHeaderField: "Accept")
        return request
    }
}
