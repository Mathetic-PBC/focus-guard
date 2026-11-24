import AppKit
import FocusGuardCore
import SwiftUI
import UniformTypeIdentifiers

/// Emails written while Gmail is blocked. Like posts for X they are a file on
/// this Mac and are never sent from here: "Open in Gmail" opens Gmail's own
/// compose page with the message filled in, where Gmail keeps it as a draft
/// of its own and nothing goes out until Send is pressed there.

/// A line shown under a draft that has been handed over.
struct DraftNote: Equatable {
    let text: String
    let symbol: String
}

extension DraftsModel {
    func saveMail(_ message: MailDraft) -> Bool {
        guard book.saveMail(message, now: Date()) != nil else { return false }
        mailNotes[message.id] = nil
        mailProgress[message.id] = nil
        persist()
        return true
    }

    func deleteMail(_ id: String) {
        lastDeletedMail = book.removeMail(id)
        mailNotes[id] = nil
        mailProgress[id] = nil
        persist()
    }

    func undoDeleteMail() {
        guard let message = lastDeletedMail else { return }
        book.restoreMail(message)
        lastDeletedMail = nil
        persist()
    }

    func keepMail(_ id: String) {
        book.markMailOpened(id, now: nil)
        mailNotes[id] = nil
        mailProgress[id] = nil
        persist()
    }

    /// Opens Gmail's compose page with the message filled in. The address
    /// carries the recipients, the subject and, when it is short enough, the
    /// text. Attachments, and text too long for the address, go by the
    /// clipboard: they are pasted into the message once it is on screen, or
    /// left on the clipboard where the browser can't be told to paste.
    func openMail(_ message: MailDraft) {
        guard let handover = MailText.handover(for: message) else { return }
        let files = message.attachments
        let id = message.id
        if handover.bodyLeftOut {
            DraftMedia.copy(text: message.body, to: .general)
        } else if !files.isEmpty {
            DraftMedia.copy(files, to: .general)
        }
        let clipboard = NSPasteboard.general.changeCount
        NSWorkspace.shared.open(handover.url)
        book.markMailOpened(id, now: Date())
        persist()
        Log.write("drafts: opened Gmail's compose page for a message with \(files.count) attachment(s); the address is \(handover.url.absoluteString.count) characters\(handover.bodyLeftOut ? ", text left out" : "")")

        mailProgress[id] = (nil, nil)
        if handover.bodyLeftOut {
            // Half the text showing is enough to say it arrived: Gmail's box
            // doesn't count characters quite as they were typed.
            let expected = max(1, message.body.count / 2)
            attacher.attach(count: expected, to: handover.url, clipboard: clipboard, site: .gmailText) { [weak self] state in
                guard let self else { return }
                self.setProgress(id, text: state, attachments: files.count)
                switch state {
                case .working, .manual:
                    // Left on the clipboard, the text has to stay there, so
                    // the attachments wait for their button.
                    break
                case .attached, .partial, .pasted:
                    self.pasteAttachments(files, of: id, into: handover.url)
                }
            }
        } else {
            pasteAttachments(files, of: id, into: handover.url, alreadyCopied: clipboard)
        }
    }

    private func pasteAttachments(_ files: [String], of id: String, into address: URL, alreadyCopied: Int? = nil) {
        guard !files.isEmpty else { return }
        var clipboard = alreadyCopied
        if clipboard == nil, DraftMedia.copy(files, to: .general) { clipboard = NSPasteboard.general.changeCount }
        guard let clipboard else { return }
        attacher.attach(count: files.count, to: address, clipboard: clipboard, site: .gmail) { [weak self] state in
            self?.setProgress(id, files: state, attachments: files.count)
        }
    }

    /// For pasting by hand.
    func copyAttachments(of message: MailDraft) {
        guard DraftMedia.copy(message.attachments, to: .general) else { return }
        mailProgress[message.id] = (nil, .manual)
        rewriteNotes(message.id, attachments: message.attachments.count)
    }

    func copyText(of message: MailDraft) {
        DraftMedia.copy(text: message.body, to: .general)
        mailNotes[message.id] = [DraftNote(
            text: "The text is on the clipboard. Click in the message in Gmail and press ⌘V.", symbol: "doc.on.clipboard")]
        mailProgress[message.id] = nil
    }

    private func setProgress(
        _ id: String, text: ComposeAttacher.State? = nil, files: ComposeAttacher.State? = nil, attachments: Int
    ) {
        var progress = mailProgress[id] ?? (nil, nil)
        if let text { progress.text = text }
        if let files { progress.files = files }
        mailProgress[id] = progress
        rewriteNotes(id, attachments: attachments)
    }

    fileprivate func rewriteNotes(_ id: String, attachments count: Int) {
        guard let progress = mailProgress[id] else { return mailNotes[id] = nil }
        var notes: [DraftNote] = []
        let one = count == 1
        let it = one ? "the attachment" : "the \(count) attachments"
        let button = one ? "Copy Attachment" : "Copy Attachments"

        switch progress.text {
        case .working:
            notes.append(DraftNote(text: "The message is too long to ride in the address. Adding its text in Gmail…", symbol: "arrow.up.doc"))
        case .attached, .partial:
            notes.append(DraftNote(text: "The message was too long to ride in the address, so its text was pasted into Gmail.", symbol: "checkmark.circle"))
        case .pasted:
            notes.append(DraftNote(
                text: "The message was too long to ride in the address, so its text was pasted into Gmail. If it isn't there, press Copy Text, click in the message and press ⌘V.",
                symbol: "doc.on.clipboard"))
        case .manual:
            notes.append(DraftNote(
                text: "The message was too long to ride in the address. Its text is on the clipboard: click in the message in Gmail and press ⌘V."
                    + (count > 0 ? " Then press \(button) and paste again." : ""),
                symbol: "doc.on.clipboard"))
        case nil:
            break
        }

        switch progress.files {
        case .working:
            notes.append(DraftNote(text: "Adding \(it) to the message in Gmail…", symbol: "arrow.up.doc"))
        case .attached:
            notes.append(DraftNote(
                text: one ? "The attachment was added to the message in Gmail." : "All \(count) attachments were added to the message in Gmail.",
                symbol: "checkmark.circle"))
        case .partial(let added):
            notes.append(DraftNote(text: "Gmail took \(added) of the \(count) attachments. Add the rest in Gmail.", symbol: "exclamationmark.triangle"))
        case .pasted:
            notes.append(DraftNote(
                text: "\(one ? "The attachment was" : "The \(count) attachments were") pasted into the message in Gmail. If \(one ? "it isn't" : "they aren't") there, press \(button), click in the message and press ⌘V.",
                symbol: "doc.on.clipboard"))
        case .manual:
            notes.append(DraftNote(
                text: "\(one ? "The attachment is" : "The \(count) attachments are") on the clipboard. Click in the message in Gmail and press ⌘V.",
                symbol: "doc.on.clipboard"))
        case nil:
            break
        }
        mailNotes[id] = notes.isEmpty ? nil : notes
    }
}

#if DEBUG
extension DraftsModel {
    /// Draws the newest email as it looks after being opened in Gmail, with
    /// the outcomes named in "text=…,files=…", for a scripted look at the
    /// wording. Nothing is opened.
    func debugShow(_ outcomes: String) {
        guard let message = book.mail.first else { return }
        func state(_ word: String?) -> ComposeAttacher.State? {
            switch word {
            case "working": return .working
            case "attached": return .attached
            case "partial": return .partial(1)
            case "pasted": return .pasted
            case "manual": return .manual
            default: return nil
            }
        }
        var wanted: [String: String] = [:]
        for pair in outcomes.split(separator: ",") {
            let sides = pair.split(separator: "=").map(String.init)
            if sides.count == 2 { wanted[sides[0]] = sides[1] }
        }
        book.markMailOpened(message.id, now: Date())
        mailProgress[message.id] = (state(wanted["text"]), state(wanted["files"]))
        rewriteNotes(message.id, attachments: message.attachments.count)
    }
}
#endif

/// The email being written right now.
@MainActor
final class MailComposerModel: ObservableObject {
    static let shared = MailComposerModel()

    enum Field: Hashable {
        case to, cc, bcc, account, subject, body
    }

    @Published var to = ""
    @Published var cc = ""
    @Published var bcc = ""
    @Published var subject = ""
    @Published var body = ""
    /// The Gmail address to write from. Empty means Gmail's own choice.
    @Published var account = ""
    /// Whether the Cc, Bcc and From rows are showing.
    @Published var showMore = false
    @Published private(set) var attachments: [String] = []
    /// The draft being changed, when the form holds one that was saved before.
    @Published private(set) var editing: MailDraft?
    @Published var notice: String?
    /// Which of the people offered is highlighted.
    @Published var selected = 0
    /// Fields whose list of people is put away, with what each held then.
    /// The list comes back when the field's text changes.
    private var dismissed: [Field: String] = [:]
    #if DEBUG
    /// The field a scripted run is treated as typing in.
    @Published var debugFocus: Field?
    #endif

    private init() {
        account = DraftsModel.shared.book.mailAccount ?? ""
        showMore = !account.isEmpty
    }

    var isEmpty: Bool {
        [to, cc, bcc, subject, body].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            && attachments.isEmpty
    }

    func text(of field: Field) -> String {
        switch field {
        case .to: return to
        case .cc: return cc
        case .bcc: return bcc
        case .account: return account
        case .subject: return subject
        case .body: return body
        }
    }

    private func set(_ text: String, of field: Field) {
        switch field {
        case .to: to = text
        case .cc: cc = text
        case .bcc: bcc = text
        case .account: account = text
        case .subject: subject = text
        case .body: body = text
        }
    }

    // MARK: Recipients

    /// People to offer for the recipient being typed in `field`. Nobody is
    /// offered who is already on the message.
    func suggestions(for field: Field) -> [Correspondent] {
        guard field == .to || field == .cc || field == .bcc else { return [] }
        let text = text(of: field)
        if dismissed[field] == text { return [] }
        let partial = MailText.entryBeingTyped(in: text)
        guard !partial.isEmpty else { return [] }
        let onMessage = MailText.entries(in: to) + MailText.entries(in: cc) + MailText.entries(in: bcc)
        // What is being typed isn't on the message yet. Once it is a whole
        // address there is nothing left to offer for it.
        let others = onMessage.filter { $0 != partial }
        let whole = MailText.address(of: partial)?.lowercased()
        return DraftsModel.shared.book.correspondents(matching: partial, excluding: others)
            .filter { $0.id != whole }
    }

    func move(_ delta: Int, among count: Int) {
        guard count > 0 else { return }
        selected = (selected + delta + count) % count
    }

    func accept(_ person: Correspondent, in field: Field) {
        set(MailText.completing(text(of: field), with: person.entry), of: field)
        selected = 0
    }

    func dismiss(_ field: Field) {
        objectWillChange.send()
        dismissed[field] = text(of: field)
    }

    /// Entries in a field that aren't addresses, leaving out the one still
    /// being typed.
    func unreadable(in field: Field, typing: Bool) -> [String] {
        let text = text(of: field)
        var found = MailText.unreadable(in: text)
        if typing, let last = found.last, last == MailText.entryBeingTyped(in: text) { found.removeLast() }
        return found
    }

    // MARK: Attachments

    func add(files: [URL]) {
        var refused = 0
        for file in files {
            if let name = DraftMedia.storeAttachment(fileAt: file) {
                attachments.append(name)
            } else {
                refused += 1
            }
        }
        let bytes = attachments.reduce(0) { $0 + DraftMedia.size(of: $1) }
        if refused > 0 {
            notice = refused == 1
                ? "One item couldn't be attached. A folder has to be compressed first."
                : "\(refused) items couldn't be attached. A folder has to be compressed first."
        } else if bytes > MailDraft.attachmentBytes {
            let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            notice = "The attachments come to \(size). Gmail takes 25 MB in a message and offers Drive for more."
        } else {
            notice = nil
        }
    }

    func remove(attachment name: String) {
        attachments.removeAll { $0 == name }
        notice = nil
    }

    // MARK: Saving

    func load(_ message: MailDraft) {
        editing = message
        to = message.to.joined(separator: ", ")
        cc = message.cc.joined(separator: ", ")
        bcc = message.bcc.joined(separator: ", ")
        subject = message.subject
        body = message.body
        account = message.account ?? ""
        attachments = message.attachments
        showMore = !message.cc.isEmpty || !message.bcc.isEmpty || message.account != nil
        notice = nil
        selected = 0
        // People already on a saved message aren't offered again until the
        // field is typed in.
        dismissed = [.to: to, .cc: cc, .bcc: bcc]
    }

    func reset() {
        editing = nil
        to = ""
        cc = ""
        bcc = ""
        subject = ""
        body = ""
        account = DraftsModel.shared.book.mailAccount ?? ""
        attachments = []
        showMore = !account.isEmpty
        notice = nil
        selected = 0
        dismissed = [:]
    }

    func save() {
        let message = MailDraft(
            id: editing?.id ?? UUID().uuidString,
            to: MailText.entries(in: to), cc: MailText.entries(in: cc), bcc: MailText.entries(in: bcc),
            subject: subject, body: body, attachments: attachments,
            account: account, createdAt: editing?.createdAt ?? Date())
        guard DraftsModel.shared.saveMail(message) else { return }
        reset()
    }
}

struct MailDraftsView: View {
    @EnvironmentObject private var session: SessionController
    @ObservedObject private var model = DraftsModel.shared
    @ObservedObject private var composer = MailComposerModel.shared
    @FocusState private var focus: MailComposerModel.Field?

    private var blocked: Bool { session.isGmailBlocked }
    private var reviewFirst: Bool { model.reviewing && !blocked && model.mailCount > 0 && composer.editing == nil }

    var body: some View {
        VStack(spacing: 0) {
            banner
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Coming back to send, the drafts lead. Otherwise the
                    // window is for writing, and the form does.
                    if !reviewFirst { composerSection }
                    if let deleted = model.lastDeletedMail {
                        HStack {
                            Text("Deleted “\(MailDraftRow.title(of: deleted))”")
                                .lineLimit(1)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Undo") { model.undoDeleteMail() }
                        }
                        .font(.callout)
                    }
                    list
                    if reviewFirst { composerSection }
                }
                .padding(20)
            }
        }
        .onAppear {
            if !model.reviewing { focus = composer.to.isEmpty ? .to : .body }
        }
    }

    // MARK: Banner

    private var banner: some View {
        HStack(spacing: 10) {
            Image(systemName: blocked ? "lock.fill" : "envelope.fill")
                .foregroundStyle(blocked ? Color.secondary : Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(bannerTitle).font(.headline)
                Text(bannerDetail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var bannerTitle: String {
        if blocked { return "Gmail is blocked while \(session.activeProfile?.name ?? "your Focus") is on" }
        if model.reviewing, model.mailCount > 0 {
            return model.mailCount == 1 ? "Gmail is unblocked. You have 1 email draft" : "Gmail is unblocked. You have \(model.mailCount) email drafts"
        }
        return "Gmail is not blocked"
    }

    private var bannerDetail: String {
        if blocked { return "Write here. Emails are saved on this Mac and can be opened in Gmail when the session ends." }
        if model.mailCount == 0 { return "Emails you write here stay on this Mac until you open them in Gmail." }
        return "Open in Gmail fills in a new message there. Nothing is sent until you press Send in Gmail."
    }

    // MARK: Composer

    private var composerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                RecipientRow(label: "To", field: .to, text: $composer.to, composer: composer, focus: $focus) {
                    if !composer.showMore {
                        Button("Cc, Bcc, From") { composer.showMore = true }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
                Divider()
                if composer.showMore {
                    RecipientRow(label: "Cc", field: .cc, text: $composer.cc, composer: composer, focus: $focus) { EmptyView() }
                    Divider()
                    RecipientRow(label: "Bcc", field: .bcc, text: $composer.bcc, composer: composer, focus: $focus) { EmptyView() }
                    Divider()
                    row("From") {
                        TextField("", text: $composer.account, prompt: Text("The Gmail account your browser opens first"))
                            .textFieldStyle(.plain)
                            .focused($focus, equals: .account)
                            .onSubmit { focus = .subject }
                            .accessibilityLabel("From")
                    }
                    Divider()
                }
                row("Subject") {
                    TextField("", text: $composer.subject)
                        .textFieldStyle(.plain)
                        .focused($focus, equals: .subject)
                        .onSubmit { focus = .body }
                        .accessibilityLabel("Subject")
                }
                Divider()
                TextEditor(text: $composer.body)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .focused($focus, equals: .body)
                    .frame(minHeight: 150, maxHeight: 320)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 8)
                    .overlay(alignment: .topLeading) {
                        if composer.body.isEmpty {
                            Text("Write your message.")
                                .font(.system(size: 14))
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 12)
                                .padding(.top, 8)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel("Message")
                if !composer.attachments.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(composer.attachments, id: \.self) { name in
                            AttachmentChip(name: name) { composer.remove(attachment: name) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .onDrop(of: [.fileURL], isTargeted: nil, perform: drop)

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Button(action: chooseFiles) {
                    Label("Attach…", systemImage: "paperclip")
                }
                .help("Attach files. You can also drop them onto the message.")
                Spacer()
                if composer.editing != nil {
                    Button("Cancel") { composer.reset() }
                }
                Button(composer.editing == nil ? "Save Draft" : "Save Changes") { composer.save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(composer.isEmpty)
            }
            .font(.callout)

            VStack(alignment: .leading, spacing: 3) {
                if let notice = composer.notice {
                    Text(notice).foregroundStyle(.primary)
                }
                if tooLong {
                    Text("This message is too long to ride in the address that opens Gmail. Its text will be pasted into Gmail instead.")
                }
                if !composer.account.trimmingCharacters(in: .whitespaces).isEmpty,
                   MailText.address(of: composer.account) == nil {
                    Text("From takes the Gmail address of an account your browser is signed in to.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// Whether the text being written would be left out of the address.
    private var tooLong: Bool {
        guard composer.body.count > 1500 else { return false }
        let message = MailDraft(
            to: MailText.entries(in: composer.to), cc: MailText.entries(in: composer.cc),
            bcc: MailText.entries(in: composer.bcc), subject: composer.subject, body: composer.body,
            account: composer.account.isEmpty ? nil : composer.account, createdAt: Date())
        return MailText.handover(for: message)?.bodyLeftOut ?? false
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
            content()
        }
        .font(.system(size: 14))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        composer.add(files: panel.urls)
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in composer.add(files: [url]) }
            }
        }
        return accepted
    }

    // MARK: List

    @ViewBuilder
    private var list: some View {
        if model.book.mail.isEmpty {
            Text("No email drafts yet.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 24)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(model.mailCount == 1 ? "1 email draft" : "\(model.mailCount) email drafts")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(model.book.mail) { message in
                    MailDraftRow(message: message, blocked: blocked, isBeingEdited: composer.editing?.id == message.id) {
                        composer.load(message)
                        focus = .body
                    }
                }
            }
        }
    }
}

/// One line of the form for people: the field, the list of people offered
/// while one is typed, and a word about anything that isn't an address.
private struct RecipientRow<Trailing: View>: View {
    let label: String
    let field: MailComposerModel.Field
    @Binding var text: String
    @ObservedObject var composer: MailComposerModel
    var focus: FocusState<MailComposerModel.Field?>.Binding
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        #if DEBUG
        let focused = focus.wrappedValue == field || composer.debugFocus == field
        #else
        let focused = focus.wrappedValue == field
        #endif
        let offered = focused ? composer.suggestions(for: field) : []
        let unreadable = composer.unreadable(in: field, typing: focused)

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label)
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .focused(focus, equals: field)
                    .accessibilityLabel(label)
                    .onSubmit {
                        if let person = offered[safe: composer.selected] {
                            composer.accept(person, in: field)
                        } else {
                            focus.wrappedValue = .subject
                        }
                    }
                    .onKeyPress(.downArrow) {
                        guard !offered.isEmpty else { return .ignored }
                        composer.move(1, among: offered.count)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard !offered.isEmpty else { return .ignored }
                        composer.move(-1, among: offered.count)
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        guard let person = offered[safe: composer.selected] else { return .ignored }
                        composer.accept(person, in: field)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        guard !offered.isEmpty else { return .ignored }
                        composer.dismiss(field)
                        return .handled
                    }
                    .onChange(of: text) { composer.selected = 0 }
                trailing()
            }
            .font(.system(size: 14))

            if !offered.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(offered.enumerated()), id: \.element.id) { index, person in
                        Button {
                            composer.accept(person, in: field)
                            focus.wrappedValue = field
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 0) {
                                    if let name = person.name {
                                        Text(name).fontWeight(.medium).lineLimit(1)
                                    }
                                    Text(person.address)
                                        .foregroundStyle(person.name == nil ? .primary : .secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if index == composer.selected {
                                    Text("return")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(index == composer.selected ? Color.accentColor.opacity(0.16) : .clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add \(person.name ?? person.address)")
                    }
                }
                .font(.callout)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .padding(.leading, 60)
            }
            if !unreadable.isEmpty {
                Text(unreadable.count == 1
                    ? "“\(unreadable[0])” isn't an email address."
                    : "\(unreadable.map { "“\($0)”" }.formatted(.list(type: .and))) aren't email addresses.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.leading, 60)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// An attached file: its name and size, with a button to take it off where
/// there is something to take it off of.
private struct AttachmentChip: View {
    let name: String
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "paperclip").foregroundStyle(.secondary)
            Text(DraftMedia.displayName(of: name)).lineLimit(1).truncationMode(.middle)
            Text(ByteCountFormatter.string(fromByteCount: Int64(DraftMedia.size(of: name)), countStyle: .file))
                .foregroundStyle(.secondary)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(DraftMedia.displayName(of: name))")
            }
        }
        .font(.callout)
    }
}

private struct MailDraftRow: View {
    @ObservedObject private var model = DraftsModel.shared
    let message: MailDraft
    let blocked: Bool
    let isBeingEdited: Bool
    let onEdit: () -> Void

    /// What a message is called in a line of its own: its subject, failing
    /// that who it is to, failing that how it starts.
    static func title(of message: MailDraft) -> String {
        if !message.subject.isEmpty { return message.subject }
        if let first = message.recipients.first { return "to \(MailText.name(of: first) ?? first)" }
        return String(message.body.prefix(40))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                people("To", message.to, placeholder: "No recipient yet")
                if !message.cc.isEmpty { people("Cc", message.cc) }
                if !message.bcc.isEmpty { people("Bcc", message.bcc) }
                if let account = message.account { people("From", [account]) }
            }
            Text(message.subject.isEmpty ? "(no subject)" : message.subject)
                .fontWeight(.semibold)
                .foregroundStyle(message.subject.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !message.body.isEmpty {
                Text(message.body)
                    .lineLimit(6)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !message.attachments.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(message.attachments, id: \.self) { AttachmentChip(name: $0) }
                }
            }
            if message.openedAt != nil, let notes = model.mailNotes[message.id] {
                ForEach(notes, id: \.text) { note in
                    Label(note.text, systemImage: note.symbol)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if message.openedAt != nil {
                    if !message.body.isEmpty {
                        Button("Copy Text") { model.copyText(of: message) }
                    }
                    if !message.attachments.isEmpty {
                        Button(message.attachments.count == 1 ? "Copy Attachment" : "Copy Attachments") {
                            model.copyAttachments(of: message)
                        }
                    }
                    Button("Keep as Draft") { model.keepMail(message.id) }
                    Button("Sent, Remove") { model.deleteMail(message.id) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Delete", role: .destructive) { model.deleteMail(message.id) }
                    Button("Edit", action: onEdit)
                        .disabled(isBeingEdited)
                    Button("Open in Gmail…") { model.openMail(message) }
                        .buttonStyle(.borderedProminent)
                        .disabled(blocked)
                        .help(blocked ? "Gmail is blocked until the session ends" : "Open Gmail with this message filled in")
                }
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isBeingEdited ? Color.accentColor : .clear, lineWidth: 1.5))
    }

    private func people(_ label: String, _ entries: [String], placeholder: String? = nil) -> some View {
        let names = entries.map { MailText.name(of: $0) ?? $0 }
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(names.isEmpty ? (placeholder ?? "") : names.joined(separator: ", "))
                .foregroundStyle(names.isEmpty ? .secondary : .primary)
                .lineLimit(2)
                .textSelection(.enabled)
                .help(entries.joined(separator: ", "))
        }
        .font(.callout)
    }

    private var status: String {
        if let opened = message.openedAt {
            return "Opened in Gmail \(opened.formatted(.relative(presentation: .named)))"
        }
        let written = "Written \(message.createdAt.formatted(.relative(presentation: .named)))"
        let unreadable = message.recipients.filter { MailText.address(of: $0) == nil }.count
        return unreadable == 0 ? written : "\(written) · \(unreadable == 1 ? "1 recipient isn't" : "\(unreadable) recipients aren't") an address"
    }
}
