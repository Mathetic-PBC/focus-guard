import AppKit
import FocusGuardCore
import SwiftUI

/// Which settings pane is showing. Kept outside the window so that a link,
/// the menu and the debug hook can choose a pane, open or not.
@MainActor
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()

    @Published var selection: SettingsView.Selection? = .setup
    /// Rows and groups that are open: an item's id, or a group's name such
    /// as "pass-rules:games".
    @Published var expanded: Set<String> = []
    /// A part of the pane on show to bring into view: "friends".
    @Published var anchor: String?
    /// True once something other than the window's first look chose a pane.
    private(set) var chosen = false

    func show(_ pane: SettingsView.Selection) {
        selection = pane
        anchor = nil
        chosen = true
    }

    /// The friends list, which is the last part of the Passes pane.
    func showFriends() {
        selection = .passes
        anchor = "friends"
        chosen = true
    }

    func isExpanded(_ id: String) -> Binding<Bool> {
        Binding(
            get: { self.expanded.contains(id) },
            set: { open in
                if open { self.expanded.insert(id) } else { self.expanded.remove(id) }
            })
    }
}

// MARK: - Times in words

/// Times and lengths the way the panes say them: "9:40 pm", "Sun 9:12 am",
/// "23 h 40 min".
enum When {
    private static var calendar: Calendar { .current }

    /// "8 am", "9:40 pm"
    static func clock(_ date: Date) -> String {
        DayWindow.clock(DayWindow.minute(of: date, calendar: calendar))
    }

    /// "Sun"
    static func weekday(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE"
        return formatter.string(from: date)
    }

    /// "Sun 9:12 am", the form a waiting change gives its time in.
    static func dayAndClock(_ date: Date) -> String { "\(weekday(date)) \(clock(date))" }

    /// "today", "tomorrow", "Sun"
    static func day(_ date: Date, now: Date = Date()) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        if let next = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: next) {
            return "tomorrow"
        }
        return weekday(date)
    }

    /// "9:40 pm" today, otherwise "tomorrow 8 am" or "Sun 9:12 am".
    static func moment(_ date: Date, now: Date = Date()) -> String {
        calendar.isDate(date, inSameDayAs: now) ? clock(date) : "\(day(date, now: now)) \(clock(date))"
    }

    /// "today 9 pm–9:30 pm"
    static func range(_ start: Date, _ end: Date, now: Date = Date()) -> String {
        "\(day(start, now: now)) \(clock(start))–\(clock(end))"
    }

    /// "12 min", "23 h 40 min", "6 days 23 h". Rounded up to the minute.
    static func span(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        if minutes >= 2 * 1440 {
            let days = minutes / 1440
            let hours = (minutes % 1440) / 60
            return hours == 0 ? "\(days) days" : "\(days) days \(hours) h"
        }
        return ViceEngine.leadText(minutes)
    }

    /// "Waits until Sun 9:12 am"
    static func waits(_ pending: PendingEdit) -> String { "waits until \(dayAndClock(pending.effectiveAt))" }

    /// Minutes from a count of seconds, rounded down: "12 min".
    static func minutes(_ seconds: Int) -> String { "\(seconds / 60) min" }

    static func minute(of date: Date) -> Int { DayWindow.minute(of: date, calendar: calendar) }

    static func today(at minute: Int) -> Date {
        calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
    }
}

/// "+1 (555) 555-0123" for a North American number, the stored form otherwise.
func phoneText(_ number: String) -> String {
    let digits = number.filter(\.isNumber)
    guard number.hasPrefix("+1"), digits.count == 11 else { return number }
    let rest = Array(digits.dropFirst())
    return "+1 (\(String(rest[0..<3]))) \(String(rest[3..<6]))-\(String(rest[6..<10]))"
}

// MARK: - Which changes belong where

/// What a change is about, so each pane can list the changes waiting for it.
enum LimitScope: Equatable {
    case category(ViceCategory)
    case standalone
    case friends
    case profile(String)
    /// The model that judges searches and Reddit pages.
    case model
}

extension ViceEdit {
    /// The setting a change is to. Two changes to the same setting share
    /// one, as they do in `ViceEdits`, where a new one replaces one waiting.
    var setting: String { ViceEdits.slot(of: self) }

    func scope(in config: ViceConfig) -> LimitScope {
        switch self {
        case .setCategoryLimit(let category, _), .addCategoryCliff(let category, _),
             .removeCategoryCliff(let category, _), .setPassesPerWeek(let category, _),
             .setLeadMinutes(let category, _), .setMaxBookedMinutes(let category, _),
             .setMaxFriendMinutes(let category, _), .setFriendUnlock(let category, _):
            return .category(category)
        case .setAdultOn:
            return .category(.adult)
        case .setThreshold, .setPolicy, .setModel, .setJudgesLeisure:
            return .model
        case .addItem(let item):
            return item.category.map(LimitScope.category) ?? .standalone
        case .removeItem(let id), .renameItem(let id, _), .setItemLimit(let id, _),
             .addItemSite(let id, _), .removeItemSite(let id, _), .addItemApp(let id, _),
             .removeItemApp(let id, _), .addItemCliff(let id, _), .removeItemCliff(let id, _):
            return config.item(id)?.category.map(LimitScope.category) ?? .standalone
        case .addFriend, .removeFriend:
            return .friends
        case .addLockWindow(profileID: let profileID, _), .removeLockWindow(profileID: let profileID, _):
            return .profile(profileID)
        }
    }
}

extension ViceController {
    /// The change waiting to alter the same setting as `edit`, if one is.
    func waiting(_ edit: ViceEdit) -> PendingEdit? {
        let setting = edit.setting
        return state.pending.first { $0.edit.setting == setting }
    }

    /// Categories that have something to say about passes: switched on, and
    /// with passes a week or a pass on the books.
    var categoriesWithPasses: [ViceCategory] {
        ViceCategory.allCases.filter { category in
            config.isOn(category)
                && (config[category].passesPerWeek > 0 || state.passes.contains { $0.category == category })
        }
    }

    /// What holds for a category right now, in one line.
    func status(of category: ViceCategory, now: Date = Date()) -> LimitStatus {
        let rules = config[category]
        if !config.isOn(category) {
            return LimitStatus(text: "Off. Nothing is blocked by \(category.title).", icon: "circle.dashed", tone: .quiet)
        }
        let open = state.passes.filter { $0.category == category && $0.isActive(at: now) }
        if let pass = open.max(by: { $0.end < $1.end }) {
            let who = pass.friendName.map { "\($0) said yes." } ?? "Booked pass."
            return LimitStatus(text: "Open until \(When.moment(pass.end, now: now)). \(who)", icon: "lock.open.fill", tone: .open)
        }
        // A stand-in item with no rules of its own gets exactly the
        // category's judgement, in the words the block page uses.
        let probe = ViceItem(id: "", name: category.title, category: category)
        if let block = ViceEngine.block(for: probe, config: config, state: state, now: now, calendar: .current) {
            return LimitStatus(text: block.reason, icon: "lock.fill", tone: .blocked)
        }
        let used = ViceEngine.used(category, config: config, state: state)
        if let limit = rules.limitMinutes {
            return LimitStatus(text: "Open. \(used / 60) of \(limit) min used today.", icon: "lock.open", tone: .open)
        }
        return LimitStatus(text: "Open. No limit, \(When.minutes(used)) used today.", icon: "lock.open", tone: .open)
    }
}

struct LimitStatus {
    enum Tone { case open, blocked, quiet }
    let text: String
    let icon: String
    let tone: Tone

    var color: Color {
        switch tone {
        case .open: return .green
        case .blocked: return .orange
        case .quiet: return .secondary
        }
    }
}

// MARK: - Submitting

/// Sends changes and remembers, per control, why one was refused, so the
/// refusal can be shown under the control that made it. A change that waits
/// shows itself: it is in `ViceController.state.pending`.
@MainActor
final class EditFeedback: ObservableObject {
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var notes: [String: String] = [:]

    #if DEBUG
    /// The one made last, which belongs to the pane on show, for the debug
    /// hook to submit through as a click there would.
    static weak var latest: EditFeedback?

    init() { Self.latest = self }
    #endif

    /// True when the change was taken: made now, already so, or waiting.
    @discardableResult
    func submit(_ edit: ViceEdit, key: String) -> Bool {
        notes[key] = nil
        switch ViceController.shared.submit(edit) {
        case .success:
            errors[key] = nil
            return true
        case .failure(let error):
            errors[key] = error.message
            return false
        }
    }

    func fail(_ key: String, _ message: String) {
        notes[key] = nil
        errors[key] = message
    }

    func note(_ key: String, _ message: String) {
        errors[key] = nil
        notes[key] = message
    }

    func clear(_ key: String) {
        errors[key] = nil
        notes[key] = nil
    }

    subscript(key: String) -> String? { errors[key] }
}

// MARK: - Small views

/// A refusal, under the control that made it.
struct ErrorLine: View {
    let message: String?

    init(_ message: String?) { self.message = message }

    var body: some View {
        if let message {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What happened, when it is worth a line: a pass booked, a request sent.
struct NoteLine: View {
    let message: String?

    init(_ message: String?) { self.message = message }

    var body: some View {
        if let message {
            Label(message, systemImage: "checkmark.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A change that is waiting, under the control it will change.
struct WaitLine: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "clock")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The title and one line at the top of a pane.
struct PaneHeader: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title2.weight(.semibold))
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
}

/// A number typed into a field and set with Return or the Set button. The
/// field shows the value in force. A change that waits leaves it showing
/// that, with the waiting change on a line below.
struct NumberEntry: View {
    let value: Int?
    var unit: String
    /// 60 shows minutes as hours.
    var scale: Int = 1
    /// An empty field means none.
    var allowsNone = false
    var width: CGFloat = 56
    let onSet: (Int?) -> Void
    let onBad: (String) -> Void

    @State private var draft: String

    init(
        value: Int?, unit: String, scale: Int = 1, allowsNone: Bool = false, width: CGFloat = 56,
        onSet: @escaping (Int?) -> Void, onBad: @escaping (String) -> Void
    ) {
        self.value = value
        self.unit = unit
        self.scale = scale
        self.allowsNone = allowsNone
        self.width = width
        self.onSet = onSet
        self.onBad = onBad
        _draft = State(initialValue: Self.text(value, scale: scale))
    }

    var body: some View {
        HStack(spacing: 6) {
            if dirty {
                Button("Set", action: set)
            }
            TextField("", text: $draft, prompt: allowsNone ? Text("No limit") : nil)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: width)
                .onSubmit(set)
            // An empty field reads "No limit", which takes no unit.
            if !unit.isEmpty, !draft.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(unit).foregroundStyle(.secondary)
            }
        }
        .onChange(of: value) { _, new in draft = Self.text(new, scale: scale) }
    }

    private var dirty: Bool {
        draft.trimmingCharacters(in: .whitespaces) != Self.text(value, scale: scale)
    }

    private func set() {
        let typed = draft.trimmingCharacters(in: .whitespaces)
        defer { draft = Self.text(value, scale: scale) }
        if typed.isEmpty {
            if allowsNone { onSet(nil) } else { onBad("Type a number.") }
            return
        }
        guard let number = Double(typed.replacingOccurrences(of: ",", with: ".")), number.isFinite, number >= 0 else {
            onBad("“\(typed)” isn't a number of 0 or more.")
            return
        }
        onSet(Int((number * Double(scale)).rounded()))
    }

    static func text(_ value: Int?, scale: Int) -> String {
        guard let value else { return "" }
        if scale == 1 || value % scale == 0 { return "\(value / scale)" }
        return String(format: "%g", (Double(value) / Double(scale) * 100).rounded() / 100)
    }
}

/// Two times of day and an Add button.
struct WindowAdder: View {
    var title = "Add blocked time"
    let onAdd: (DayWindow) -> Void

    @State private var start = When.today(at: 9 * 60)
    @State private var end = When.today(at: 17 * 60)

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                DatePicker("From", selection: $start, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.field)
                Text("to").foregroundStyle(.secondary)
                DatePicker("To", selection: $end, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.field)
                Button("Add") {
                    onAdd(DayWindow(start: When.minute(of: start), end: When.minute(of: end)))
                }
            }
        }
    }
}

/// One blocked time, with Remove, or the line saying its removal waits.
struct WindowRow: View {
    let window: DayWindow
    /// Said before the time where no heading does: "Blocked".
    var prefix = ""
    let removal: PendingEdit?
    let onRemove: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "clock").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(prefix.isEmpty ? window.text : "\(prefix) \(window.text)")
                if let removal {
                    Text("Removal \(When.waits(removal))").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if removal == nil {
                Button(action: onRemove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(window.text)")
            }
        }
    }
}

/// The apps that are open now, and the Applications folder, to pick from.
struct AppAddMenu: View {
    var title = "Add App"
    let exclude: Set<String>
    let onPick: ([AppRef]) -> Void

    var body: some View {
        Menu(title) {
            let running = runningApps()
            if !running.isEmpty {
                Section("Open now") {
                    ForEach(running) { app in
                        Button(app.name) { onPick([app]) }
                    }
                }
            }
            Button("Choose from Applications…", action: choose)
        }
        .fixedSize()
    }

    private func runningApps() -> [AppRef] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> AppRef? in
                guard let bundleID = app.bundleIdentifier, !exclude.contains(bundleID),
                      bundleID != Bundle.main.bundleIdentifier
                else { return nil }
                return AppRef(bundleID: bundleID, name: app.localizedName ?? bundleID)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        let picked = panel.urls.compactMap { url -> AppRef? in
            guard let bundleID = Bundle(url: url)?.bundleIdentifier, !exclude.contains(bundleID) else { return nil }
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            return AppRef(bundleID: bundleID, name: name)
        }
        if !picked.isEmpty { onPick(picked) }
    }
}

/// The changes that are waiting, each with the time it applies and a way to
/// call it off. With a scope, only that pane's. With none, all of them.
struct WaitingSection: View {
    var scope: LimitScope?
    @ObservedObject private var vice = ViceController.shared

    var body: some View {
        let list = vice.state.pending.filter { scope == nil || $0.edit.scope(in: vice.config) == scope }
        if !list.isEmpty {
            Section {
                ForEach(list) { pending in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pending.summary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Waits until \(When.dayAndClock(pending.effectiveAt)), \(When.span(pending.effectiveAt.timeIntervalSinceNow)) from now")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Call Off") { vice.cancelPending(pending.id) }
                    }
                }
            } header: {
                Text("Waiting changes")
            } footer: {
                Text("Each applies when its wait is over. Calling one off leaves things as they are now.")
            }
        }
    }
}

/// A group that opens and closes, whose state is kept by name so a link or
/// a test can open it.
struct NamedDisclosure<Content: View>: View {
    let title: String
    let name: String
    @ObservedObject private var router = SettingsRouter.shared
    @ViewBuilder let content: () -> Content

    init(_ title: String, name: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.name = name
        self.content = content
    }

    var body: some View {
        DisclosureGroup(isExpanded: router.isExpanded(name)) {
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(.vertical, 6)
        } label: {
            Text(title)
        }
    }
}

/// A line of explanation inside a pane: what a footer says, kept short.
struct Fine: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

enum Rule {
    /// The one rule every change follows, said once per pane.
    static let line = "A change that tightens applies now. One that loosens waits 24 hours."
    static let passes = "A change that tightens applies now. One that loosens waits 24 hours, and more passes a week waits 7 days."
}
