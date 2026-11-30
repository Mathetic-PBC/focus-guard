import AppKit
import FocusGuardCore
import SwiftUI

/// One item: a name over a set of sites and apps. Closed, it says what is in
/// it and how it stands today. Open, everything about it can be changed.
struct ItemRow: View {
    let item: ViceItem
    @ObservedObject var feedback: EditFeedback
    @ObservedObject private var vice = ViceController.shared
    @ObservedObject private var router = SettingsRouter.shared

    @State private var name: String
    @State private var newSite = ""

    init(item: ViceItem, feedback: EditFeedback) {
        self.item = item
        self.feedback = feedback
        _name = State(initialValue: item.name)
    }

    private var key: String { item.id }
    private var removal: PendingEdit? { vice.waiting(.removeItem(item.id)) }
    private var standalone: Bool { item.category == nil }

    var body: some View {
        DisclosureGroup(isExpanded: router.isExpanded(item.id)) {
            details
        } label: {
            label
        }
        .onChange(of: item.name) { _, new in name = new }
    }

    // MARK: Closed

    private var label: some View {
        HStack(spacing: 8) {
            if item.sites.isEmpty, let app = item.apps.first {
                AppIcon(bundleID: app.bundleID)
            } else {
                Image(systemName: "globe").foregroundStyle(.secondary).frame(width: 20)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                if let contents {
                    Text(contents)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            trailing
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if let removal {
            Text("Removal \(When.waits(removal))").font(.caption).foregroundStyle(.secondary)
        } else {
            HStack(spacing: 6) {
                // The pane's first line says when the whole category is
                // blocked. A lock here is for a rule of the item's own.
                if let block = vice.snapshot.tracked.first(where: { $0.itemID == item.id })?.block,
                   standalone || block.title != item.category?.title {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .help(block.reason)
                        .accessibilityLabel("Blocked: \(block.reason)")
                }
                // Time is shown once there is some: a list of zeroes says nothing.
                let seconds = ViceEngine.used(item, state: vice.state)
                if seconds >= 60 {
                    Text("\(When.minutes(seconds)) today")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    /// "netflix.com, Netflix · 30 min a day · blocked 10 pm–7 am". Nil when
    /// the item is one site under its own name with no rules, which the name
    /// already says.
    private var contents: String? {
        var parts: [String] = []
        let things = item.sites + item.apps.map(\.name)
        if things.isEmpty {
            parts.append("Nothing in it yet")
        } else if things != [item.name] {
            parts.append(things.joined(separator: ", "))
        }
        if let limit = item.limitMinutes { parts.append(limit == 0 ? "always blocked" : "\(limit) min a day") }
        if !item.cliffs.isEmpty { parts.append("blocked " + item.cliffs.map(\.text).joined(separator: ", ")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Open

    /// Open, the row is one block, laid out here: a grouped form draws what
    /// is inside a disclosure group as a single cell.
    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Name") {
                HStack(spacing: 6) {
                    if name.trimmingCharacters(in: .whitespaces) != item.name {
                        Button("Rename", action: rename)
                    }
                    TextField("", text: $name)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 220)
                        .onSubmit(rename)
                }
            }

            Heading("Websites")
            ForEach(item.sites, id: \.self) { site in
                let waiting = vice.waiting(.removeItemSite(item.id, site))
                ThingRow(
                    icon: AnyView(Image(systemName: "globe").foregroundStyle(.secondary).frame(width: 20)),
                    title: site, removal: waiting
                ) {
                    feedback.submit(.removeItemSite(item.id, site), key: key)
                }
            }
            HStack {
                TextField("Add website", text: $newSite, prompt: Text("Add a website, like example.com"))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .onSubmit(addSites)
                Button("Add", action: addSites)
                    .disabled(newSite.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Heading("Apps")
            ForEach(item.apps) { app in
                ThingRow(
                    icon: AnyView(AppIcon(bundleID: app.bundleID)), title: app.name,
                    removal: vice.waiting(.removeItemApp(item.id, app.bundleID))
                ) {
                    feedback.submit(.removeItemApp(item.id, app.bundleID), key: key)
                }
            }
            AppAddMenu(exclude: Set(item.apps.map(\.bundleID))) { apps in
                for app in apps { feedback.submit(.addItemApp(item.id, app), key: key) }
            }

            LabeledContent(standalone ? "Daily limit" : "Its own daily limit") {
                NumberEntry(
                    value: item.limitMinutes, unit: "min", allowsNone: true, width: 70,
                    onSet: { feedback.submit(.setItemLimit(item.id, $0), key: key) },
                    onBad: { feedback.fail(key, $0) })
            }
            if let pending = vice.waiting(.setItemLimit(item.id, nil)), case .setItemLimit(_, let new) = pending.edit {
                WaitLine("\(new.map { "\($0) min" } ?? "No limit") \(When.waits(pending))")
            }
            LabeledContent("Used today") {
                Text(usedText).monospacedDigit()
            }

            Heading(standalone ? "Blocked times" : "Its own blocked times")
            ForEach(item.cliffs, id: \.self) { window in
                WindowRow(window: window, removal: vice.waiting(.removeItemCliff(item.id, window))) {
                    feedback.submit(.removeItemCliff(item.id, window), key: key)
                }
            }
            WindowAdder { window in
                feedback.submit(.addItemCliff(item.id, window), key: key)
            }

            ErrorLine(feedback[key])

            HStack {
                if let removal {
                    WaitLine("Removal of \(item.name) \(When.waits(removal))")
                }
                Spacer()
                Button("Remove \(item.name)", role: .destructive) {
                    feedback.submit(.removeItem(item.id), key: key)
                }
                .disabled(removal != nil)
            }
        }
        .padding(.leading, 28)
        .padding(.vertical, 6)
    }

    private var usedText: String {
        let used = ViceEngine.used(item, state: vice.state)
        guard let left = ViceEngine.remaining(item, config: vice.config, state: vice.state) else {
            return When.minutes(used)
        }
        return left == 0 ? "\(When.minutes(used)), none left" : "\(When.minutes(used)), \(left / 60) min left"
    }

    private func rename() {
        let typed = name.trimmingCharacters(in: .whitespaces)
        guard typed != item.name else { return }
        if !feedback.submit(.renameItem(item.id, typed), key: key) { name = item.name }
    }

    private func addSites() {
        let typed = newSite.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        let parsed = SitePolicy.parse(typed)
        guard !parsed.isEmpty else {
            feedback.fail(key, "“\(typed)” isn't a website address. Type a domain, like netflix.com.")
            return
        }
        feedback.clear(key)
        for site in parsed where !item.sites.contains(site) {
            feedback.submit(.addItemSite(item.id, site), key: key)
        }
        newSite = ""
    }
}

/// A small heading inside an open item.
private struct Heading: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.callout.weight(.medium)).foregroundStyle(.secondary)
    }
}

/// A site or app in an open item, with Remove, or the line saying its
/// removal waits.
private struct ThingRow: View {
    let icon: AnyView
    let title: String
    let removal: PendingEdit?
    let onRemove: () -> Void

    var body: some View {
        HStack {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let removal {
                    Text("Removal \(When.waits(removal))").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if removal == nil {
                Button(action: onRemove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(title)")
            }
        }
    }
}

// MARK: - Sections shared by the category panes

/// A category's rules in a few rows: the daily limit, blocked times and
/// passes. What is rarely touched about passes opens from a row of its own.
struct CategoryRulesSection: View {
    let category: ViceCategory
    @ObservedObject var feedback: EditFeedback
    @ObservedObject private var vice = ViceController.shared
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        let rules = vice.config[category]
        let used = ViceEngine.used(category, config: vice.config, state: vice.state)
        Section {
            // The daily limit.
            if category == .adult {
                LabeledContent("Daily limit", value: "Always blocked without a pass")
            } else {
                LabeledContent("Minutes a day") {
                    HStack(spacing: 10) {
                        Text(rules.limitMinutes.flatMap { $0 > 0 ? "\(used / 60) of \($0) used today" : nil } ?? "\(When.minutes(used)) used today")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        NumberEntry(
                            value: rules.limitMinutes, unit: "min", allowsNone: true, width: 70,
                            onSet: { feedback.submit(.setCategoryLimit(category, $0), key: "limit") },
                            onBad: { feedback.fail("limit", $0) })
                    }
                }
                if let pending = vice.waiting(.setCategoryLimit(category, nil)),
                   case .setCategoryLimit(_, let new) = pending.edit {
                    WaitLine("\(new.map { "\($0) min" } ?? "No limit") \(When.waits(pending))")
                }
                ErrorLine(feedback["limit"])
            }

            // Blocked times.
            ForEach(rules.cliffs, id: \.self) { window in
                WindowRow(window: window, prefix: "Blocked", removal: vice.waiting(.removeCategoryCliff(category, window))) {
                    feedback.submit(.removeCategoryCliff(category, window), key: "cliffs")
                }
            }
            WindowAdder(title: rules.cliffs.isEmpty ? "Blocked times" : "Add blocked time") { window in
                feedback.submit(.addCategoryCliff(category, window), key: "cliffs")
            }
            ErrorLine(feedback["cliffs"])

            // Passes.
            LabeledContent("Passes a week") {
                HStack(spacing: 10) {
                    if rules.passesPerWeek > 0 || vice.remaining(category) > 0 {
                        Text("\(vice.remaining(category)) of \(rules.passesPerWeek) left this week")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    NumberEntry(
                        value: rules.passesPerWeek, unit: "",
                        onSet: { submit(.setPassesPerWeek(category, $0 ?? 0), "passes") },
                        onBad: { feedback.fail("passes", $0) })
                }
            }
            if let pending = vice.waiting(.setPassesPerWeek(category, 0)), case .setPassesPerWeek(_, let new) = pending.edit {
                WaitLine("\(new) a week \(When.waits(pending))")
            }
            ErrorLine(feedback["passes"])

            NamedDisclosure("Pass rules", name: "pass-rules:\(category.rawValue)") {
                LabeledContent("Notice needed to book") {
                    NumberEntry(
                        value: rules.leadMinutes, unit: rules.leadMinutes == 60 ? "hour" : "hours", scale: 60,
                        onSet: { submit(.setLeadMinutes(category, $0 ?? 0), "lead") },
                        onBad: { feedback.fail("lead", $0) })
                }
                if let pending = vice.waiting(.setLeadMinutes(category, 0)), case .setLeadMinutes(_, let new) = pending.edit {
                    WaitLine("\(ViceEngine.leadText(new)) notice \(When.waits(pending))")
                }
                ErrorLine(feedback["lead"])

                LabeledContent("Longest booked pass") {
                    NumberEntry(
                        value: rules.maxBookedMinutes, unit: "min",
                        onSet: { submit(.setMaxBookedMinutes(category, $0 ?? 0), "booked") },
                        onBad: { feedback.fail("booked", $0) })
                }
                if let pending = vice.waiting(.setMaxBookedMinutes(category, 0)), case .setMaxBookedMinutes(_, let new) = pending.edit {
                    WaitLine("\(new) min \(When.waits(pending))")
                }
                ErrorLine(feedback["booked"])

                Toggle("A friend can unlock this", isOn: Binding(
                    get: { rules.friendUnlock },
                    set: { submit(.setFriendUnlock(category, $0), "friendUnlock") }))
                if let pending = vice.waiting(.setFriendUnlock(category, true)), case .setFriendUnlock(_, let on) = pending.edit {
                    WaitLine("Switching it \(on ? "on" : "off") \(When.waits(pending))")
                }
                ErrorLine(feedback["friendUnlock"])

                LabeledContent("Longest friend unlock") {
                    NumberEntry(
                        value: rules.maxFriendMinutes, unit: "min",
                        onSet: { submit(.setMaxFriendMinutes(category, $0 ?? 0), "friendMax") },
                        onBad: { feedback.fail("friendMax", $0) })
                }
                .disabled(!rules.friendUnlock)
                if let pending = vice.waiting(.setMaxFriendMinutes(category, 0)), case .setMaxFriendMinutes(_, let new) = pending.edit {
                    WaitLine("\(new) min \(When.waits(pending))")
                }
                ErrorLine(feedback["friendMax"])
            }

            HStack {
                Spacer()
                Button("Book a Pass or Ask a Friend…") { router.show(.passes) }
            }
        } header: {
            Text("Rules")
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        switch category {
        case .adult:
            return "Adult is blocked at every hour without a pass, so a blocked time only changes the reason the block page gives. \(Rule.passes)"
        default:
            return "Time on everything in \(category.title) counts together. 0 minutes blocks it unless a pass is active. A blocked time that ends before it starts runs past midnight. \(Rule.passes)"
        }
    }

    private func submit(_ edit: ViceEdit, _ key: String) {
        feedback.submit(edit, key: key)
    }
}

/// What is in a category. Adding is at the top, so a long list never has to
/// be scrolled past to reach it, and a long list can be filtered.
struct CategoryItemsSection: View {
    let category: ViceCategory
    var title = "Sites and apps"
    var footer: String?
    @ObservedObject var feedback: EditFeedback
    @ObservedObject private var vice = ViceController.shared
    @State private var newSites = ""
    @State private var filter = ""

    /// A list longer than this gets a filter field.
    private static let filterAbove = 8

    var body: some View {
        let items = vice.config.items(in: category)
        let wanted = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = wanted.isEmpty ? items : items.filter { item in
            ([item.name] + item.sites + item.apps.map(\.name)).contains { $0.lowercased().contains(wanted) }
        }
        Section {
            HStack {
                TextField("Add websites", text: $newSites, prompt: Text("Add websites, like \(category.example)"))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .onSubmit(addSites)
                Button("Add", action: addSites)
                    .disabled(newSites.trimmingCharacters(in: .whitespaces).isEmpty)
                AppAddMenu(exclude: Set(vice.config.items.flatMap(\.apps).map(\.bundleID))) { apps in
                    feedback.clear("add")
                    for app in apps {
                        feedback.submit(.addItem(ViceItem(name: app.name, category: category, apps: [app])), key: "add")
                    }
                }
            }
            ErrorLine(feedback["add"])
            if items.count > Self.filterAbove {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Filter", text: $filter, prompt: Text("Filter these \(items.count)"))
                        .labelsHidden()
                        .multilineTextAlignment(.leading)
                }
            }
            ForEach(shown) { item in
                ItemRow(item: item, feedback: feedback)
                    .listRowSeparator(.hidden)
            }
            if items.isEmpty {
                Text("Nothing in \(category.title) yet.").foregroundStyle(.secondary)
            } else if shown.isEmpty {
                Text("Nothing matches “\(filter)”.").foregroundStyle(.secondary)
            }
        } header: {
            Text(items.isEmpty ? title : "\(title) · \(items.count)")
        } footer: {
            Text(footer ?? "Several sites can be typed at once. Open one to rename it, add to it, or give it a limit or blocked times of its own.")
        }
    }

    private func addSites() {
        let typed = newSites.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        let parsed = SitePolicy.parse(typed)
        guard !parsed.isEmpty else {
            feedback.fail("add", "“\(typed)” isn't a website address. Type a domain, like \(category.example).")
            return
        }
        feedback.clear("add")
        var already: [String] = []
        for site in parsed {
            if let owner = vice.config.items.first(where: { $0.sites.contains(site) }) {
                let place = owner.category.map { " under \($0.title)" } ?? " under Other"
                already.append("\(site) is already in \(owner.name)\(place).")
                continue
            }
            feedback.submit(.addItem(ViceItem(name: site, category: category, sites: [site])), key: "add")
        }
        if !already.isEmpty, feedback["add"] == nil { feedback.fail("add", already.joined(separator: " ")) }
        newSites = ""
    }
}

extension ViceCategory {
    /// What the add field suggests.
    var example: String {
        switch self {
        case .social: return "instagram.com"
        case .entertainment: return "netflix.com"
        case .games: return "chess.com"
        case .adult: return "example.com"
        }
    }

    var symbol: String {
        switch self {
        case .social: return "bubble.left.and.bubble.right"
        case .entertainment: return "play.tv"
        case .games: return "gamecontroller"
        case .adult: return "eye.slash"
        }
    }
}
