import SwiftUI
import UIKit

/// Colours for comments, texts, numbers and keywords in a reply's code. It
/// reads the letters once from start to end; languages it does not know stay
/// plain, because a wrong colour misleads more than none.
enum CodeColors {
    enum Kind: Equatable {
        case comment, text, number, keyword
    }

    struct Token: Equatable {
        let range: Range<Int>
        let kind: Kind
    }

    /// Scrolling back through a long chat draws the same code again.
    private nonisolated(unsafe) static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.totalCostLimit = 4 * 1_024 * 1_024
        return cache
    }()

    /// NSCache requires class values.
    private final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    static func colored(_ code: String, language: String?) -> AttributedString {
        guard let name = language else { return AttributedString(code) }
        let key = "\(name)\n\(code)" as NSString
        if let box = cache.object(forKey: key) { return box.value }
        guard let language = CodeLanguage(name: name) else { return AttributedString(code) }
        let bytes = Array(code.utf8)
        var result = AttributedString()
        var end = 0
        func append(_ range: Range<Int>, _ kind: Kind?) {
            guard !range.isEmpty else { return }
            var piece = AttributedString(String(decoding: bytes[range], as: UTF8.self))
            if let kind { piece.foregroundColor = color(kind) }
            result.append(piece)
        }
        for token in tokens(in: bytes, language: language) {
            append(end..<token.range.lowerBound, nil)
            append(token.range, token.kind)
            end = token.range.upperBound
        }
        append(end..<bytes.count, nil)
        cache.setObject(Box(result), forKey: key, cost: bytes.count)
        return result
    }

    /// Ranges count bytes. Only plain letters start or end a token, so a range
    /// never cuts a character in two.
    static func tokens(in code: [UInt8], language: CodeLanguage) -> [Token] {
        var tokens: [Token] = []
        var position = 0

        func starts(_ mark: String, at index: Int) -> Bool {
            let mark = mark.utf8
            return index + mark.count <= code.count && zip(mark, code[index...]).allSatisfy(==)
        }
        func indexAfter(_ mark: String, from start: Int, staysOnLine: Bool = false) -> Int? {
            var index = start
            while index < code.count {
                if staysOnLine, code[index] == newline { return nil }
                if code[index] == backslash, mark != "*/", mark != "-->" { index += 2; continue }
                if starts(mark, at: index) { return index + mark.utf8.count }
                index += 1
            }
            return nil
        }
        func add(_ kind: Kind, until end: Int) {
            tokens.append(Token(range: position..<end, kind: kind))
            position = end
        }

        scan: while position < code.count {
            let byte = code[position]
            if let mark = language.lineComments.first(where: { starts($0, at: position) }),
               // `$#` and `a#b` are not comments.
               mark != "#" || position == 0 || isSpace(code[position - 1]) {
                add(.comment, until: code[position...].firstIndex(of: newline) ?? code.count)
                continue
            }
            for (open, close) in language.blockComments where starts(open, at: position) {
                add(.comment, until: indexAfter(close, from: position + open.utf8.count) ?? code.count)
                continue scan
            }
            for mark in language.longTexts where starts(mark, at: position) {
                // One that is still arriving goes on to the end.
                add(.text, until: indexAfter(mark, from: position + mark.utf8.count) ?? code.count)
                continue scan
            }
            for mark in language.texts where starts(mark, at: position) {
                guard let end = indexAfter(mark, from: position + 1, staysOnLine: true) else { break }
                add(.text, until: end)
                continue scan
            }
            if isWord(byte) {
                let end = code[position...].firstIndex { !isWord($0) } ?? code.count
                if isDigit(byte) {
                    // Also the part after the point of 3.14.
                    var last = end
                    if last + 1 < code.count, code[last] == point, isDigit(code[last + 1]) {
                        last = code[(last + 1)...].firstIndex { !isWord($0) } ?? code.count
                    }
                    add(.number, until: last)
                } else {
                    let word = String(decoding: code[position..<end], as: UTF8.self)
                    if language.keywords.contains(language.ignoresCase ? word.lowercased() : word) {
                        add(.keyword, until: end)
                    } else {
                        position = end
                    }
                }
                continue
            }
            position += 1
        }
        return tokens
    }

    private static let newline = UInt8(ascii: "\n")
    private static let backslash = UInt8(ascii: "\\")
    private static let point = UInt8(ascii: ".")

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }
    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
    private static func isWord(_ byte: UInt8) -> Bool {
        isDigit(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 95 || byte >= 128
    }

    /// Each reads well on the block's ground in light and dark.
    private static func color(_ kind: Kind) -> Color {
        switch kind {
        case .comment: dynamic(light: 0x5C6068, dark: 0x9EA3AB)
        case .text: dynamic(light: 0x1E6B37, dark: 0x8FD6A0)
        case .number: dynamic(light: 0x0B57A4, dark: 0x8CC4FF)
        case .keyword: dynamic(light: 0x8A2A86, dark: 0xE0A3E6)
        }
    }

    private static func dynamic(light: Int, dark: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1
            )
        })
    }
}

/// What tells comments, texts and keywords apart in a language.
struct CodeLanguage {
    var lineComments: [String] = []
    var blockComments: [(String, String)] = []
    /// May go over several lines. Looked for before `texts`.
    var longTexts: [String] = []
    var texts = ["\"", "'"]
    var ignoresCase = false
    var keywords: Set<String> = []

    init?(name: String) {
        switch name.lowercased().prefix(while: { !$0.isWhitespace }) {
        case "swift":
            slashes(texts: ["\""], long: ["\"\"\""])
            words("actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func guard if import in init inout internal is let mutating nil open operator override private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias var weak where while")
        case "js", "javascript", "jsx", "mjs", "ts", "typescript", "tsx":
            slashes(long: ["`"])
            words("abstract any as async await boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let new null number of private protected public readonly return set static string super switch this throw true try type typeof undefined unknown var void while yield")
        case "java", "kotlin", "kt", "scala", "dart", "groovy":
            slashes(long: ["\"\"\""])
            words("abstract as assert async await boolean break byte case catch char class companion const continue data def default do double else enum extends false final finally float for fun if implements import in instanceof int interface internal is lateinit long new null object override package private protected public required return sealed short static super suspend switch this throw throws trait true try typealias val var void when while with")
        case "c", "h", "cpp", "c++", "cc", "hpp", "objc", "objective-c", "csharp", "cs", "c#":
            slashes()
            words("auto async await base bool break case catch char class const constexpr continue decimal default delete do double else enum explicit extern false final finally float for foreach friend goto if in inline int interface internal is lock long namespace new noexcept null nullptr object operator out override params private protected public readonly ref register return sealed short signed sizeof static string struct switch template this throw true try typedef typename uint union unsigned using var virtual void volatile while yield")
        case "go", "golang":
            slashes(long: ["`"])
            words("any bool break byte case chan const continue default defer else error fallthrough false float32 float64 for func go goto if import int int32 int64 interface iota map nil package range return rune select string struct switch true type uint var")
        case "rust", "rs":
            // 'a names a lifetime.
            slashes(texts: ["\""])
            words("as async await bool break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static str struct super trait true type unsafe use usize where while i32 i64 u8 u32 u64 f32 f64")
        case "php":
            slashes()
            lineComments.append("#")
            words("abstract array as bool break case catch class const continue default do echo else elseif extends false final finally float fn for foreach function if implements int interface match namespace new null private protected public readonly require return static string switch this throw trait true try use var void while yield")
        case "python", "py", "python3":
            hashes(long: ["\"\"\"", "'''"])
            words("and as assert async await break case class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return self True try while with yield")
        case "ruby", "rb":
            hashes()
            words("alias and begin break case class def defined do else elsif end ensure false for if in module next nil not or raise redo rescue retry return self super then true undef unless until when while yield")
        case "bash", "sh", "shell", "zsh", "console":
            hashes()
            words("case do done elif else esac exit export fi for function if in local return select set shift source then until while")
        case "yaml", "yml", "toml", "ini":
            hashes()
            words("true false null yes no on off")
        case "dockerfile", "docker":
            hashes()
            ignoresCase = true
            words("add arg as cmd copy entrypoint env expose from healthcheck label run user volume workdir")
        case "r":
            hashes()
            words("break else FALSE for function if in library next NULL NA repeat return TRUE while")
        case "sql", "mysql", "postgres", "postgresql", "sqlite", "psql":
            lineComments = ["--"]
            blockComments = [("/*", "*/")]
            ignoresCase = true
            words("add all alter and any as asc between bigint boolean by cascade case check column constraint create cross date default delete desc distinct drop else end exists false foreign from full group having if in index inner insert int integer into is join key left like limit not null numeric offset on or order outer over partition primary references returning right select serial set table text then timestamp true union unique update using values varchar view when where with")
        case "json", "jsonc", "json5":
            slashes(texts: ["\""])
            words("true false null")
        case "css", "scss", "less":
            blockComments = [("/*", "*/")]
            words("important")
        case "html", "xml", "svg", "vue":
            // An apostrophe in the words between two tags starts nothing.
            blockComments = [("<!--", "-->")]
            texts = ["\""]
        default:
            return nil
        }
    }

    private mutating func slashes(texts: [String] = ["\"", "'"], long: [String] = []) {
        lineComments = ["//"]
        blockComments = [("/*", "*/")]
        self.texts = texts
        longTexts = long
    }

    private mutating func hashes(long: [String] = []) {
        lineComments = ["#"]
        longTexts = long
    }

    private mutating func words(_ list: String) {
        keywords = Set(list.split(separator: " ").map(String.init))
    }
}
