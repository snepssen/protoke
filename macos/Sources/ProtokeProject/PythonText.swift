import Foundation

/// The few Python string operations Protoke's file matching relies on,
/// spelled out so native discovery pairs files exactly as the studio did.
package enum PythonText {
    /// `str.casefold()`: full Unicode case folding (ß → ss).
    package static func casefold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive], locale: nil)
    }

    /// `unicodedata.normalize("NFKC", text)`.
    package static func nfkc(_ text: String) -> String { text.precomposedStringWithCompatibilityMapping }

    /// A character `re`'s `\w` matches in a `str` pattern: `isalnum()` or `_`.
    package static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "_" { return true }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return scalar.properties.numericType != nil
        }
    }

    /// `str.isdigit()`: non-empty and every character a decimal or digit.
    package static func isDigits(_ text: Substring) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            $0.properties.numericType == .decimal || $0.properties.numericType == .digit
        }
    }

    /// `os.path.splitext`: the extension starts at the last dot that is not leading.
    package static func splitExtension(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), name[..<dot].contains(where: { $0 != "." }) else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }

    /// `pathlib.PurePath.suffix` of a path's last component.
    package static func suffix(_ path: String) -> String {
        let name = path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else { return "" }
        return String(name[dot...])
    }
}
