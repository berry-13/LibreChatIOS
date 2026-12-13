import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

/// A real dropdown card anchored under the top bar: page one is a quiet list
/// of providers (configured specs, Agents, endpoints); selecting one slides
///, inside the same card, to page two with that provider's models only.
struct TargetDropdownCard: View {
    let providers: [TargetProviderGroup]
    @Binding var selectedProvider: TargetProviderGroup?
    @State private var isBackingOut = false
    let currentOptionID: ChatTargetOption.ID?
    let isLoading: Bool
    let errorMessage: String?
    /// Screen-aware ceiling supplied by the presenting surface: never taller
    /// than the visible viewport above the composer (keyboard included), so
    /// the card scrolls internally instead of overflowing.
    var maximumHeight: CGFloat = 320
    let retry: () -> Void
    var isPinned: @MainActor (ChatTargetOption) -> Bool = { _ in false }
    var togglePin: @MainActor (ChatTargetOption) -> Void = { _ in }
    let start: @MainActor (ChatTargetOption) -> Void

    var body: some View {
        ZStack {
            if let provider = selectedProvider {
                providerPage(provider)
                    // Slides in from the trailing edge going deeper and slides
                    // back out the same way, mirroring a navigation pop.
                    .transition(
                        .move(edge: .trailing)
                            .combined(with: .opacity)
                    )
            } else {
                providerListPage
                    .transition(
                        .move(edge: .leading)
                            .combined(with: .opacity)
                    )
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.88), value: selectedProvider)
        .frame(width: 348)
        .frame(height: cardHeight)
        .background(
            Color(uiColor: .systemBackground).opacity(0.94),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .adaptiveInteractiveGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("target-dropdown")
        // Mobile back gesture, one-way only: a horizontal left→right drag on
        // a nested provider page pops back to the provider list. The reverse
        // direction is deliberately not a gesture, and vertical scrolling and
        // row taps are untouched (the drag must be horizontal-dominant and
        // travel a real distance before it is recognized).
        .simultaneousGesture(swipeBackGesture)
    }

    private var swipeBackGesture: some Gesture {
        DragGesture(minimumDistance: 28)
            .onEnded { value in
                // Inert on the provider list page; the guard keeps the
                // gesture harmless on page one.
                guard selectedProvider != nil else { return }
                guard abs(value.translation.width) > abs(value.translation.height),
                      value.translation.width > 56 else { return }
                guard !isBackingOut else { return }
                isBackingOut = true
                withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                    selectedProvider = nil
                } completion: {
                    isBackingOut = false
                }
            }
    }

    /// Hugs the provider/model list: 42pt rows plus padding, floored so an
    /// empty or loading card keeps its shape, and capped by the live
    /// viewport height so long catalogs scroll inside the card.
    private var cardHeight: CGFloat {
        let rowHeight: CGFloat = 42
        let listPadding: CGFloat = 16
        let pageHeader: CGFloat = 52
        if isLoading && providers.isEmpty {
            return min(6 * rowHeight + listPadding, maximumHeight)
        }
        if let provider = selectedProvider {
            let listHeight = min(
                CGFloat(provider.options.count) * rowHeight + listPadding,
                maximumHeight - pageHeader
            )
            return listHeight + pageHeader
        }
        return min(max(CGFloat(providers.count) * rowHeight + listPadding, 112), maximumHeight)
    }

    @ViewBuilder
    private var providerListPage: some View {
        if isLoading && providers.isEmpty {
            SkeletonListView(
                count: 6,
                rowHeight: 42,
                horizontalPadding: 18,
                accessibilityLabel: "Loading models and agents"
            )
        } else if let errorMessage {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Try again", action: retry)
                    .font(.footnote.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .padding(.horizontal, 14)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(providers) { provider in
                        Button {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                                selectedProvider = provider
                            }
                        } label: {
                            ProviderRow(provider: provider)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 42, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(DropdownRowButtonStyle())
                        .accessibilityIdentifier("target-provider-\(provider.id)")
                        .accessibilityHint("Shows the models for \(provider.name).")
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 10)
            }
            .scrollIndicators(.hidden)
        }
    }

    @ViewBuilder
    private func providerPage(_ provider: TargetProviderGroup) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    guard !isBackingOut else { return }
                    isBackingOut = true
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                        selectedProvider = nil
                    } completion: {
                        isBackingOut = false
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 28, height: 28)
                        .background(.fill.quaternary, in: Circle())
                        .opacity(isBackingOut ? 0 : 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to providers")
                .accessibilityIdentifier("target-dropdown-back")
                // The provider page carries its own branding in the header ,
                // the same icon chain as the provider row, at row scale.
                providerHeaderIcon(provider)
                Text(provider.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)
            Divider()
                .padding(.horizontal, 12)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(provider.options) { option in
                        Button {
                            start(option)
                        } label: {
                            ChatTargetOptionRow(
                                option: option,
                                category: provider.category,
                                isSelected: option.id == currentOptionID
                            )
                            .padding(.horizontal, 12)
                            .frame(minHeight: 42, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(DropdownRowButtonStyle())
                        .contextMenu {
                            Button {
                                togglePin(option)
                            } label: {
                                Label(
                                    isPinned(option) ? "Unpin" : "Pin to top of chats",
                                    systemImage: isPinned(option) ? "pin.slash" : "pin"
                                )
                            }
                        }
                        .accessibilityIdentifier("target-option-\(option.id)")
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 10)
            }
            .scrollIndicators(.hidden)
        }
    }

    /// The provider's own mark (image URL / endpoint glyph chain) in the
    /// nested page header; a rounded system glyph stands in when the group
    /// has no resolvable brand (the Agents library, for instance).
    @ViewBuilder
    private func providerHeaderIcon(_ provider: TargetProviderGroup) -> some View {
        if provider.iconURL != nil || provider.iconEndpoint != nil {
            EndpointBrandIcon(
                endpoint: nil,
                model: nil,
                iconURL: provider.iconURL,
                iconEndpoint: provider.iconEndpoint,
                size: 20
            )
        } else {
            Image(systemName: provider.systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(uiColor: .systemBackground))
                .frame(width: 20, height: 20)
                .background(Color.secondary.opacity(0.55), in: Circle())
        }
    }
}
