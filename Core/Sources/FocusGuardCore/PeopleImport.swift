/// What an import of people from browser history came to, and what to tell
/// the person about it.
///
/// A browser whose folder macOS refused to open is named, never folded into
/// "no X profile pages were found": from macOS 27 an app is kept out of other
/// apps' folders by default, without a prompt, and reporting that as an empty
/// history sends the person looking for a problem that isn't there.
public struct PeopleImportOutcome: Equatable, Sendable {
    public var filesRead: Int
    public var found: Int
    public var added: Int
    /// Browsers, by display name, whose folder macOS wouldn't let the app read.
    public var refused: [String]

    public init(filesRead: Int, found: Int, added: Int, refused: [String]) {
        self.filesRead = filesRead
        self.found = found
        self.added = added
        self.refused = refused
    }

    /// Full Disk Access is what lets the app into another app's folder.
    public var needsFullDiskAccess: Bool { !refused.isEmpty }

    public var message: String {
        let foundLine = "Found \(found) \(found == 1 ? "person" : "people"), \(added) of them new."
        if !refused.isEmpty {
            let names = Self.list(refused)
            if found == 0 {
                return "macOS kept Focus Guard out of \(names), so no one was found. Give Focus Guard Full Disk Access, then import again."
            }
            return "\(foundLine) macOS kept Focus Guard out of \(names); Full Disk Access would let it in."
        }
        if filesRead == 0 { return "No Chrome-family browser history was found." }
        if found == 0 { return "No X profile pages were found in your browser history." }
        return foundLine
    }

    public var logLine: String {
        let base = "read \(filesRead) history file(s), found \(found), added \(added)"
        return refused.isEmpty ? base : "\(base), refused by macOS: \(refused.joined(separator: ", "))"
    }

    /// "Chrome", "Chrome and Brave", "Chrome, Brave and Edge".
    static func list(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        return names.count == 1 ? last : "\(names.dropLast().joined(separator: ", ")) and \(last)"
    }
}
