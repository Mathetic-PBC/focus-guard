import Foundation

/// An email written while Gmail was blocked, kept on this Mac until it can be
/// handed to Gmail.
public struct MailDraft: Codable, Equatable, Identifiable, Sendable {
    /// Gmail's limit for everything attached to one message.
    public static let attachmentBytes = 25 * 1024 * 1024

    public var id: String
    /// Recipients as they were typed: a bare address, or a name with the
    /// address in angle brackets.
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var body: String
    /// Attached files, as paths inside the drafts' media folder. Each is a
    /// folder of its own holding the file under its real name, because the
    /// name is what the person receiving it sees.
    public var attachments: [String]
    /// The Gmail address to write from, for a browser signed in to several.
    /// Nil leaves it to whichever account Gmail opens first.
    public var account: String?
    public var createdAt: Date
    /// When Gmail's compose page was opened with this message. Whether it was
    /// then sent can't be seen from here, so the draft stays until removed.
    public var openedAt: Date?

    public init(
        id: String = UUID().uuidString, to: [String] = [], cc: [String] = [], bcc: [String] = [],
        subject: String = "", body: String = "", attachments: [String] = [], account: String? = nil,
        createdAt: Date, openedAt: Date? = nil
    ) {
        self.id = id
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
        self.attachments = attachments
        self.account = account
        self.createdAt = createdAt
        self.openedAt = openedAt
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        to = try values.decodeIfPresent([String].self, forKey: .to) ?? []
        cc = try values.decodeIfPresent([String].self, forKey: .cc) ?? []
        bcc = try values.decodeIfPresent([String].self, forKey: .bcc) ?? []
        subject = try values.decodeIfPresent(String.self, forKey: .subject) ?? ""
        body = try values.decodeIfPresent(String.self, forKey: .body) ?? ""
        attachments = try values.decodeIfPresent([String].self, forKey: .attachments) ?? []
        account = try values.decodeIfPresent(String.self, forKey: .account)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        openedAt = try values.decodeIfPresent(Date.self, forKey: .openedAt)
    }

    public var isEmpty: Bool {
        to.isEmpty && cc.isEmpty && bcc.isEmpty && subject.isEmpty && body.isEmpty && attachments.isEmpty
    }

    /// Everyone the message is addressed to, in any of the three fields.
    public var recipients: [String] { to + cc + bcc }
}

/// Someone written to before, offered while a recipient is typed.
public struct Correspondent: Codable, Equatable, Identifiable, Sendable {
    /// As it was typed, name included when there was one.
    public var entry: String
    public var lastUsed: Date
    public var uses: Int

    public var id: String { (MailText.address(of: entry) ?? entry).lowercased() }
    public var address: String { MailText.address(of: entry) ?? entry }
    public var name: String? { MailText.name(of: entry) }

    public init(entry: String, lastUsed: Date, uses: Int = 1) {
        self.entry = entry
        self.lastUsed = lastUsed
        self.uses = uses
    }
}

extension DraftBook {
    public static let correspondentLimit = 2000

    /// Adds an email draft, or replaces the one with the same id. Returns nil,
    /// and changes nothing, when the message has nothing in it. A draft may be
    /// saved with no recipient or with one that isn't an address yet: it is a
    /// draft. Only real addresses are remembered for next time.
    @discardableResult
    public mutating func saveMail(_ message: MailDraft, now: Date) -> MailDraft? {
        var tidy = message
        tidy.to = message.to.map(MailText.trimmed).filter { !$0.isEmpty }
        tidy.cc = message.cc.map(MailText.trimmed).filter { !$0.isEmpty }
        tidy.bcc = message.bcc.map(MailText.trimmed).filter { !$0.isEmpty }
        tidy.subject = MailText.trimmed(message.subject)
        tidy.body = message.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = MailText.trimmed(message.account ?? "")
        tidy.account = account.isEmpty ? nil : account
        tidy.openedAt = nil
        guard !tidy.isEmpty else { return nil }

        rememberCorrespondents(tidy.recipients, now: now)
        mailAccount = tidy.account
        if let index = mail.firstIndex(where: { $0.id == tidy.id }) {
            tidy.createdAt = mail[index].createdAt
            mail[index] = tidy
            return tidy
        }
        tidy.createdAt = now
        mail.insert(tidy, at: 0)
        return tidy
    }

    @discardableResult
    public mutating func removeMail(_ id: String) -> MailDraft? {
        guard let index = mail.firstIndex(where: { $0.id == id }) else { return nil }
        return mail.remove(at: index)
    }

    /// Puts back a message that was removed, where its date says it belongs.
    public mutating func restoreMail(_ message: MailDraft) {
        guard !mail.contains(where: { $0.id == message.id }) else { return }
        let index = mail.firstIndex { $0.createdAt < message.createdAt } ?? mail.endIndex
        mail.insert(message, at: index)
    }

    public mutating func markMailOpened(_ id: String, now: Date?) {
        guard let index = mail.firstIndex(where: { $0.id == id }) else { return }
        mail[index].openedAt = now
    }

    /// Every attachment an email draft still points at.
    public var attachmentsInUse: Set<String> {
        Set(mail.flatMap(\.attachments))
    }

    private mutating func rememberCorrespondents(_ entries: [String], now: Date) {
        for entry in entries {
            guard let address = MailText.address(of: entry) else { continue }
            if let index = correspondents.firstIndex(where: { $0.id == address.lowercased() }) {
                correspondents[index].lastUsed = now
                correspondents[index].uses += 1
                // A name learned later is kept. A bare address typed later
                // doesn't take a known name away.
                if MailText.name(of: entry) != nil { correspondents[index].entry = entry }
            } else {
                correspondents.append(Correspondent(entry: entry, lastUsed: now))
            }
        }
        if correspondents.count > Self.correspondentLimit {
            correspondents = Array(
                correspondents.sorted { $0.lastUsed > $1.lastUsed }.prefix(Self.correspondentLimit))
        }
    }

    /// Correspondents to offer for the part of a recipient typed so far, most
    /// recently written to first. The text is matched against the start of
    /// the address, the start of its domain, and the start of any word of the
    /// name. Anyone in `excluding` is already on the message.
    public func correspondents(matching partial: String, excluding: [String] = [], limit: Int = 5) -> [Correspondent] {
        let wanted = MailText.trimmed(partial).lowercased()
        guard !wanted.isEmpty else { return [] }
        let taken = Set(excluding.compactMap { MailText.address(of: $0)?.lowercased() })
        let found = correspondents.filter { person in
            guard !taken.contains(person.id) else { return false }
            if person.id.hasPrefix(wanted) { return true }
            if let domain = person.id.split(separator: "@").last, domain.hasPrefix(wanted) { return true }
            guard let name = person.name?.lowercased() else { return false }
            if name.hasPrefix(wanted) { return true }
            return name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(wanted) }
        }
        return Array(found.sorted {
            $0.lastUsed != $1.lastUsed ? $0.lastUsed > $1.lastUsed : $0.id < $1.id
        }.prefix(limit))
    }
}

/// What a recipient field holds, and the address that opens Gmail's compose
/// page with a message filled in.
public enum MailText {
    /// The longest address handed to Gmail. Google's servers answer an
    /// address much past 8,000 characters with "400 Bad Request", measured
    /// against mail.google.com with filler text. The margin is for what Gmail
    /// adds when it redirects to the signed-in account.
    public static let addressLimit = 7600

    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where the top-level separators are: commas, semicolons and line breaks
    /// that aren't inside a quoted name or angle brackets.
    private static func separators(in field: String) -> [String.Index] {
        var found: [String.Index] = []
        var quoted = false
        var angled = false
        for index in field.indices {
            switch field[index] {
            case "\"":
                quoted.toggle()
            case "<":
                if !quoted { angled = true }
            case ">":
                if !quoted { angled = false }
            case ",", ";", "\n", "\r\n", "\r":
                if !quoted, !angled { found.append(index) }
            default:
                break
            }
        }
        return found
    }

    /// The recipients typed into a field, in order, each once. They are split
    /// at commas, semicolons and line breaks, and several bare addresses with
    /// only spaces between them count as several.
    public static func entries(in field: String) -> [String] {
        var pieces: [String] = []
        var start = field.startIndex
        for separator in separators(in: field) {
            pieces.append(String(field[start..<separator]))
            start = field.index(after: separator)
        }
        pieces.append(String(field[start...]))

        var entries: [String] = []
        func add(_ entry: String) {
            let key = (address(of: entry) ?? entry).lowercased()
            if !entries.contains(where: { (address(of: $0) ?? $0).lowercased() == key }) { entries.append(entry) }
        }
        for piece in pieces.map(trimmed) where !piece.isEmpty {
            let words = piece.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.count > 1, !piece.contains("<"), words.allSatisfy({ address(of: $0) != nil }) {
                words.forEach(add)
            } else {
                add(piece)
            }
        }
        return entries
    }

    /// The bare address in an entry, or nil when it doesn't hold one.
    public static func address(of entry: String) -> String? {
        var candidate = trimmed(entry)
        if let open = candidate.lastIndex(of: "<"), let close = candidate.lastIndex(of: ">"), open < close {
            candidate = trimmed(String(candidate[candidate.index(after: open)..<close]))
        }
        let parts = candidate.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty,
              !candidate.contains(where: { $0.isWhitespace || "<>,;\"()".contains($0) })
        else { return nil }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return nil }
        return candidate
    }

    /// The name written before an address in angle brackets, without quotes.
    public static func name(of entry: String) -> String? {
        guard address(of: entry) != nil, let open = entry.lastIndex(of: "<") else { return nil }
        let name = entry[..<open].trimmingCharacters(in: CharacterSet(charactersIn: "\" \t"))
        return name.isEmpty ? nil : name
    }

    /// Entries in a field that aren't addresses, for saying so before the
    /// message reaches Gmail.
    public static func unreadable(in field: String) -> [String] {
        entries(in: field).filter { address(of: $0) == nil }
    }

    /// The recipient being typed at the end of a field: everything after the
    /// last separator.
    public static func entryBeingTyped(in field: String) -> String {
        guard let last = separators(in: field).last else { return trimmed(field) }
        return trimmed(String(field[field.index(after: last)...]))
    }

    /// `field` with the recipient being typed at its end finished as `entry`,
    /// ready for the next one.
    public static func completing(_ field: String, with entry: String) -> String {
        guard let last = separators(in: field).last else { return "\(entry), " }
        return "\(field[...last]) \(entry), "
    }

    public struct Handover: Equatable, Sendable {
        public let url: URL
        /// True when the message was too long to ride in the address. Its
        /// text then has to reach Gmail's message box another way.
        public let bodyLeftOut: Bool
    }

    /// Gmail's compose page, opened with the message filled in. Gmail keeps
    /// what it is given as a draft of its own, and nothing is sent until Send
    /// is pressed there. Files can't be passed this way.
    public static func handover(for message: MailDraft) -> Handover? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func pair(_ name: String, _ value: String) -> String? {
            guard !value.isEmpty, let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed)
            else { return nil }
            return "\(name)=\(encoded)"
        }
        var pairs = ["view=cm", "fs=1"]
        // Chooses between the accounts the browser is signed in to.
        if let account = message.account { pairs += [pair("authuser", account)].compactMap { $0 } }
        pairs += [
            pair("to", message.to.joined(separator: ",")),
            pair("cc", message.cc.joined(separator: ",")),
            pair("bcc", message.bcc.joined(separator: ",")),
            pair("su", message.subject),
        ].compactMap { $0 }

        let head = "https://mail.google.com/mail/?" + pairs.joined(separator: "&")
        let body = pair("body", message.body.replacingOccurrences(of: "\r\n", with: "\n"))
        if let body, head.count + 1 + body.count <= addressLimit, let url = URL(string: "\(head)&\(body)") {
            return Handover(url: url, bodyLeftOut: false)
        }
        guard let url = URL(string: head) else { return nil }
        return Handover(url: url, bodyLeftOut: body != nil)
    }
}
