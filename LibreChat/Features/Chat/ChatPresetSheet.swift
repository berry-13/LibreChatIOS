import LibreChatDomain

enum ChatPresetSheet: Identifiable {
    case picker
    case create(ChatTargetOption)

    var id: String {
        switch self {
        case .picker: "picker"
        case .create(let target): "create-\(target.id)"
        }
    }
}
