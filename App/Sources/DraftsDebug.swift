#if DEBUG
import AppKit
import FocusGuardCore

/// Drives the composer the way a person would, for a scripted run that can't
/// type or click. Each command goes through the same entry point a real key
/// or paste does. Compiled out of release builds.
@MainActor
enum DraftsDebug {
    static func run(_ command: String) {
        let composer = ComposerModel.shared
        let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "compose-type":
            guard let textView = composer.textView else { return Log.write("debug: no text view") }
            textView.insertText(argument, replacementRange: textView.selectedRange())
        case "compose-caret":
            guard let textView = composer.textView, let location = Int(argument) else { return }
            textView.setSelectedRange(NSRange(location: location, length: 0))
        case "compose-key":
            guard let textView = composer.textView else { return }
            let selectors: [String: Selector] = [
                "down": #selector(NSResponder.moveDown(_:)), "up": #selector(NSResponder.moveUp(_:)),
                "return": #selector(NSResponder.insertNewline(_:)), "tab": #selector(NSResponder.insertTab(_:)),
                "esc": #selector(NSResponder.cancelOperation(_:)),
            ]
            if let selector = selectors[argument] { textView.doCommand(by: selector) }
        case "compose-image":
            composer.add(files: [URL(fileURLWithPath: argument)], data: nil)
        case "compose-clipboard":
            // An image copied as data, as a screenshot is, on a pasteboard of
            // its own so the real clipboard is left alone.
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.mathetic.FocusGuard.test"))
            pasteboard.clearContents()
            if let data = try? Data(contentsOf: URL(fileURLWithPath: argument)) { pasteboard.setData(data, forType: .png) }
            let found = DraftMedia.images(on: pasteboard)
            composer.add(files: found.files, data: found.data)
        case "compose-save":
            composer.save()
        case "compose-edit-first":
            if let draft = DraftsModel.shared.book.drafts.first { composer.load(draft) }
        case "compose-copy-first":
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.mathetic.FocusGuard.test"))
            if let draft = DraftsModel.shared.book.drafts.first {
                DraftMedia.copy(draft.images, to: pasteboard)
                let back = DraftMedia.images(on: pasteboard)
                Log.write("debug: copied \(draft.images.count) image(s), a paste would receive \(back.files.count) file(s)")
            }
        case "compose-state":
            Log.write("debug: text=\(composer.text.debugDescription) images=\(composer.images.count) offered=\(composer.suggestions.map(\.handle)) selected=\(composer.selected) unmatched=\(composer.unmatched ?? "-")")
        case "people-import":
            DraftsModel.shared.importPeople()
        case "mail-set":
            // "mail-set:subject=Hello"
            let pair = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard pair.count == 2 else { return }
            let mail = MailComposerModel.shared
            let value = pair[1].replacingOccurrences(of: "\\n", with: "\n")
            switch pair[0] {
            case "to": mail.to = value
            case "cc": mail.cc = value; mail.showMore = true
            case "bcc": mail.bcc = value; mail.showMore = true
            case "from": mail.account = value; mail.showMore = true
            case "subject": mail.subject = value
            case "body": mail.body = value
            default: Log.write("debug: unknown field \(pair[0])")
            }
        case "mail-typing":
            // Stands in for the caret being in a field, which a window that
            // was never made key can't have.
            let fields: [String: MailComposerModel.Field] = ["to": .to, "cc": .cc, "bcc": .bcc]
            MailComposerModel.shared.debugFocus = fields[argument]
        case "mail-accept":
            let mail = MailComposerModel.shared
            guard let field = mail.debugFocus, let person = mail.suggestions(for: field).first else {
                return Log.write("debug: nobody offered")
            }
            mail.accept(person, in: field)
        case "mail-attach":
            MailComposerModel.shared.add(files: [URL(fileURLWithPath: argument)])
        case "mail-save":
            MailComposerModel.shared.save()
        case "mail-edit-first":
            if let message = DraftsModel.shared.book.mail.first { MailComposerModel.shared.load(message) }
        case "mail-delete-first":
            if let message = DraftsModel.shared.book.mail.first { DraftsModel.shared.deleteMail(message.id) }
        case "mail-undo":
            DraftsModel.shared.undoDeleteMail()
        case "mail-address-first":
            // What Open in Gmail would open, without opening it.
            if let message = DraftsModel.shared.book.mail.first, let handover = MailText.handover(for: message) {
                Log.write("debug: address \(handover.url.absoluteString) left-out=\(handover.bodyLeftOut)")
            }
        case "mail-show":
            // "mail-show:text=pasted,files=attached" draws the first draft as
            // it looks after being opened in Gmail with that outcome.
            DraftsModel.shared.debugShow(argument)
        case "mail-state":
            let mail = MailComposerModel.shared
            let offered = mail.debugFocus.map { mail.suggestions(for: $0).map(\.address) } ?? []
            Log.write("debug: to=\(mail.to.debugDescription) cc=\(mail.cc.debugDescription) subject=\(mail.subject.debugDescription) body=\(mail.body.count) attachments=\(mail.attachments.map(DraftMedia.displayName)) offered=\(offered) notice=\(mail.notice ?? "-") saved=\(DraftsModel.shared.book.mail.count) known=\(DraftsModel.shared.book.correspondents.count)")
        default:
            Log.write("debug: unknown \(command)")
        }
    }
}
#endif
