import LibreChatDomain
import SwiftUI

/// One step of a reply, thinking or a tool: a quiet line that says what is
/// happening and opens to show the details.
struct ReplyStepDisclosure<Details: View>: View {
    enum StepState: Equatable {
        case working, done, failed
    }

    let title: String
    let state: StepState
    let systemImage: String
    /// Counts the seconds behind the title while a step runs.
    var runningSince: Date?
    @ViewBuilder let details: Details

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    icon.frame(minWidth: 20)
                    runningTitle
                        .multilineTextAlignment(.leading)
                        .modifier(WorkingPulse(isActive: state == .working && !reduceMotion))
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .opacity(0.7)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(Self.accessibilityValue(for: state, isExpanded: isExpanded))
            .accessibilityHint(isExpanded ? "Hides details." : "Shows details.")
            .accessibilityIdentifier("reply-step")

            if isExpanded {
                details
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.quaternary).frame(width: 2)
                    }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func accessibilityValue(for state: StepState, isExpanded: Bool) -> String {
        switch (state, isExpanded) {
        case (.failed, true): "Failed, expanded"
        case (.failed, false): "Failed, collapsed"
        case (_, true): "Expanded"
        case (_, false): "Collapsed"
        }
    }

    @ViewBuilder private var runningTitle: some View {
        if let runningSince {
            TimelineView(.periodic(from: runningSince, by: 1)) { context in
                let seconds = Int(context.date.timeIntervalSince(runningSince))
                Text(seconds < ThinkingTimes.shortest
                    ? title
                    : "\(title) \(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .narrow)))")
                    .monospacedDigit()
            }
        } else {
            Text(title)
        }
    }

    @ViewBuilder private var icon: some View {
        switch state {
        case .working where systemImage != "lightbulb":
            ProgressView().controlSize(.small)
        case .failed:
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
        default:
            Image(systemName: systemImage)
        }
    }
}

/// Breathes while a step runs.
private struct WorkingPulse: ViewModifier {
    let isActive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isActive {
            content.phaseAnimator([1.0, 0.45]) { view, opacity in
                view.opacity(opacity)
            } animation: { _ in .easeInOut(duration: 0.8) }
        } else {
            content
        }
    }
}

extension ToolCall {
    /// Saved calls carry no final status, only their output.
    var isWorking: Bool {
        (status == .running || status == .pending) && output == nil && (progress ?? 0) < 1
    }

    /// "web_search" reads as "web search"; tools from an MCP server drop the
    /// routing suffix that names the server.
    var displayName: String {
        let base = name.components(separatedBy: "_mcp_").first ?? name
        let words = base.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? name : words
    }
}
