# Same meter, same test server and a scroll made by the app itself in each build.
import sys
root=sys.argv[1]; p=root+'/LibreChat/App/UIPreviewFixture.swift'; s=open(p).read()
def put(a,b):
    global s
    assert s.count(a)==1,a
    s=s.replace(a,b)
put('lines += "\\(Date().timeIntervalSince1970) \\(now - lastUpdate)\\n"',
    'lines += "\\(Date().timeIntervalSince1970) \\(now - lastUpdate) \\(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))\\n"\n        drive()')
if '/api/files/speech/config/get' not in s:
    b='            case "/api/files", "/api/files/catalog":'
    put(b,'            case "/api/files/speech/config/get":\n                return (200, ["sttExternal": false, "ttsExternal": true] as [String: Any])\n'+b)
put('    @objc private func update() {','''    private var tick = 0
    private var step = 0
    private var chat: UIScrollView?
    private var marks = ""

    /// Three times 600 steps up and 600 back down, the same distance however long it takes.
    private func drive() {
        tick += 1
        if step == 0 {
            guard tick % 30 == 0, FileManager.default.fileExists(atPath: "/tmp/preview-go") else { return }
            try? FileManager.default.removeItem(atPath: "/tmp/preview-go")
            chat = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\\.windows)
                .flatMap { Self.scrolls(in: $0) }.max { $0.contentSize.height < $1.contentSize.height }
        }
        guard let chat, step <= 3_600 else { return }
        if step % 600 == 0 { marks += "\\(Date().timeIntervalSince1970) \\(chat.contentOffset.y) \\(chat.contentSize.height)\\n" }
        step += 1
        if step > 3_600 {
            try? marks.write(toFile: "/tmp/preview-done", atomically: true, encoding: .utf8)
            return
        }
        // Mode 1 moves evenly, the others like twelve quick flicks that run out.
        let isEven = ProcessInfo.processInfo.environment["PREVIEW_DRIVE"] == "1"
        let distance = isEven ? 60 : 110 * pow(0.95, Double((step - 1) % 50))
        chat.contentOffset.y += (step - 1) / 600 % 2 == 0 ? -distance : distance
    }

    private static func scrolls(in view: UIView) -> [UIScrollView] {
        view.subviews.flatMap { scrolls(in: $0) } + [view as? UIScrollView].compactMap { $0 }
    }

    @objc private func update() {''')
if 'import UIKit' not in s: s=s.replace('import QuartzCore\n','import QuartzCore\nimport UIKit\n',1)
assert 'import UIKit' in s
put('        file = FileHandle(forWritingAtPath: path)\n','        file = FileHandle(forWritingAtPath: path)\n        try? "\\(getpid())".write(toFile: "/tmp/preview-pid", atomically: true, encoding: .utf8)\n')
open(p,'w').write(s)
