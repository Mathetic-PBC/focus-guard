import Foundation

/// Phone numbers as people type them, reduced to one form (E.164: "+" and the
/// country code and number, digits only) so that "(415) 555-0132" typed in the
/// settings pane and "+14155550132" stored by Messages are recognised as the
/// same friend.
public enum PhoneNumber {
    /// E.164, or nil when the text is not a phone number.
    ///
    /// Spaces, dashes, dots and parentheses are dropped. A leading "+" keeps the
    /// country code as typed and a leading "00" means the same. Without either,
    /// only North American numbers are understood: 10 digits, or 11 starting
    /// with 1. Anything else without a country code is refused rather than
    /// guessed at, because a wrong guess would match the wrong person's replies.
    /// Letters are refused too, so an email address is never taken for a number.
    public static func normalize(_ raw: String) -> String? {
        var digits = ""
        var plus = false
        for character in raw {
            if let digit = character.asciiDigit {
                digits.append(digit)
            } else if character == "+" {
                // Only as the very first thing; "+" anywhere else is not a number.
                guard !plus, digits.isEmpty else { return nil }
                plus = true
            } else if !isSeparator(character) {
                return nil
            }
        }

        let international: String
        if plus {
            international = digits
        } else if digits.hasPrefix("00") {
            international = String(digits.dropFirst(2))
        } else if digits.count == 10 {
            international = "1" + digits
        } else if digits.count == 11, digits.hasPrefix("1") {
            international = digits
        } else {
            return nil
        }

        // No country code starts with 0, and E.164 allows at most 15 digits.
        guard (8...15).contains(international.count), !international.hasPrefix("0") else { return nil }
        return "+" + international
    }

    /// What may sit between the digits of a number. Copying a number out of
    /// Contacts can bring invisible direction marks along, so those (Unicode
    /// format characters) are dropped as well, as are the dashes that word
    /// processors and web pages substitute for "-".
    private static func isSeparator(_ character: Character) -> Bool {
        if character.isWhitespace || "-.()\u{2010}\u{2011}\u{2012}\u{2013}\u{2014}\u{2212}".contains(character) {
            return true
        }
        return character.unicodeScalars.allSatisfy { $0.properties.generalCategory == .format }
    }
}

private extension Character {
    /// 0-9 only. Other scripts' digits are not accepted, so nothing surprising
    /// slips through into a number Messages would never store.
    var asciiDigit: Character? {
        guard let ascii = asciiValue, (48...57).contains(ascii) else { return nil }
        return self
    }
}

/// Someone who can vouch, by text, that the person is with them.
public struct Friend: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// E.164, as `PhoneNumber.normalize` gives it.
    public var number: String

    public init(id: String = UUID().uuidString, name: String, number: String) {
        self.id = id
        self.name = name
        self.number = number
    }
}

/// Why a friend could not be added.
public enum FriendError: Error, Equatable, Sendable {
    case emptyName, notANumber, ownNumber, duplicate

    /// One plain sentence for the settings pane.
    public var message: String {
        switch self {
        case .emptyName:
            return "Give this friend a name."
        case .notANumber:
            return "That isn't a phone number; include the area code, or + and the country code outside the US and Canada."
        case .ownNumber:
            return "That's one of your own numbers or addresses, and a friend has to be someone else."
        case .duplicate:
            return "You've already added a friend with that number."
        }
    }
}

/// Adding friends, with the checks that keep the unlock honest.
public enum FriendBook {
    /// The friend to add, or why not.
    ///
    /// `own` holds the person's own handles: phone numbers in any formatting,
    /// and email handles. A friend who is really the person would let them text
    /// themself YES and approve their own request, so their own number is
    /// refused however it is typed. That check comes before the phone number
    /// check, so typing one's own email address is answered as "that's you"
    /// rather than "that isn't a number".
    public static func validate(name: String, number: String, existing: [Friend], own: Set<String>) -> Result<Friend, FriendError> {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(.emptyName) }
        guard !isOwn(number, own: own) else { return .failure(.ownNumber) }
        guard let normalized = PhoneNumber.normalize(number) else { return .failure(.notANumber) }
        let taken = existing.contains { (PhoneNumber.normalize($0.number) ?? $0.number) == normalized }
        guard !taken else { return .failure(.duplicate) }
        return .success(Friend(name: name, number: normalized))
    }

    /// True when `handle` (a phone number in any formatting, or an email) is one of `own`.
    ///
    /// Numbers are compared in E.164; anything else is compared as text,
    /// ignoring case and surrounding whitespace. The "E:" and "P:" prefixes
    /// Messages puts on account names are ignored on both sides.
    public static func isOwn(_ handle: String, own: Set<String>) -> Bool {
        let handle = bare(handle)
        guard !handle.isEmpty else { return false }
        if let number = PhoneNumber.normalize(handle) {
            return own.contains { PhoneNumber.normalize(bare($0)) == number }
        }
        let lowered = handle.lowercased()
        return own.contains { bare($0).lowercased() == lowered }
    }

    /// The handle without surrounding whitespace or a Messages account prefix.
    static func bare(_ handle: String) -> String {
        let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["E:", "P:", "e:", "p:"] where trimmed.hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }
}

/// A text sent to a friend asking them to vouch for an unlock. It is only good
/// for `lifetime`: a YES that comes long after the question was asked is no
/// longer about the moment the person said they were together.
public struct FriendRequest: Codable, Equatable, Sendable {
    public static let lifetime: TimeInterval = 15 * 60

    public var id: String
    public var friendID: String
    public var friendName: String
    /// E.164.
    public var friendNumber: String
    /// The category's raw value, e.g. "entertainment".
    public var category: String
    public var minutes: Int
    public var sentAt: Date

    public init(id: String = UUID().uuidString, friend: Friend, category: String, minutes: Int, sentAt: Date) {
        self.id = id
        self.friendID = friend.id
        self.friendName = friend.name
        self.friendNumber = friend.number
        self.category = category
        self.minutes = minutes
        self.sentAt = sentAt
    }

    /// True once `lifetime` has passed, counting the exact moment it runs out.
    public func isExpired(now: Date) -> Bool {
        now.timeIntervalSince(sentAt) >= Self.lifetime
    }

    /// "Hudson wants Entertainment unlocked for 2 hours and says he's with you. Reply YES if that's true."
    public static func messageText(person: String, categoryTitle: String, minutes: Int) -> String {
        "\(person) wants \(categoryTitle) unlocked for \(DurationText.spoken(minutes: minutes)) and says he's with you. Reply YES if that's true."
    }
}

/// Durations the way a person would say them in a text.
public enum DurationText {
    /// 15 -> "15 minutes", 60 -> "1 hour", 90 -> "1 hour 30 minutes", 180 -> "3 hours", 1 -> "1 minute".
    /// Negative durations read as "0 minutes".
    public static func spoken(minutes: Int) -> String {
        let minutes = max(0, minutes)
        let hours = minutes / 60
        let rest = minutes % 60
        let hourPart = "\(hours) \(hours == 1 ? "hour" : "hours")"
        let minutePart = "\(rest) \(rest == 1 ? "minute" : "minutes")"
        if hours == 0 { return minutePart }
        return rest == 0 ? hourPart : "\(hourPart) \(minutePart)"
    }
}

/// Reading a friend's answer.
public enum Reply {
    /// True only for "yes", ignoring case, whitespace, punctuation and emoji:
    /// "Yes", " YES! ", "yes.", "Yes 👍". Not "yes please", "yesterday", "y",
    /// "no" or "yes no". Anything more than a bare yes might be a qualified
    /// one ("yes but not for 2 hours"), and that is for the person to read,
    /// not for the app to count as approval.
    public static func isYes(_ text: String) -> Bool {
        text.lowercased().filter { $0.isLetter || $0.isNumber } == "yes"
    }
}
