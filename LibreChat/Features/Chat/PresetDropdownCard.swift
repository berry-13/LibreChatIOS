import DesignKit
import LibreChatDomain
import SwiftUI
import UIKit

/// Compact preset dropdown: apply a saved preset to a new chat, or save the
/// current setup as one.
struct PresetDropdownCard: View {
    let presets: [ChatPreset]
    let isLoading: Bool
    let canSave: Bool
    /// Screen-aware ceiling, matching the target dropdown card.
    var maximumHeight: CGFloat = 328
    let apply: @MainActor (ChatPreset) -> Void
    let saveCurrent: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Presets")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Text("\(presets.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            Group {
                if isLoading && presets.isEmpty {
                    SkeletonListView(
                        count: 5,
                        rowHeight: 44,
                        horizontalPadding: 14,
                        accessibilityLabel: "Loading presets"
                    )
                } else if presets.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "square.stack.3d.up.slash")
                            .foregroundStyle(.secondary)
                        Text("No saved presets")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(presets) { preset in
                                Button {
                                    apply(preset)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "slider.horizontal.3")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(preset.title)
                                                .font(.subheadline)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if let target = preset.target, let model = target.model, !model.isEmpty {
                                                Text(model)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("preset-option-\(preset.id.rawValue)")
                                .accessibilityHint("Starts a new chat with this preset.")
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                }
            }
            Divider()
            Button(action: saveCurrent) {
                Label("Save this setup as a preset", systemImage: "bookmark.badge.plus")
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .padding(.horizontal, 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canSave)
            .accessibilityIdentifier("preset-save-current")
            .accessibilityHint("Saves the current model or agent and instructions as a new preset.")
        }
        .frame(width: 312)
        .frame(minHeight: 200, maxHeight: maximumHeight)
        .background(
            Color(uiColor: .systemBackground).opacity(0.94),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .adaptiveInteractiveGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preset-dropdown")
    }
}
