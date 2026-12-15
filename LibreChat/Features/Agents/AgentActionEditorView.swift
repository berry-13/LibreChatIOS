import LibreChatDomain
import LibreChatProtocol
import SwiftUI
import UIKit

/// Creates or edits an agent action from an OpenAPI spec, as the web's
/// action editor does: the spec is parsed on device into the functions the
/// server stores, and the authentication is sent only once confirmed.
struct AgentActionEditorView: View {
    let agentID: AgentID
    let action: AgentAction?
    let repository: LibreChatRepository
    let onUnauthorized: @MainActor () async -> Void
    /// The agent's tools as the server answered after a save or delete; nil when unknown.
    let onChange: ([String]?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var spec = ""
    @State private var auth = AgentActionAuthForm()
    @State private var functions: LibreChatAgentActions.Functions?
    /// The spec `functions` was parsed from; a save needs it to be the current text.
    @State private var validatedSpec: String?
    @State private var validationError: String?
    @State private var isValidating = false
    @State private var hasLoaded = false
    @State private var isSaving = false
    @State private var error: String?
    @State private var showsAuthentication = false
    @State private var confirmsDelete = false
    @State private var background: AgentActionBackgroundState?
    @State private var isSavingBackground = false

    private var canSave: Bool {
        validatedSpec == spec && !(functions?.tools.isEmpty ?? true) && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Authentication") {
                    Button { showsAuthentication = true } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(auth.type.title)
                                    .foregroundStyle(.primary)
                                Text(auth.type.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                Section {
                    TextEditor(text: $spec)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: 220)
                        .overlay(alignment: .topLeading) {
                            if spec.isEmpty {
                                Text("Enter your OpenAPI schema here")
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                        .accessibilityLabel("Schema")
                } header: {
                    Text("Schema")
                } footer: {
                    if let validationError {
                        Text(validationError)
                            .foregroundStyle(.red)
                    }
                }
                if let functions {
                    Section("Available Actions") {
                        ForEach(functions.operations) { operation in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(operation.name)
                                HStack(spacing: 6) {
                                    Text(operation.method.uppercased())
                                        .font(.caption.weight(.semibold))
                                    Text(operation.path)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                } else if isValidating {
                    Section("Available Actions") {
                        ProgressView()
                    }
                }
                if let callbackURL {
                    Section("Callback URL") {
                        Text(callbackURL)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                        Button("Copy Link", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = callbackURL
                        }
                    }
                }
                if let background {
                    Section {
                        Toggle("Background execution", isOn: Binding(
                            get: { background.isEnabled },
                            set: { enabled in Task { await setBackground(enabled) } }
                        ))
                        .disabled(isSavingBackground)
                    } footer: {
                        Text("When enabled, the model can run this tool in the background: the conversation continues immediately while the tool runs, and the model retrieves the result later with the background task tool. Requires the app-level background tools capability.")
                    }
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
                if action != nil {
                    Section {
                        Button("Delete Action", role: .destructive) { confirmsDelete = true }
                    }
                }
            }
            .disabled(isSaving)
            .navigationTitle(action == nil ? "New Action" : (action?.name ?? "Action"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(action == nil ? "Create" : "Update") { Task { await save() } }
                            .disabled(!canSave)
                    }
                }
            }
            .sheet(isPresented: $showsAuthentication) {
                AgentActionAuthenticationView(form: auth) { auth = $0 }
            }
            .confirmationDialog("Delete Action", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await delete() } }
            } message: {
                Text("Are you sure you want to delete this action?")
            }
        }
        .interactiveDismissDisabled(isSaving)
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            spec = action?.rawSpec ?? ""
            auth = AgentActionAuthForm(action: action)
        }
        .task(id: spec) { await validate() }
        .task { await loadBackground() }
    }

    /// The web's `/api/actions/:id/oauth/callback` on the server's origin, for an OAuth action that exists.
    private var callbackURL: String? {
        guard let action, auth.type == .oauth,
              let base = URLComponents(url: repository.profile.baseURL, resolvingAgainstBaseURL: false),
              let scheme = base.scheme, let host = base.host
        else { return nil }
        let port = base.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)/api/actions/\(action.id)/oauth/callback"
    }

    /// The saved action's switch; OAuth actions have none, since a detached
    /// run could never show their sign-in prompt.
    private func loadBackground() async {
        guard let action, action.auth?["type"]?.stringValue != "oauth" else { return }
        background = try? await repository.agentActionBackground(agentID: agentID, action: action)
    }

    /// Applies at once: the switch writes the agent's tool options.
    private func setBackground(_ enabled: Bool) async {
        guard let action, !isSavingBackground else { return }
        isSavingBackground = true
        defer { isSavingBackground = false }
        do {
            background = try await repository.setAgentActionBackground(agentID: agentID, action: action, enabled: enabled)
        } catch {
            if error.isUnauthorized { await onUnauthorized(); return }
            self.error = error.userFacingMessage
        }
    }

    private func validate() async {
        let input = spec
        guard !input.isEmpty else {
            functions = nil
            validatedSpec = nil
            validationError = nil
            isValidating = false
            return
        }
        isValidating = true
        // The stored spec is shown at once; typing waits like the web's 800 ms debounce.
        if input != action?.rawSpec {
            try? await Task.sleep(for: .milliseconds(800))
            if Task.isCancelled { return }
        }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<LibreChatAgentActions.Functions, ValidationFailure> in
            let validation = LibreChatAgentActions.validate(input)
            guard validation.status, let parsed = validation.spec else {
                return .failure(ValidationFailure(message: validation.message))
            }
            do {
                return .success(try LibreChatAgentActions.functions(from: parsed))
            } catch {
                return .failure(ValidationFailure(message: "Error parsing OpenAPI spec."))
            }
        }.value
        guard !Task.isCancelled, input == spec else { return }
        isValidating = false
        switch result {
        case let .success(parsed):
            functions = parsed
            validatedSpec = input
            validationError = nil
        case let .failure(failure):
            functions = nil
            validatedSpec = nil
            validationError = failure.message
        }
    }

    private func save() async {
        guard canSave, let functions else { return }
        isSaving = true
        error = nil
        defer { isSaving = false }
        do {
            let metadata = try LibreChatAgentActions.saveMetadata(
                existing: action,
                rawSpec: spec,
                operations: functions.operations,
                auth: auth
            )
            let saved = try await repository.saveAgentAction(
                agentID: agentID,
                actionID: action?.id,
                metadata: metadata,
                functions: functions.tools
            )
            onChange(saved.tools)
            dismiss()
        } catch LibreChatAgentActions.SaveError.invalidDomain {
            error = "The spec's server URL needs a host name."
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            self.error = error.userFacingMessage
        }
    }

    private func delete() async {
        guard let action, !isSaving else { return }
        isSaving = true
        error = nil
        defer { isSaving = false }
        do {
            let tools = try await repository.deleteAgentAction(agentID: agentID, actionID: action.id)
            onChange(tools)
            dismiss()
        } catch {
            if error.isUnauthorized { await onUnauthorized() }
            self.error = error.userFacingMessage
        }
    }
}

private struct ValidationFailure: Error {
    let message: String
}

/// The action's authentication method and its fields. Done confirms them, as
/// the web's dialog does; Cancel leaves the action's authentication as it was.
private struct AgentActionAuthenticationView: View {
    @State var form: AgentActionAuthForm
    let onDone: (AgentActionAuthForm) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Method", selection: $form.type) {
                        ForEach(AgentActionAuthForm.AuthType.allCases, id: \.self) { type in
                            Text(type.title).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(form.type.subtitle)
                }
                switch form.type {
                case .none:
                    EmptyView()
                case .serviceHTTP:
                    Section {
                        SecureField("API Key", text: $form.apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Picker("Auth Type", selection: $form.authorizationType) {
                            ForEach(AgentActionAuthForm.AuthorizationType.allCases, id: \.self) { type in
                                Text(type.title).tag(type)
                            }
                        }
                        if form.authorizationType == .custom {
                            TextField("Custom Header Name", text: $form.customAuthHeader, prompt: Text("X-Api-Key"))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                case .oauth:
                    Section {
                        SecureField("Client ID", text: $form.oauthClientID)
                        SecureField("Client Secret", text: $form.oauthClientSecret)
                        TextField("Authorization URL", text: $form.authorizationURL)
                            .keyboardType(.URL)
                        TextField("Token URL", text: $form.clientURL)
                            .keyboardType(.URL)
                        TextField("Scope", text: $form.scope)
                        Picker("Token Exchange Method", selection: $form.tokenExchangeMethod) {
                            ForEach(AgentActionAuthForm.TokenExchangeMethod.allCases, id: \.self) { method in
                                Text(method.title).tag(method)
                            }
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
            }
            .navigationTitle("Authentication")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        var confirmed = form
                        confirmed.savedAuthFields = true
                        onDone(confirmed)
                        dismiss()
                    }
                    .disabled(!form.isComplete)
                }
            }
        }
    }
}

extension AgentActionAuthForm.AuthType {
    var title: String {
        switch self {
        case .none: "None"
        case .serviceHTTP: "API Key"
        case .oauth: "OAuth"
        }
    }

    var subtitle: String {
        switch self {
        case .none: "No authentication required"
        case .serviceHTTP: "Send a key or token with each request"
        case .oauth: "Authorize through an OAuth 2.0 provider"
        }
    }
}

private extension AgentActionAuthForm.AuthorizationType {
    var title: String {
        switch self {
        case .basic: "Basic"
        case .bearer: "Bearer"
        case .custom: "Custom"
        }
    }
}

private extension AgentActionAuthForm.TokenExchangeMethod {
    var title: String {
        switch self {
        case .defaultPost: "Default (POST request)"
        case .basicAuthHeader: "Basic authorization header"
        }
    }
}
