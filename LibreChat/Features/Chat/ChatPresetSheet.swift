import LibreChatDomain

enum ChatPresetSheet: Identifiable {
    case picker
    case create(ChatTargetOption, ChatParameters)

    var id: String {
        switch self {
        case .picker: "picker"
        case .create(let target, _): "create-\(target.id)"
        }
    }
}
