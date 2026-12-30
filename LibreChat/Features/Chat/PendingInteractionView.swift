import DesignKit
import LibreChatDomain
import SwiftUI

struct PendingInteractionView: View {
    let interaction: PendingInteraction
    let isResponding: Bool
    let respond: ([ToolApprovalResolution]?, String?, [String: String]?) -> Void
    @State private var answer = ""
    @State private var singleSelections: Set<String> = []
    @State private var batchAnswers: [String: String] = [:]
    @State private var batchSelections: [String: Set<String>] = [:]
    @State private var toolDecisions: [String: ToolApprovalDecision] = [:]
    @State private var editedArguments: [String: String] = [:]
    @State private var responseTexts: [String: String] = [:]
    @State private var rejectionReasons: [String: String] = [:]

    var body: some View {
        Group {
            switch interaction {
            case let .toolApproval(request):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Approval required: \(request.toolName)", systemImage: "hand.raised")
                        .font(.headline)
                    if request.isExpired() {
                        Text("This request has expired. Check what happened to it.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("Check status") { respond(nil, nil, nil) }
                            .buttonStyle(.bordered)
                    } else if let items = request.items,
                              !items.isEmpty,
                              items.allSatisfy({ $0.arguments != nil && !$0.allowedDecisions.isEmpty }) {
                        ForEach(items) { item in
                            toolApprovalItem(item)
                        }
                        Button(items.count == 1 ? "Submit decision" : "Submit \(items.count) decisions") {
                            respond(resolutions(for: items), nil, nil)
                        }
                        .buttonStyle(.main)
                        .disabled(resolutions(for: items) == nil)
                        .accessibilityHint("Sends your choice for each tool.")
                    } else {
                        Text("The server did not say enough about this tool to decide here. Open this chat in LibreChat on the web.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            case let .userQuestion(question):
                VStack(alignment: .leading, spacing: 8) {
                    if question.isExpired() {
                        Text("This question has expired. Check what happened to it.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("Check status") { respond(nil, nil, nil) }
                            .buttonStyle(.bordered)
                    } else if let items = question.items, !items.isEmpty {
                        ForEach(items) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                if let header = item.header {
                                    Text(header).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                }
                                Text(item.prompt).font(.headline).fixedSize(horizontal: false, vertical: true)
                                if let detail = item.detail { Text(detail).font(.callout) }
                                if item.options.isEmpty {
                                    field("Answer", text: batchAnswerBinding(for: item))
                                        .accessibilityLabel("Answer \(item.prompt)")
                                } else {
                                    ForEach(item.options, id: \.self) { option in
                                        Button {
                                            select(option, for: item)
                                        } label: {
                                            Label(
                                                option,
                                                systemImage: isSelected(option, for: item)
                                                    ? "checkmark.circle.fill"
                                                    : "circle"
                                            )
                                        }
                                        .buttonStyle(.bordered)
                                        .accessibilityValue(isSelected(option, for: item) ? "Selected" : "Not selected")
                                        .accessibilityAddTraits(isSelected(option, for: item) ? .isSelected : [])
                                    }
                                    field("Or type an answer", text: batchAnswerBinding(for: item))
                                        .accessibilityLabel("Custom answer for \(item.prompt)")
                                }
                            }
                        }
                        Button("Submit answers") { respond(nil, nil, resolvedBatchAnswers(for: items)) }
                            .buttonStyle(.main)
                            .disabled(!batchIsComplete(items))
                    } else {
                        Text(question.prompt).font(.headline).fixedSize(horizontal: false, vertical: true)
                        if let detail = question.detail {
                            Text(detail).font(.callout)
                        }
                        ForEach(question.options, id: \.self) { option in
                            Button {
                                select(option, for: question)
                            } label: {
                                Label(
                                    option,
                                    systemImage: singleSelections.contains(option)
                                        ? "checkmark.circle.fill"
                                        : "circle"
                                )
                            }
                            .buttonStyle(.bordered)
                            .accessibilityValue(singleSelections.contains(option) ? "Selected" : "Not selected")
                            .accessibilityAddTraits(singleSelections.contains(option) ? .isSelected : [])
                        }
                        field(question.options.isEmpty ? "Answer" : "Or type an answer", text: $answer)
                            .accessibilityLabel("Answer \(question.prompt)")
                            .onChange(of: answer) { _, value in
                                if question.allowsMultipleSelection != true,
                                   !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    singleSelections = []
                                }
                            }
                        Button("Submit") { respond(nil, resolvedAnswer(for: question), nil) }
                            .buttonStyle(.main)
                            .disabled(resolvedAnswer(for: question).isEmpty)
                    }
                }
            case let .externalAuthentication(request):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Connect \(request.serviceName)", systemImage: "person.badge.key")
                        .font(.headline)
                    Text("Continue sign-in in LibreChat on the web.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(nil)
        .disabled(isResponding)
        .overlay {
            if isResponding {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityLabel("Submitting response")
            }
        }
    }

    private func field(_ hint: String, text: Binding<String>) -> some View {
        // Round like the message box, also when it has grown to several lines.
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return TextField(hint, text: text, prompt: Text(hint).foregroundStyle(Color.hint), axis: .vertical)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .background(Color(uiColor: .systemBackground), in: shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.45), lineWidth: 1) }
            .contentShape(shape)
            .modifier(StaysAboveKeyboard())
    }

    @ViewBuilder
    private func toolApprovalItem(_ item: ToolApprovalItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.name).font(.headline)
            if let summary = item.summary, !summary.isEmpty {
                Text(summary).font(.callout)
            }
            if let arguments = item.arguments {
                DisclosureGroup("Arguments") {
                    Text(arguments)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack {
                    ForEach(item.allowedDecisions, id: \.self) { decision in
                        toolDecisionButton(decision, item: item)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(item.allowedDecisions, id: \.self) { decision in
                        toolDecisionButton(decision, item: item)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("tool-decision-controls-\(item.id)")
            switch toolDecisions[item.id] {
            case .edit:
                field("Edited arguments as a JSON object", text: dictionaryBinding($editedArguments, key: item.id))
                    .font(.system(.caption, design: .monospaced))
            case .respond:
                field("Tool response", text: dictionaryBinding($responseTexts, key: item.id))
            case .reject:
                field("Reason (optional)", text: dictionaryBinding($rejectionReasons, key: item.id))
            default:
                EmptyView()
            }
        }
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tool call \(item.name)")
    }

    private func dictionaryBinding(
        _ dictionary: Binding<[String: String]>,
        key: String
    ) -> Binding<String> {
        Binding(
            get: { dictionary.wrappedValue[key] ?? "" },
            set: { dictionary.wrappedValue[key] = $0 }
        )
    }

    @ViewBuilder
    private func toolDecisionButton(
        _ decision: ToolApprovalDecision,
        item: ToolApprovalItem
    ) -> some View {
        let isSelected = toolDecisions[item.id] == decision
        Button {
            toolDecisions[item.id] = isSelected ? nil : decision
            if decision == .edit, editedArguments[item.id] == nil {
                editedArguments[item.id] = item.arguments ?? "{}"
            }
        } label: {
            Label(decisionLabel(decision), systemImage: isSelected ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(.bordered)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel(decisionLabel(decision))
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func decisionLabel(_ decision: ToolApprovalDecision) -> String {
        switch decision {
        case .approve: "Approve"
        case .reject: "Reject"
        case .edit: "Edit arguments"
        case .respond: "Respond"
        }
    }

    private func resolutions(for items: [ToolApprovalItem]) -> [ToolApprovalResolution]? {
        let values = items.compactMap { item -> ToolApprovalResolution? in
            guard let decision = toolDecisions[item.id],
                  item.allowedDecisions.contains(decision) else { return nil }
            switch decision {
            case .approve:
                return ToolApprovalResolution(toolCallID: item.id, decision: .approve)
            case .reject:
                return ToolApprovalResolution(
                    toolCallID: item.id,
                    decision: .reject,
                    reason: nonEmpty(rejectionReasons[item.id])
                )
            case .respond:
                guard let response = nonEmpty(responseTexts[item.id]) else { return nil }
                return ToolApprovalResolution(
                    toolCallID: item.id,
                    decision: .respond,
                    responseText: response
                )
            case .edit:
                guard let raw = nonEmpty(editedArguments[item.id]),
                      let data = raw.data(using: .utf8),
                      let value = try? JSONSerialization.jsonObject(with: data),
                      value is [String: Any] else { return nil }
                return ToolApprovalResolution(
                    toolCallID: item.id,
                    decision: .edit,
                    editedArgumentsJSON: raw
                )
            }
        }
        return values.count == items.count ? values : nil
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private func batchAnswerBinding(for item: UserQuestionItem) -> Binding<String> {
        Binding(
            get: { batchAnswers[item.id] ?? "" },
            set: { value in
                batchAnswers[item.id] = value
                if !item.allowsMultipleSelection,
                   !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    batchSelections[item.id] = []
                }
            }
        )
    }

    private func select(_ option: String, for item: UserQuestionItem) {
        if item.allowsMultipleSelection {
            var selected = batchSelections[item.id] ?? []
            if selected.contains(option) { selected.remove(option) } else { selected.insert(option) }
            batchSelections[item.id] = selected
        } else {
            batchSelections[item.id] = [option]
            batchAnswers[item.id] = ""
        }
    }

    private func isSelected(_ option: String, for item: UserQuestionItem) -> Bool {
        if item.allowsMultipleSelection {
            return batchSelections[item.id]?.contains(option) == true
        }
        return batchSelections[item.id]?.contains(option) == true
    }

    private func resolvedBatchAnswers(for items: [UserQuestionItem]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: items.map { item in
            if item.allowsMultipleSelection {
                var values = item.options
                    .filter { batchSelections[item.id]?.contains($0) == true }
                    .map { item.optionValues[$0] ?? $0 }
                let text = batchAnswers[item.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !text.isEmpty { values.append(text) }
                return (item.id, values.joined(separator: ", "))
            }
            let text = batchAnswers[item.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { return (item.id, text) }
            guard let option = item.options.first(where: {
                batchSelections[item.id]?.contains($0) == true
            }) else { return (item.id, "") }
            return (item.id, item.optionValues[option] ?? option)
        })
    }

    private func batchIsComplete(_ items: [UserQuestionItem]) -> Bool {
        resolvedBatchAnswers(for: items).values.allSatisfy { !$0.isEmpty }
    }

    private func select(_ option: String, for question: UserQuestion) {
        if question.allowsMultipleSelection == true {
            if singleSelections.contains(option) {
                singleSelections.remove(option)
            } else {
                singleSelections.insert(option)
            }
        } else {
            singleSelections = [option]
            answer = ""
        }
    }

    private func resolvedAnswer(for question: UserQuestion) -> String {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if question.allowsMultipleSelection == true {
            var values = question.options
                .filter(singleSelections.contains)
                .map { question.optionValues[$0] ?? $0 }
            if !text.isEmpty { values.append(text) }
            return values.joined(separator: ", ")
        }
        if !text.isEmpty { return text }
        guard let option = question.options.first(where: singleSelections.contains) else { return "" }
        return question.optionValues[option] ?? option
    }
}

/// iOS brings the first line of a field above the keyboard, but not the lines that
/// come while someone writes, nor the button below that sends them.
private struct StaysAboveKeyboard: ViewModifier {
    @FocusState private var isWriting: Bool

    func body(content: Content) -> some View {
        content
            .focused($isWriting)
            .background { Area(isWriting: isWriting) }
    }

    private struct Area: UIViewRepresentable {
        let isWriting: Bool

        func makeUIView(context _: Context) -> AreaView {
            let view = AreaView()
            view.isUserInteractionEnabled = false
            return view
        }

        func updateUIView(_ view: AreaView, context _: Context) {
            guard isWriting != view.isWriting else { return }
            view.isWriting = isWriting
            // The keyboard may be there already, for the message box.
            view.comeIntoSightSoon()
        }
    }

    private final class AreaView: UIView {
        /// The button below, also in large text, and the edge that fades out in a chat.
        private static let button: CGFloat = 88
        var isWriting = false
        private var height: CGFloat = 0
        private var keyboard = CGRect.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            for name in [UIResponder.keyboardDidShowNotification, UIResponder.keyboardDidHideNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged), name: name, object: nil)
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.height != height else { return }
            height = bounds.height
            comeIntoSightSoon()
        }

        /// The page learns its new length only after the layout.
        func comeIntoSightSoon() {
            DispatchQueue.main.async { [weak self] in self?.comeIntoSight() }
        }

        /// iOS also tells about the same keyboard again, for example while the page is dragged.
        @objc private func keyboardChanged(_ notification: Notification) {
            let isThere = notification.name == UIResponder.keyboardDidShowNotification
            let frame = isThere ? notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect : nil
            guard keyboard != frame ?? .zero else { return }
            keyboard = frame ?? .zero
            if isThere { comeIntoSight() }
        }

        private func comeIntoSight(looks: Int = 0) {
            var parent = isWriting ? superview : nil
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            guard let page = parent as? UIScrollView, !page.isTracking, !page.isDecelerating else { return }
            var area = convert(bounds, to: page)
            area.size.height += Self.button
            // When not all lines have room, the one being written counts.
            let sight = page.bounds.inset(by: page.adjustedContentInset)
            let room = sight.height
            if area.height > room {
                let caret = caret(in: page)
                let top = caret?.minY ?? area.maxY - room
                let end = min(area.maxY, caret.map { $0.maxY + 2 * Self.button } ?? area.maxY)
                area = CGRect(x: area.minX, y: top, width: area.width, height: min(end - top, room))
            }
            // Nobody writes that far away: a long chat is guessing its height again.
            guard sight.minY - area.minY < page.bounds.height, area.maxY - sight.maxY < page.bounds.height else {
                guard looks < 5 else { return }
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(100))
                    self?.comeIntoSight(looks: looks + 1)
                }
                return
            }
            page.scrollRectToVisible(area, animated: !UIAccessibility.isReduceMotionEnabled)
        }

        private func caret(in page: UIView) -> CGRect? {
            guard let field = Self.writing(in: page), let place = field.selectedTextRange?.end else { return nil }
            let caret = (field.textInputView ?? field).convert(field.caretRect(for: place), to: page)
            return caret.minY.isFinite && caret.maxY.isFinite ? caret : nil
        }

        private static func writing(in view: UIView) -> (UIView & UITextInput)? {
            if view.isFirstResponder { return view as? UIView & UITextInput }
            for child in view.subviews {
                if let field = writing(in: child) { return field }
            }
            return nil
        }
    }
}
