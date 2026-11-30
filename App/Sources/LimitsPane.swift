import AppKit
import FocusGuardCore
import SwiftUI

/// What holds for a category right now, and what in it is blocked by a rule
/// of its own.
struct CategoryStatusView: View {
    let category: ViceCategory
    @ObservedObject private var vice = ViceController.shared

    var body: some View {
        let status = vice.status(of: category)
        let own = vice.config.items(in: category).compactMap { item -> String? in
            guard let block = vice.snapshot.tracked.first(where: { $0.itemID == item.id })?.block,
                  block.title != category.title
            else { return nil }
            return block.reason
        }
        VStack(alignment: .leading, spacing: 6) {
            Text(category.title).font(.title2.weight(.semibold))
            Label(status.text, systemImage: status.icon)
                .foregroundStyle(status.color)
                .fixedSize(horizontal: false, vertical: true)
            if status.tone != .quiet {
                ForEach(own, id: \.self) { line in
                    Label(line, systemImage: "lock.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Social, Entertainment, Games, Adult

/// One layout for all four: how it stands, its rules in a few rows, then
/// what is in it.
struct CategoryPane: View {
    let category: ViceCategory
    @ObservedObject private var vice = ViceController.shared
    @StateObject private var feedback = EditFeedback()

    var body: some View {
        Form {
            Section { CategoryStatusView(category: category) }
            if category == .adult { AdultSwitchSection(feedback: feedback) }
            CategoryRulesSection(category: category, feedback: feedback)
            if category == .adult {
                CategoryItemsSection(
                    category: .adult, title: "Extra sites and apps",
                    footer: "Blocked along with the bundled list while Adult is on, and opened by the same passes. Several sites can be typed at once.",
                    feedback: feedback)
            } else {
                CategoryItemsSection(category: category, feedback: feedback)
            }
            WaitingSection(scope: .category(category))
        }
        .formStyle(.grouped)
    }
}

/// Adult is the one category with a switch.
private struct AdultSwitchSection: View {
    @ObservedObject var feedback: EditFeedback
    @ObservedObject private var vice = ViceController.shared
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        Section {
            Toggle("Block adult sites", isOn: Binding(
                get: { vice.config.adultOn },
                set: { feedback.submit(.setAdultOn($0), key: "on") }))
            if let pending = vice.waiting(.setAdultOn(false)), case .setAdultOn(let on) = pending.edit {
                WaitLine("Switching it \(on ? "on" : "off") \(When.waits(pending))")
            }
            ErrorLine(feedback["on"])
            NamedDisclosure("What it blocks", name: "adult-what") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("While it is on and no pass is active:")
                    Bullet("Sites on a bundled list of known adult domains are blocked.")
                    Bullet("Reddit pages and search results are judged by a model running on this Mac, from the subreddit name, the post title or the search query.")
                    Bullet("Written erotica, sex education, health and discussion are allowed.")
                    Bullet("No images or screenshots are ever examined.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Model…") { router.show(.model) }
                }
            }
        } footer: {
            Text("Switching it on applies now. Switching it off waits 24 hours.")
        }
    }
}

private struct Bullet: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Other

/// Items that belong to no category: each has only its own limit and
/// blocked times, and no pass opens it.
struct OtherPane: View {
    @ObservedObject private var vice = ViceController.shared
    @StateObject private var feedback = EditFeedback()

    @State private var name = ""
    @State private var sites = ""
    @State private var apps: [AppRef] = []
    @State private var limit = ""

    var body: some View {
        let items = vice.config.items.filter { $0.category == nil }
        Form {
            Section {
                PaneHeader(
                    title: "Other",
                    text: "Sites and apps outside the four categories, each with a limit and blocked times of its own. No pass opens them. Time on them is counted either way.")
            }

            Section {
                ForEach(items) { item in
                    ItemRow(item: item, feedback: feedback)
                }
                if items.isEmpty {
                    Text("Nothing here yet.").foregroundStyle(.secondary)
                }
            } header: {
                Text(items.isEmpty ? "Items" : "Items · \(items.count)")
            } footer: {
                Text("Open one to change it. Once an item has a limit or blocked times, removing it or loosening them waits 24 hours.")
            }

            Section {
                TextField("Name", text: $name, prompt: Text("Shopping"))
                TextField("Websites", text: $sites, prompt: Text("amazon.com, ebay.com"))
                ForEach(apps) { app in
                    HStack {
                        AppIcon(bundleID: app.bundleID)
                        Text(app.name)
                        Spacer()
                        Button { apps.removeAll { $0.bundleID == app.bundleID } } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(app.name)")
                    }
                }
                LabeledContent("Daily limit") {
                    HStack(spacing: 6) {
                        TextField("", text: $limit, prompt: Text("No limit"))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        if !limit.trimmingCharacters(in: .whitespaces).isEmpty {
                            Text("min").foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    AppAddMenu(exclude: Set(apps.map(\.bundleID))) { picked in
                        for app in picked where !apps.contains(app) { apps.append(app) }
                        if name.trimmingCharacters(in: .whitespaces).isEmpty, let first = picked.first { name = first.name }
                    }
                    Spacer()
                    Button("Add", action: add)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ErrorLine(feedback["add"])
            } header: {
                Text("Add an item")
            } footer: {
                Text("Adding applies now. With no limit the time is only counted. Blocked times are added once it is made.")
            }

            WaitingSection(scope: .standalone)
        }
        .formStyle(.grouped)
    }

    private func add() {
        let typedSites = sites.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = SitePolicy.parse(typedSites)
        if !typedSites.isEmpty, parsed.isEmpty {
            feedback.fail("add", "“\(typedSites)” isn't a website address. Type a domain, like nytimes.com.")
            return
        }
        if parsed.isEmpty, apps.isEmpty {
            feedback.fail("add", "Add a website or an app to it.")
            return
        }
        var minutes: Int?
        let typedLimit = limit.trimmingCharacters(in: .whitespaces)
        if !typedLimit.isEmpty {
            guard let value = Int(typedLimit), value >= 0 else {
                feedback.fail("add", "“\(typedLimit)” isn't a number of minutes.")
                return
            }
            minutes = value
        }
        let item = ViceItem(
            name: name.trimmingCharacters(in: .whitespaces), category: nil, sites: parsed, apps: apps,
            limitMinutes: minutes)
        if feedback.submit(.addItem(item), key: "add") {
            name = ""
            sites = ""
            apps = []
            limit = ""
        }
    }
}
