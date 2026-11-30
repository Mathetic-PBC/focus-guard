import AppKit
import FocusGuardCore
import SwiftUI

/// What holds right now, in one place: each category, the passes, the
/// changes that are waiting, and whether the model is answering. Nothing is
/// set here. Each line opens the pane where it is.
struct TodayPane: View {
    @EnvironmentObject private var session: SessionController
    @ObservedObject private var vice = ViceController.shared
    @ObservedObject private var judge = ViceController.shared.judge
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        let now = Date()
        let open = vice.state.passes.filter { $0.isActive(at: now) }
        let booked = vice.state.passes.filter { $0.isUpcoming(at: now) }
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Today").font(.title2.weight(.semibold))
                    HStack {
                        Label(sessionText, systemImage: sessionIcon)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        // As in the banner the profile panes carry: during
                        // the cool-down, one press keeps the session on.
                        if case .coolingDown = session.state {
                            Button("Stay Focused") { session.cancelCooldown() }
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Limits") {
                ForEach(ViceCategory.allCases) { category in
                    CategoryLine(category: category, now: now)
                }
                OtherLine()
            }

            Section("Passes") {
                ForEach(open) { pass in
                    Label(openText(pass, now: now), systemImage: "lock.open.fill")
                        .foregroundStyle(.green)
                }
                ForEach(booked) { pass in
                    Label("Booked: \(pass.category.title), \(When.range(pass.start, pass.end, now: now))", systemImage: "ticket")
                }
                if let request = vice.state.request {
                    HStack {
                        Label(
                            "Waiting for \(request.friendName)'s YES, \(When.span(FriendRequest.lifetime - now.timeIntervalSince(request.sentAt))) left",
                            systemImage: "hourglass")
                        Spacer()
                        Button("Withdraw") { vice.cancelRequest() }
                    }
                }
                LabeledContent {
                    Button("Book a Pass or Ask a Friend…") { router.show(.passes) }
                } label: {
                    Text(passesLeft).foregroundStyle(.secondary)
                }
            }

            WaitingSection()

            Section("Model") {
                OpenLine(action: { router.show(.model) }) {
                    if let problem = judge.problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Label("Answering", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    Spacer(minLength: 8)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var sessionText: String {
        switch session.state {
        case .idle:
            return vice.snapshot.blocksAnything ? "No Focus session. Limits hold either way." : "Nothing is blocked."
        case .active:
            let name = session.activeProfile?.name ?? "A profile"
            if let lockEnd = session.lockEnd { return "\(name) is on, locked until \(When.moment(lockEnd))." }
            return "\(name) is on."
        case .coolingDown:
            return "\(session.activeProfile?.name ?? "The session") ends in \(formatCountdown(session.remaining ?? 0))."
        }
    }

    private var sessionIcon: String {
        switch session.state {
        case .idle: return "shield"
        case .active: return "shield.fill"
        case .coolingDown: return "hourglass"
        }
    }

    private func openText(_ pass: Pass, now: Date) -> String {
        let end = When.moment(pass.end, now: now)
        if let friend = pass.friendName { return "\(pass.category.title) is open until \(end), \(friend) said yes" }
        return "\(pass.category.title) is open until \(end), booked"
    }

    /// "Left this week: Entertainment 2 · Games 1"
    private var passesLeft: String {
        let left = vice.categoriesWithPasses
            .filter { vice.config[$0].passesPerWeek > 0 }
            .map { "\($0.title) \(vice.remaining($0))" }
        return left.isEmpty ? "No category has passes" : "Left this week: \(left.joined(separator: " · "))"
    }
}

/// A line that opens a pane: what it says, then a chevron.
private struct OpenLine<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                content()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One category: whether it is open, why not, time used, blocked times and
/// passes left.
private struct CategoryLine: View {
    let category: ViceCategory
    let now: Date
    @ObservedObject private var vice = ViceController.shared
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        let status = vice.status(of: category, now: now)
        OpenLine(action: { router.show(.category(category)) }) {
            Image(systemName: status.icon)
                .foregroundStyle(status.color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.title)
                Text(state(status))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(used).monospacedDigit()
                Text(passes)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityLabel("\(category.title): \(status.text)")
    }

    /// How it stands in a few words, then its blocked times when they are
    /// not what blocks it now. Time used and passes left are in the columns
    /// beside it, so they are not said again here.
    private func state(_ status: LimitStatus) -> String {
        guard vice.config.isOn(category) else { return "Off" }
        var text: String
        switch status.tone {
        case .blocked:
            let prefix = "\(category.title): "
            text = status.text.hasPrefix(prefix) ? String(status.text.dropFirst(prefix.count)).capitalizedFirst : status.text
        case .open:
            // A pass says until when. Otherwise it is simply open.
            text = vice.snapshot.unlocked.contains(category) ? status.text : "Open"
        case .quiet:
            text = status.text
        }
        let cliffs = vice.config[category].cliffs
        let minute = When.minute(of: now)
        let inOne = cliffs.contains { $0.contains(minute: minute) }
        if !cliffs.isEmpty, !(inOne && status.tone == .blocked) {
            if !text.hasSuffix(".") { text += "." }
            text += " Blocked times \(cliffs.map(\.text).joined(separator: ", "))."
        }
        return text
    }

    private var used: String {
        guard vice.config.isOn(category) else { return "" }
        let seconds = ViceEngine.used(category, config: vice.config, state: vice.state)
        guard let limit = vice.config[category].limitMinutes else { return When.minutes(seconds) }
        return limit > 0 ? "\(seconds / 60) of \(limit) min" : ""
    }

    private var passes: String {
        let rules = vice.config[category]
        guard vice.config.isOn(category), rules.passesPerWeek > 0 else { return "" }
        let left = vice.remaining(category)
        return "\(left) of \(rules.passesPerWeek) \(rules.passesPerWeek == 1 ? "pass" : "passes") left"
    }
}

/// The items outside the four categories, as one line.
private struct OtherLine: View {
    @ObservedObject private var vice = ViceController.shared
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        let items = vice.config.items.filter { $0.category == nil }
        let blocked = items.filter { item in
            vice.snapshot.tracked.first { $0.itemID == item.id }?.block != nil
        }
        let seconds = items.reduce(0) { $0 + ViceEngine.used($1, state: vice.state) }
        OpenLine(action: { router.show(.other) }) {
            Image(systemName: blocked.isEmpty ? "lock.open" : "lock.fill")
                .foregroundStyle(items.isEmpty ? Color.secondary : blocked.isEmpty ? Color.green : Color.orange)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("Other")
                Text(text(items: items, blocked: blocked))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !items.isEmpty {
                Text(When.minutes(seconds)).monospacedDigit()
            }
        }
    }

    private func text(items: [ViceItem], blocked: [ViceItem]) -> String {
        if items.isEmpty { return "Nothing in it" }
        let count = "\(items.count) \(items.count == 1 ? "item" : "items")"
        if blocked.isEmpty { return "\(count), open" }
        return "\(count). Blocked: \(blocked.map(\.name).joined(separator: ", "))"
    }
}
