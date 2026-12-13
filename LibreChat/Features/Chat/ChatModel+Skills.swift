import DesignKit
import Foundation
import LibreChatDomain
import LibreChatProtocol

extension ChatModel {
    var canPresentSkills: Bool {
        canUseSkillsRemotely()
            && canEditDraft
            // A local draft has no server routing to verify; its reviewed
            // target from the catalog is enough to scope the skill list.
            && (conversation.id.isLocalDraft || routingState == .authoritative)
            && conversation.target != nil
            && !isStreaming
            && activeGeneration == nil
    }

    var availableSkills: [ChatSkillSummary] {
        skillCatalog?.skills ?? []
    }

    var skillSelectionDisabledReason: String? {
        guard !selectedSkillNames.isEmpty else { return nil }
        guard canUseSkillsRemotely() else {
            return "Skills are no longer available for this account. Review the message setup before sending."
        }
        guard let target = conversation.target,
              let catalog = skillCatalog,
              catalog.profileID == profileID,
              catalog.accountID == accountID,
              catalog.target == target,
              catalog.isComplete else {
            return "Review the selected Skills against this model before sending."
        }
        do {
            _ = try catalog.validatedSelection(selectedSkillNames)
            return nil
        } catch {
            return error.userFacingMessage
        }
    }

    func refreshSkillCatalog() async {
        guard canPresentSkills, let target = conversation.target else {
            skillCatalogError = SkillInvocationError.unavailable.localizedDescription
            return
        }
        let expectedTarget = target
        isLoadingSkills = true
        skillCatalogError = nil
        defer { isLoadingSkills = false }
        do {
            let catalog = try await repository.skillInvocationCatalog(for: expectedTarget)
            try Task.checkCancellation()
            guard canUseSkillsRemotely(),
                  conversation.target == expectedTarget,
                  catalog.profileID == profileID,
                  catalog.accountID == accountID,
                  catalog.target == expectedTarget,
                  catalog.isComplete else {
                throw SkillInvocationError.targetChanged
            }
            skillCatalog = catalog
            if let disabled = skillSelectionDisabledReason {
                skillCatalogError = disabled
            }
        } catch is CancellationError {
            return
        } catch {
            skillCatalog = nil
            skillCatalogError = error.userFacingMessage
            if error.isUnauthorized { await onUnauthorized() }
        }
    }

    func toggleSkill(_ skill: ChatSkillSummary) {
        guard canPresentSkills,
              let catalog = skillCatalog,
              catalog.profileID == profileID,
              catalog.accountID == accountID,
              catalog.target == conversation.target,
              catalog.skills.contains(skill),
              skill.availability.isSelectable else { return }
        if let index = selectedSkillNames.firstIndex(of: skill.name) {
            selectedSkillNames.remove(at: index)
        } else if selectedSkillNames.count < 10 {
            selectedSkillNames.append(skill.name)
        } else {
            skillCatalogError = SkillInvocationError.tooManySelected.localizedDescription
        }
    }

    func removeSelectedSkill(named name: String) {
        selectedSkillNames.removeAll { $0 == name }
    }

    @discardableResult
    func replaceSelectedSkills(_ names: [String]) -> Bool {
        if names.isEmpty {
            selectedSkillNames = []
            skillCatalogError = nil
            return true
        }
        guard canPresentSkills,
              let target = conversation.target,
              let catalog = skillCatalog,
              catalog.profileID == profileID,
              catalog.accountID == accountID,
              catalog.target == target,
              catalog.isComplete else {
            skillCatalogError = SkillInvocationError.targetChanged.localizedDescription
            return false
        }
        do {
            selectedSkillNames = try catalog.validatedSelection(names)
            skillCatalogError = nil
            return true
        } catch {
            skillCatalogError = error.userFacingMessage
            return false
        }
    }
}
