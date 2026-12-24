import Foundation
import Testing

/// `swift test` runs outside the app bundle, so these check the catalog against the source code.
struct LocalizationTests {
    private struct Catalog: Decodable {
        struct Entry: Decodable { let localizations: [String: Localization]? }
        struct Localization: Decodable {
            let stringUnit: Unit?
            let variations: Variations?

            var values: [String] {
                (stringUnit.map { [$0.value] } ?? []) + (variations?.plural.values.compactMap(\.stringUnit?.value) ?? [])
            }
        }
        struct Variations: Decodable { let plural: [String: Localization] }
        struct Unit: Decodable { let value: String }
        let strings: [String: Entry]
    }

    private static let root = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func catalog(_ name: String) throws -> Catalog {
        let url = Self.root.appending(path: "Resources/\(name).xcstrings")
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
    }

    private func specifiers(in text: String) -> [String] {
        text.matches(of: /%(?:%|@|lld|d|\.\df)/).map { String($0.output) }
    }

    @Test(arguments: ["Localizable", "InfoPlist"])
    func everyTextHasAllLanguages(name: String) throws {
        for (key, entry) in try catalog(name).strings {
            for language in ["en", "zh-Hans", "zh-Hant"] {
                let values = entry.localizations?[language]?.values ?? []
                #expect(!values.isEmpty, "\(key) has no \(language) text")
                for value in values {
                    #expect(!value.isEmpty, "\(key) has an empty \(language) text")
                    // A wrong or reordered specifier can crash the app.
                    if name == "Localizable" {
                        #expect(specifiers(in: value) == specifiers(in: key), "\(key) in \(language)")
                    }
                }
            }
        }
    }

    @Test func everyChineseLiteralIsInTheCatalog() throws {
        let known = Set(try catalog("Localizable").strings.keys.map {
            $0.replacing(/%(?:@|lld|d|\.\df)/, with: "\u{FFFC}").replacing("%%", with: "%")
        })
        let files = FileManager.default.enumerator(at: Self.root.appending(path: "Sources"), includingPropertiesForKeys: nil)
        var checked = 0
        for case let file as URL in try #require(files) where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                for literal in literals(in: line) where literal.contains(/[\u{4E00}-\u{9FFF}]/) {
                    checked += 1
                    let isKnown = known.contains(literal)
                    #expect(isKnown, "\(file.lastPathComponent): \(literal)")
                }
            }
        }
        #expect(checked > 200)
    }

    /// The string literals of a line, with each interpolation replaced by U+FFFC.
    private func literals(in line: Substring) -> [String] {
        var found: [String] = []
        var current: String?
        var rest = line
        while let char = rest.popFirst() {
            guard current != nil else {
                if char == "/", rest.first == "/" { break }
                if char == "\"" { current = "" }
                continue
            }
            if char == "\"" {
                found.append(current ?? "")
                current = nil
            } else if char == "\\", rest.popFirst() == "(" {
                var depth = 1
                var inString = false
                while depth > 0, let inner = rest.popFirst() {
                    if inner == "\"" { inString.toggle() }
                    if !inString, inner == "(" { depth += 1 }
                    if !inString, inner == ")" { depth -= 1 }
                }
                current?.append("\u{FFFC}")
            } else {
                current?.append(char)
            }
        }
        return found
    }
}
