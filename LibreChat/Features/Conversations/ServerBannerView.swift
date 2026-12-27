import LibreChatDomain
import SwiftUI

/// The administrator's site banner, shown above the signed-in surface like
/// the web's top banner. A dismissed banner stays hidden for this server
/// until its id changes; a persistable banner cannot be dismissed.
struct ServerBannerInset: View {
    let appModel: AppModel
    /// Behind the lock. The notice is kept, so it is back at once afterwards.
    let isHidden: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var banner: ServerBanner?
    @State private var dismissedIDs: Set<String> = []

    var body: some View {
        // Not a `Group`: without a notice it would be empty, and an empty one
        // never starts the task that loads the notice.
        VStack(spacing: 0) {
            if !isHidden, let banner, banner.persistable || !dismissedIDs.contains(banner.bannerId) {
                ServerBannerView(banner: banner, dismiss: banner.persistable ? nil : { dismiss(banner) })
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth, value: banner)
        .animation(reduceMotion ? nil : .smooth, value: dismissedIDs)
        .task(id: accountKey) {
            dismissedIDs = Set(UserDefaults.standard.stringArray(forKey: storageKey) ?? [])
            await reload()
        }
        // An announcement published or withdrawn while the app was in the
        // background shows up when it returns.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await reload() } }
        }
    }

    private var accountKey: String {
        "\(appModel.selectedServer?.id.rawValue ?? "")|\(appModel.selectedServer?.accountIdentifier?.rawValue ?? "")"
    }

    private var storageKey: String {
        "dismissedBanners.\(appModel.selectedServer?.id.rawValue ?? "shared")"
    }

    private func reload() async {
        guard let repository = appModel.repository else { return }
        do {
            banner = try await repository.banner()
        } catch {
            // Keep the last announcement through a transient failure.
        }
    }

    private func dismiss(_ banner: ServerBanner) {
        dismissedIDs.insert(banner.bannerId)
        UserDefaults.standard.set(Array(dismissedIDs), forKey: storageKey)
    }
}

private struct ServerBannerView: View {
    let banner: ServerBanner
    let dismiss: (() -> Void)?

    @ScaledMetric(relativeTo: .footnote) private var maximumHeight: CGFloat = 160

    private var message: some View {
        Text(BannerMarkup.attributedString(fromHTML: banner.message))
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "megaphone")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            // Like the web banner's 40% cap: a long announcement scrolls
            // instead of covering the app, even when it cannot be dismissed.
            HeightLimit(maximum: maximumHeight) {
                ViewThatFits(in: .vertical) {
                    message
                    ScrollView { message }
                        .scrollBounceBehavior(.basedOnSize)
                }
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss announcement")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, dismiss == nil ? 14 : 6)
        .padding(.vertical, 8)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Announcement")
        .accessibilityIdentifier("server-banner")
    }
}

/// As high as its content, up to a limit and to the room it is offered.
/// `frame(maxHeight:)` would always take the whole limit.
private struct HeightLimit: Layout {
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: min(size.height, maximum, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Converts the banner's administrator HTML (inline text tags and links,
/// per the web sanitizer) into styled text. Only web and mail links stay
/// tappable; every other tag is reduced to its text.
enum BannerMarkup {
    static func attributedString(fromHTML html: String) -> AttributedString {
        var result = AttributedString()
        var link: URL?
        var bold = 0
        var italic = 0
        var remainder = Substring(html)
        while !remainder.isEmpty {
            guard let open = remainder.firstIndex(of: "<") else {
                result += styled(String(remainder), link: link, bold: bold > 0, italic: italic > 0)
                break
            }
            if open > remainder.startIndex {
                result += styled(String(remainder[..<open]), link: link, bold: bold > 0, italic: italic > 0)
            }
            guard let close = remainder[open...].firstIndex(of: ">") else {
                result += styled(String(remainder[open...]), link: link, bold: bold > 0, italic: italic > 0)
                break
            }
            let tag = remainder[remainder.index(after: open)..<close]
            let isClosing = tag.hasPrefix("/")
            let name = tag.drop { $0 == "/" }.prefix { $0.isLetter }.lowercased()
            switch name {
            case "a":
                link = isClosing ? nil : href(in: tag)
            case "b", "strong":
                bold = max(0, bold + (isClosing ? -1 : 1))
            case "i", "em":
                italic = max(0, italic + (isClosing ? -1 : 1))
            case "br":
                result += AttributedString("\n")
            default:
                break
            }
            remainder = remainder[remainder.index(after: close)...]
        }
        return result
    }

    private static func styled(_ text: String, link: URL?, bold: Bool, italic: Bool) -> AttributedString {
        var part = AttributedString(decodeEntities(text))
        if let link { part.link = link }
        if bold { part.inlinePresentationIntent = .stronglyEmphasized }
        if italic {
            part.inlinePresentationIntent = (part.inlinePresentationIntent ?? []).union(.emphasized)
        }
        return part
    }

    private static func href(in tag: Substring) -> URL? {
        guard let range = tag.range(of: "href=", options: .caseInsensitive) else { return nil }
        var value = tag[range.upperBound...].trimmingCharacters(in: .whitespaces)
        if let quote = value.first, quote == "\"" || quote == "'" {
            value.removeFirst()
            value = String(value.prefix { $0 != quote })
        } else {
            value = String(value.prefix { !$0.isWhitespace })
        }
        guard let url = URL(string: decodeEntities(value)),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }

    private static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
