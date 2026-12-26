# The same meter, sample chat and swipes in every build; switches for the
# suspects only in the newest one. Runs on the test machine only.
import re, sys
root, newest = sys.argv[1], sys.argv[2]
def read(p): return open(p, encoding='utf-8').read()
def edit(path, *pairs):
    p = f'{root}/{path}'; s = read(p)
    for a, b, n in pairs:
        assert s.count(a) == n, (path, a, s.count(a))
        s = s.replace(a, b)
    open(p, 'w', encoding='utf-8').write(s)
fixture = 'LibreChat/App/UIPreviewFixture.swift'
now, s = read(f'{newest}/{fixture}'), read(f'{root}/{fixture}')
answer = re.compile(r'    private static let richAnswer = .*?\n    """\n', re.S)
s = answer.sub(lambda _: answer.search(now).group(0), s, count=1)
if '/api/files/speech/config/get' not in s:
    a = '            case "/api/files", "/api/files/catalog":'
    assert s.count(a) == 1
    s = s.replace(a, '            case "/api/files/speech/config/get":\n                return (200, ["sttExternal": false, "ttsExternal": true] as [String: Any])\n' + a)
if 'import UIKit' not in s: s = s.replace('import QuartzCore\n', 'import QuartzCore\nimport SwiftUI\nimport UIKit\n', 1)
if 'import SwiftUI' not in s: s = s.replace('import UIKit\n', 'import SwiftUI\nimport UIKit\n', 1)
assert 'import UIKit' in s and 'import SwiftUI' in s
start = s.index('/// Writes the time between screen updates')
s = s[:start] + '''/// Writes each screen update with what the chat was doing: 0 at rest, 1 under
/// a finger, 2 coasting, 3 moved by the app; and where the chat stood.
@MainActor
private final class PreviewFrameMeter: NSObject {
    static let shared = PreviewFrameMeter()

    private var link: CADisplayLink?
    private var file: FileHandle?
    private var lastUpdate = CACurrentMediaTime()
    private var lastPhase = 0
    private var lastOffset: CGFloat = 0
    private var ticks = 0
    private var lines = ""
    private weak var chat: UIScrollView?

    func start(path: String) {
        guard FileManager.default.createFile(atPath: path, contents: nil) else { return }
        file = FileHandle(forWritingAtPath: path)
        link = CADisplayLink(target: self, selector: #selector(update))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func update() {
        let now = CACurrentMediaTime()
        ticks += 1
        if chat == nil, ticks % 30 == 0 {
            chat = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\\.windows)
                .flatMap { Self.scrolls(in: $0) }.filter { $0.contentSize.height > 5_000 }
                .max { $0.contentSize.height < $1.contentSize.height }
        }
        let offset = chat?.contentOffset.y ?? 0
        let phase = chat.map { $0.isTracking ? 1 : $0.isDecelerating ? 2 : offset != lastOffset ? 3 : 0 } ?? 0
        lines += "\\(Date().timeIntervalSince1970) \\(now - lastUpdate) \\(lastPhase == 0 ? phase : lastPhase) \\(offset)\\n"
        lastUpdate = now
        lastPhase = phase
        lastOffset = offset
        guard lines.utf8.count > 20_000 else { return }
        try? file?.write(contentsOf: Data(lines.utf8))
        lines = ""
    }

    private static func scrolls(in view: UIView) -> [UIScrollView] {
        view.subviews.flatMap { scrolls(in: $0) } + [view as? UIScrollView].compactMap { $0 }
    }
}

enum PreviewOff {
    private static let names = Set((ProcessInfo.processInfo.environment["PREVIEW_OFF"] ?? "").split(separator: ",").map(String.init))
    static func has(_ name: String) -> Bool { names.contains(name) }
}

extension View {
    @ViewBuilder
    func previewSelectable() -> some View {
        if PreviewOff.has("select") { self } else { textSelection(.enabled) }
    }
}
#endif
'''
open(f'{root}/{fixture}', 'w', encoding='utf-8').write(s)

tests = 'LibreChatUITests/PreviewTourUITests.swift'
t = read(f'{newest}/{tests}')
if 'func testFingers' not in t:
    a = '    func testScrollLongChat() throws {'
    assert t.count(a) == 1
    t = t.replace(a, '''    func testFingers() throws {
        let path = "/tmp/preview-frames-\\(UUID().uuidString).txt"
        let off = ProcessInfo.processInfo.environment["PREVIEW_OFF"] ?? ""
        launch(environment: ["PREVIEW_METER": path, "PREVIEW_OFF": off])
        openSavedChat("conversation-preview-1")
        pause(3)
        let chat = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'chat-view-'")).firstMatch
        var spans: [(String, Date, Date)] = []
        func span(_ name: String, _ swipes: () -> Void) {
            let start = Date()
            swipes()
            spans.append((name, start, Date()))
        }
        span("back") { for _ in 0..<12 { chat.swipeDown(velocity: .fast) } }
        span("again") { for _ in 0..<12 { chat.swipeUp(velocity: .fast) } }
        span("slow") { for _ in 0..<8 { chat.swipeDown(velocity: XCUIGestureVelocity(rawValue: 350)) } }
        pause(6)
        let frames = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\\n").compactMap { line -> [Double]? in
            let parts = line.split(separator: " ").compactMap { Double($0) }
            return parts.count == 4 ? parts : nil
        }
        var report = ""
        for (name, start, end) in spans {
            let part = frames.filter { $0[0] >= start.timeIntervalSince1970 && $0[0] <= end.timeIntervalSince1970 }
            XCTAssertGreaterThan(part.count, 100)
            for phase in 0...3 {
                var seconds = 0.0, lost = 0.0, late = 0, moved = 0.0, worst = 0.0
                for (index, frame) in part.enumerated() where Int(frame[2]) == phase {
                    seconds += frame[1]
                    worst = max(worst, frame[1])
                    if frame[1] > 0.025 { late += 1; lost += frame[1] - 1.0 / 60 }
                    if index > 0 { moved += abs(frame[3] - part[index - 1][3]) }
                }
                report += String(
                    format: "%@ phase=%d seconds=%.2f late=%d lost_ms=%.0f worst_ms=%.0f moved=%.0f\\n",
                    name, phase, seconds, late, lost * 1_000, worst * 1_000, moved
                )
            }
        }
        let results = URL(fileURLWithPath: "/tmp/preview-scroll.txt")
        let earlier = (try? String(contentsOf: results, encoding: .utf8)) ?? ""
        try (earlier + report).write(to: results, atomically: true, encoding: .utf8)
    }

''' + a)
open(f'{root}/{tests}', 'w', encoding='utf-8').write(t)

if root == newest:
    edit('LibreChat/Features/Conversations/ChatListDrawer.swift',
         ('content.background { LeadingEdgeSwipe(onChange: follow) }',
          'content.background { if !PreviewOff.has("edge") { LeadingEdgeSwipe(onChange: follow) } }', 1))
    edit('LibreChat/Features/Chat/MessageRow.swift',
         ('               onPlaygroundInsert == nil {\n                messageBody\n            } else {',
          '               onPlaygroundInsert == nil {\n                messageBody\n            } else if PreviewOff.has("menu") {\n                messageBody\n            } else {', 1),
         ('                    if !isUser, !isStreaming, message.hasText {\n                        ReplyActionRow(',
          '''                    if PreviewOff.has("row") {
                        if !isUser {
                            Menu {
                                Section(message.author.displayName) { messageActions(besideRow: true) }
                            } label: {
                                Image(systemName: "ellipsis.circle").font(.body).foregroundStyle(.secondary)
                                    .frame(width: 44, height: 32, alignment: .leading)
                            }
                        }
                    } else if !isUser, !isStreaming, message.hasText {
                        ReplyActionRow(''', 1))
    edit('LibreChat/Features/Chat/ReplyBlocksView.swift',
         ('.textSelection(.enabled)', '.previewSelectable()', 4),
         ('        if #available(iOS 18.0, *) {\n            scroll\n',
          '''        if PreviewOff.has("side") {
            content.fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
        } else if #available(iOS 18.0, *) {
            scroll
''', 1))
    edit('LibreChat/DesignSystem/AdaptiveGlass.swift',
         ('        if #available(iOS 26.0, *) {\n            scrollEdgeEffectStyle(.hard, for: .top)',
          '        if PreviewOff.has("title") {\n            self\n        } else if #available(iOS 26.0, *) {\n            scrollEdgeEffectStyle(.hard, for: .top)', 1))
