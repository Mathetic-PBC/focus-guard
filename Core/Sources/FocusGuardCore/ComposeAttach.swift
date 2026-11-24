import Foundation

/// Getting what an address can't carry into a compose page: a post's images
/// into X's box, an email's attachments into Gmail's message. The address
/// that opens the page takes text and nothing else, so the rest goes by the
/// clipboard: it is copied, and once the box is on screen the browser is told
/// to paste, exactly as ⌘V would. Only Chrome and its relatives take that
/// instruction from another app. Nothing here presses Post or Send.
///
/// It is done in two scripts with the app in between, so the app can check
/// that the clipboard still holds what it put there before anything is pasted.
public enum ComposeAttach {
    /// A compose page, and how to find its way around it.
    public struct Site: Equatable, Sendable {
        public let name: String
        /// The element the caret belongs in, as a JavaScript expression.
        /// Single quotes only: it sits inside an AppleScript string.
        let box: String
        /// How much has been added so far, as a JavaScript expression.
        let count: String
        /// An AppleScript test on `u`, the address of the tab in front, for
        /// when the site has rewritten the address it was opened with.
        let rewritten: String
        /// How many quarter seconds the address is looked for as it was
        /// opened before the tab in front is taken instead.
        let patience: Int
        /// How many quarter seconds to wait for the box once the page loaded.
        let boxWait: Int
        /// Seconds given to a page that can't be looked at to finish drawing
        /// itself before the paste.
        let settle: Double
        /// Whether `count` has been seen to be right on the real site. Where
        /// it hasn't, a count that doesn't move says nothing either way, and
        /// only a count that does move is believed.
        public let countTrusted: Bool

        /// X's post box and its row of attached images, found by the names X
        /// gives them. If X renames them the paste still goes ahead, unchecked.
        public static let x = Site(
            name: "X",
            box: "document.querySelector('[data-testid=tweetTextarea_0]')",
            count: "document.querySelectorAll('[data-testid=attachments] img,[data-testid=attachments] video').length",
            rewritten: #"u starts with "https://x.com/intent/" or u starts with "https://x.com/compose/post" or u starts with "https://twitter.com/intent/""#,
            patience: 12, boxWait: 40, settle: 1.5, countTrusted: true)

        private static let gmailBox =
            "document.querySelector('div[g_editable=true][contenteditable=true],div[role=textbox][contenteditable=true][aria-multiline=true]')"
        private static let gmailPage =
            #"u starts with "https://mail.google.com/mail/" and (u contains "view=cm" or u contains "tf=cm" or u contains "compose")"#

        /// Gmail's message box. A pasted file shows up either as an
        /// attachment below the message or, for an image, inside it. Gmail
        /// always moves the address to the signed-in account, so the tab in
        /// front is taken sooner.
        public static let gmail = Site(
            name: "Gmail",
            box: gmailBox,
            count: "(function () { var b = \(gmailBox); return document.querySelectorAll('input[name=attach]').length + (b ? b.querySelectorAll('img').length : 0) })()",
            rewritten: gmailPage, patience: 6, boxWait: 80, settle: 4, countTrusted: false)

        /// The same box, counted in characters, for a message too long to
        /// ride in the address.
        public static let gmailText = Site(
            name: "Gmail",
            box: gmailBox,
            count: "(function () { var b = \(gmailBox); return b ? b.innerText.length : 0 })()",
            rewritten: gmailPage, patience: 6, boxWait: 80, settle: 4, countTrusted: false)
    }

    /// The compose tab, once it has loaded.
    public struct Target: Equatable {
        public let window: Int
        public let tab: Int
        /// Whether the browser lets a script look at the page. Chrome has a
        /// setting for it, off unless the person turned it on. Without it the
        /// paste still happens; it just can't be checked.
        public let canLook: Bool
        /// Whether the box was seen on the page.
        public let boxFound: Bool
        /// What was already in the box before anything was pasted.
        public let alreadyAttached: Int

        public init(window: Int, tab: Int, canLook: Bool, boxFound: Bool, alreadyAttached: Int) {
            self.window = window
            self.tab = tab
            self.canLook = canLook
            self.boxFound = boxFound
            self.alreadyAttached = alreadyAttached
        }
    }

    public enum Outcome: Equatable {
        /// The page was looked at afterwards and shows this much more.
        case attached(Int)
        /// Paste was sent and the page couldn't be looked at.
        case pasted
    }

    /// Finds the tab showing `address`, waits for it to load and for the post
    /// box to appear, and reports "window, tab, js or nojs, box, count"
    /// separated by tabs, or nothing if no such tab turned up.
    public static func locateScript(bundleID: String, address: String, site: Site = .x) -> String {
        """
        set sep to character id 9
        set wid to 0
        set tid to 0
        with timeout of 90 seconds
          tell application id "\(quoted(bundleID))"
            set t to missing value
            repeat with i from 1 to 60
              repeat with w in windows
                try
                  set t to (first tab of w whose URL is "\(quoted(address))")
                  set wid to id of w
                  exit repeat
                end try
              end repeat
              -- The site may have rewritten the address. After a moment, the
              -- tab in front counts if it is the site's compose page.
              if t is missing value and i > \(site.patience) then
                try
                  set c to active tab of front window
                  set u to URL of c
                  if \(site.rewritten) then
                    set t to c
                    set wid to id of front window
                  end if
                end try
              end if
              if t is not missing value then exit repeat
              delay 0.25
            end repeat
            if t is missing value then return ""
            set tid to id of t
            repeat 80 times
              if (loading of t) is false then exit repeat
              delay 0.25
            end repeat
            set how to "js"
            set seen to "0 0"
            try
              repeat \(site.boxWait) times
                set seen to execute t javascript "(\(site.box) ? '1' : '0') + ' ' + \(site.count)"
                if seen starts with "1" then exit repeat
                delay 0.25
              end repeat
            on error
              -- Not allowed to look. Give the page a moment to put the caret
              -- in the box, which it does by itself once it has loaded.
              set how to "nojs"
              delay \(site.settle)
            end try
            return (wid as text) & sep & (tid as text) & sep & how & sep & (word 1 of seen) & sep & (word 2 of seen)
          end tell
        end timeout
        """
    }

    public static func parseLocate(_ output: String) -> Target? {
        let fields = output.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\t")
        guard fields.count == 5, let window = Int(fields[0]), let tab = Int(fields[1]),
              fields[2] == "js" || fields[2] == "nojs", let already = Int(fields[4])
        else { return nil }
        return Target(window: window, tab: tab, canLook: fields[2] == "js", boxFound: fields[3] == "1", alreadyAttached: already)
    }

    /// Puts the caret in the box, pastes, and where the page can be looked
    /// at, waits for `expecting` more to show and reports how much is there.
    /// Reports "pasted" where it can't look.
    public static func pasteScript(bundleID: String, target: Target, expecting: Int, site: Site = .x) -> String {
        let tab = "(first tab of (first window whose id is \(target.window)) whose id is \(target.tab))"
        guard target.canLook else {
            return """
                with timeout of 20 seconds
                  tell application id "\(quoted(bundleID))"
                    paste selection \(tab)
                  end tell
                end timeout
                return "pasted"
                """
        }
        let wanted = target.alreadyAttached + expecting
        return """
            with timeout of 40 seconds
              tell application id "\(quoted(bundleID))"
                set t to \(tab)
                execute t javascript "(function () { var e = \(site.box); if (e && document.activeElement !== e) e.focus(); return 'ok' })()"
                delay 0.2
                paste selection t
                set seen to "\(target.alreadyAttached)"
                repeat 40 times
                  delay 0.25
                  set seen to execute t javascript "String(\(site.count))"
                  if (seen as integer) >= \(wanted) then exit repeat
                end repeat
                return seen
              end tell
            end timeout
            """
    }

    public static func parsePaste(_ output: String, target: Target) -> Outcome {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target.canLook, target.boxFound, let seen = Int(text) else { return .pasted }
        return .attached(max(0, seen - target.alreadyAttached))
    }

    private static func quoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
