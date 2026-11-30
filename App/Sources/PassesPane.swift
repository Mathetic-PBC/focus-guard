import AppKit
import FocusGuardCore
import SwiftUI

/// Everything about unlocking, in one pane: passes left, open and booked,
/// the two ways to get one (book it ahead, or ask a friend), and the friends
/// who can be asked.
struct PassesPane: View {
    @ObservedObject private var vice = ViceController.shared
    @ObservedObject private var router = SettingsRouter.shared
    @StateObject private var feedback = EditFeedback()

    var body: some View {
        let now = Date()
        let categories = vice.categoriesWithPasses
        let active = vice.state.passes.filter { $0.isActive(at: now) }
        let upcoming = vice.state.passes.filter { $0.isUpcoming(at: now) }
        ScrollViewReader { proxy in
            Form {
                Section {
                    PaneHeader(
                        title: "Passes & Friends",
                        text: "A pass opens a category for a while, past its limit and blocked times. Book one ahead, or have a friend reply YES to a text. A pass never opens what a Focus session blocks.")
                }

                if categories.isEmpty {
                    Section {
                        Text("No category has passes yet. Set passes a week on a category's page under Limits.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(categories) { category in
                            LabeledContent(category.title) {
                                Text("\(vice.remaining(category)) of \(vice.config[category].passesPerWeek) left")
                                    .monospacedDigit()
                            }
                        }
                        ForEach(active) { pass in
                            Label(openText(pass), systemImage: "lock.open.fill")
                                .foregroundStyle(.green)
                        }
                        ForEach(upcoming) { pass in
                            HStack {
                                Image(systemName: "ticket").foregroundStyle(.secondary)
                                Text("Booked: \(pass.category.title), \(When.range(pass.start, pass.end, now: now))")
                                Spacer()
                                Button("Cancel") { cancel(pass) }
                            }
                        }
                        ErrorLine(feedback["cancel"])
                    } header: {
                        Text("This week")
                    } footer: {
                        Text("Weeks run Monday to Sunday. A pass counts against the week it starts in. Cancelling a booked pass before it starts gives it back.")
                    }
                }

                if !categories.isEmpty {
                    BookSection(categories: categories, feedback: feedback)
                }
                AskSection(feedback: feedback)
                FriendsSection()
                    .id("friends")
            }
            .formStyle(.grouped)
            .onAppear {
                vice.checkMessages()
                bring(router.anchor, with: proxy)
            }
            .onChange(of: router.anchor) { _, anchor in bring(anchor, with: proxy) }
        }
    }

    /// Scrolls to a part of the pane that something asked for by name.
    private func bring(_ anchor: String?, with proxy: ScrollViewProxy) {
        guard let anchor else { return }
        DispatchQueue.main.async {
            withAnimation { proxy.scrollTo(anchor, anchor: .top) }
            router.anchor = nil
        }
    }

    private func openText(_ pass: Pass) -> String {
        let end = When.moment(pass.end)
        if let friend = pass.friendName {
            return "\(pass.category.title) is open until \(end), \(friend) said yes"
        }
        return "\(pass.category.title) is open until \(end), booked"
    }

    private func cancel(_ pass: Pass) {
        switch vice.cancelPass(pass.id) {
        case .success: feedback.clear("cancel")
        case .failure(let error): feedback.fail("cancel", error.message)
        }
    }
}

// MARK: - Book

private struct BookSection: View {
    let categories: [ViceCategory]
    @ObservedObject var feedback: EditFeedback
    @ObservedObject private var vice = ViceController.shared

    @State private var category: ViceCategory?
    @State private var start = Date()
    @State private var length = ""

    var body: some View {
        let chosen = category.flatMap { categories.contains($0) ? $0 : nil } ?? categories[0]
        let rules = vice.config[chosen]
        let now = Date()
        let earliest = PassBook.earliestStart(chosen, config: vice.config, now: now)
        let latest = PassBook.latestStart(now: now, calendar: .current).addingTimeInterval(-60)
        Section {
            Picker("Category", selection: Binding(get: { chosen }, set: { choose($0) })) {
                ForEach(categories) { Text($0.title).tag($0) }
            }
            if earliest <= latest {
                DatePicker(
                    "Starts", selection: $start, in: earliest...latest,
                    displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.field)
                LabeledContent("Length") {
                    HStack(spacing: 6) {
                        TextField("", text: $length)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56)
                            .onSubmit { book(chosen) }
                        Text("min, up to \(rules.maxBookedMinutes)").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("\(vice.remaining(chosen, on: start)) left in that week")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Book") { book(chosen) }
                        .disabled(vice.remaining(chosen, on: start) == 0)
                }
            } else {
                Text("\(chosen.title) needs \(ViceEngine.leadText(rules.leadMinutes)) notice, which is past the end of tomorrow, so no pass can be booked for it.")
                    .foregroundStyle(.secondary)
            }
            ErrorLine(feedback["book"])
            NoteLine(feedback.notes["book"])
        } header: {
            Text("Book a pass")
        } footer: {
            Text("\(chosen.title) needs \(ViceEngine.leadText(rules.leadMinutes)) notice, so the earliest start is \(When.moment(earliest, now: now)). A pass can start today or tomorrow, one booked pass a day in each category. Booking uses the pass.")
        }
        .onAppear { reset(chosen) }
    }

    private func choose(_ new: ViceCategory) {
        category = new
        reset(new)
    }

    /// The earliest start, on the next quarter hour, and the longest length.
    private func reset(_ chosen: ViceCategory) {
        let earliest = PassBook.earliestStart(chosen, config: vice.config, now: Date())
        let quarter: TimeInterval = 15 * 60
        start = Date(timeIntervalSinceReferenceDate: (earliest.timeIntervalSinceReferenceDate / quarter).rounded(.up) * quarter)
        length = String(min(60, vice.config[chosen].maxBookedMinutes))
    }

    private func book(_ chosen: ViceCategory) {
        guard let minutes = Int(length.trimmingCharacters(in: .whitespaces)), minutes > 0 else {
            feedback.fail("book", "Type a length in minutes.")
            return
        }
        switch vice.book(chosen, start: start, minutes: minutes) {
        case .success(let pass):
            let left = vice.remaining(chosen, on: pass.start)
            feedback.note("book", "Booked \(pass.category.title), \(When.range(pass.start, pass.end)). \(left) left in that week.")
        case .failure(let error):
            feedback.fail("book", error.message)
        }
    }
}

// MARK: - Ask a friend

private struct AskSection: View {
    @ObservedObject var feedback: EditFeedback
    @ObservedObject private var vice = ViceController.shared
    @ObservedObject private var router = SettingsRouter.shared

    @State private var category: ViceCategory?
    @State private var friendID: String?
    @State private var choice = 60
    @State private var other = ""

    /// Stands for "another length" in the length picker.
    private static let otherChoice = -1

    var body: some View {
        let categories = vice.categoriesWithPasses.filter { vice.config[$0].friendUnlock }
        Section {
            if let request = vice.state.request {
                waiting(request)
            } else if vice.config.friends.isEmpty {
                LabeledContent("No friends yet") {
                    Button("Add a Friend…") { router.showFriends() }
                }
            } else if categories.isEmpty {
                Text("No category with passes has friend unlock on.")
                    .foregroundStyle(.secondary)
            } else {
                form(categories)
            }
            if let note = vice.requestNote {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if vice.state.request != nil, let problem = vice.messagesProblem {
                // While a request is out, this is what stops its answer being seen.
                LabeledContent {
                    Button("Open Full Disk Access") { NSWorkspace.shared.open(PeopleImporter.fullDiskAccessSettings) }
                } label: {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("Ask a friend")
        } footer: {
            Text("Focus Guard texts your friend from this Mac. If they reply YES within 15 minutes, the category opens from then for the length you asked, and a pass is used. Asking uses nothing.")
        }
    }

    @ViewBuilder
    private func waiting(_ request: FriendRequest) -> some View {
        let left = FriendRequest.lifetime - Date().timeIntervalSince(request.sentAt)
        let title = ViceCategory(rawValue: request.category)?.title ?? request.category
        HStack {
            Image(systemName: "hourglass").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Waiting for \(request.friendName)'s YES")
                Text("\(title) for \(DurationText.spoken(minutes: request.minutes)), asked at \(When.clock(request.sentAt)). \(When.span(left)) left to answer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Withdraw") { vice.cancelRequest() }
        }
    }

    @ViewBuilder
    private func form(_ categories: [ViceCategory]) -> some View {
        let chosen = category.flatMap { categories.contains($0) ? $0 : nil } ?? categories[0]
        let friends = vice.config.friends
        let friend = friendID.flatMap { id in friends.first { $0.id == id } } ?? friends[0]
        let most = vice.config[chosen].maxFriendMinutes
        let presets = CategoryRules.friendChoices.filter { $0 <= most }

        Picker("Category", selection: Binding(get: { chosen }, set: { category = $0 })) {
            ForEach(categories) { Text($0.title).tag($0) }
        }
        Picker("Friend", selection: Binding(get: { friend.id }, set: { friendID = $0 })) {
            ForEach(friends) { Text($0.name).tag($0.id) }
        }
        Picker("Length", selection: Binding(
            get: { presets.contains(choice) ? choice : Self.otherChoice },
            set: { choice = $0 })) {
            ForEach(presets, id: \.self) { Text(Self.lengthText($0)).tag($0) }
            Text("Other").tag(Self.otherChoice)
        }
        .pickerStyle(.segmented)
        if !presets.contains(choice) {
            LabeledContent("Other length") {
                HStack(spacing: 6) {
                    TextField("", text: $other, prompt: Text("\(most)"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 56)
                    Text("min, up to \(most)").foregroundStyle(.secondary)
                }
            }
        }
        HStack {
            Text("\(vice.remaining(chosen)) left this week")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Ask \(friend.name)") { ask(friend, chosen, presets: presets) }
                .disabled(vice.remaining(chosen) == 0)
        }
        ErrorLine(feedback["ask"])
    }

    private func ask(_ friend: Friend, _ category: ViceCategory, presets: [Int]) {
        var minutes = choice
        if !presets.contains(choice) {
            guard let typed = Int(other.trimmingCharacters(in: .whitespaces)), typed > 0 else {
                feedback.fail("ask", "Type a length in minutes.")
                return
            }
            minutes = typed
        }
        if let problem = vice.ask(friendID: friend.id, category: category, minutes: minutes) {
            feedback.fail("ask", problem)
        } else {
            feedback.clear("ask")
        }
    }

    /// "15 min", "1 hour", "3 hours"
    static func lengthText(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : DurationText.spoken(minutes: minutes)
    }
}
