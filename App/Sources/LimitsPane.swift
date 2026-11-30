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

// MARK: - Social, Entertainment, Games

struct CategoryPane: View {
    let category: ViceCategory
    @ObservedObject private var vice = ViceController.shared
    @StateObject private var feedback = EditFeedback()

    var body: some View {
        let rules = vice.config[category]
        let used = ViceEngine.used(category, config: vice.config, state: vice.state)
        Form {
            Section { CategoryStatusView(category: category) }

            Section {
                LabeledContent("Minutes a day") {
                    NumberEntry(
                        value: rules.limitMinutes, unit: "min", allowsNone: true, width: 70,
                        onSet: { feedback.submit(.setCategoryLimit(category, $0), key: "limit") },
                        onBad: { feedback.fail("limit", $0) })
                }
                if let pending = vice.waiting(.setCategoryLimit(category, nil)),
                   case .setCategoryLimit(_, let new) = pending.edit {
                    WaitLine("\(new.map { "\($0) min" } ?? "No limit") \(When.waits(pending))")
                }
                ErrorLine(feedback["limit"])
                LabeledContent("Used today") {
                    Text(rules.limitMinutes.flatMap { $0 > 0 ? "\(used / 60) of \($0) min" : nil } ?? When.minutes(used))
                        .monospacedDigit()
                }
            } header: {
                Text("Daily limit")
            } footer: {
                Text("Time on everything in \(category.title) counts together. Leave the field empty for no limit. 0 blocks it unless a pass is active. A lower limit applies now. A higher one, or none, waits 24 hours.")
            }

            CategoryCliffsSection(category: category, feedback: feedback)
            CategoryItemsSection(category: category, feedback: feedback)
            PassRulesSection(category: category, feedback: feedback)
            WaitingSection(scope: .category(category))
        }
        .formStyle(.grouped)
    }
}

// MARK: - Adult

struct AdultPane: View {
    @ObservedObject private var vice = ViceController.shared
    @StateObject private var feedback = EditFeedback()

    var body: some View {
        Form {
            Section { CategoryStatusView(category: .adult) }

            Section {
                Toggle("Block adult sites", isOn: Binding(
                    get: { vice.config.adultOn },
                    set: { feedback.submit(.setAdultOn($0), key: "on") }))
                if let pending = vice.waiting(.setAdultOn(false)), case .setAdultOn(let on) = pending.edit {
                    WaitLine("Switching it \(on ? "on" : "off") \(When.waits(pending))")
                }
                ErrorLine(feedback["on"])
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
            } footer: {
                Text("Switching it on applies now. Switching it off waits 24 hours.")
            }

            Section {
                LabeledContent("Daily limit", value: "Always blocked without a pass")
            } footer: {
                Text("Adult has no daily allowance. Only a booked pass or a friend's YES opens it.")
            }

            CategoryCliffsSection(
                category: .adult, feedback: feedback,
                footer: "Adult is blocked at every hour without a pass, so a blocked time here only changes the reason the block page gives. Adding one applies now. Removing one waits 24 hours.")
            CategoryItemsSection(
                category: .adult, title: "Extra sites and apps",
                footer: "Blocked along with the bundled list while Adult is on, and opened by the same passes. Several sites can be typed at once. Removing one waits 24 hours.",
                feedback: feedback)
            PassRulesSection(category: .adult, feedback: feedback)
            ClassifierSection(feedback: feedback)
            WaitingSection(scope: .category(.adult))
        }
        .formStyle(.grouped)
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

/// The local model that judges Reddit pages and searches.
private struct ClassifierSection: View {
    @ObservedObject var feedback: EditFeedback
    @ObservedObject private var vice = ViceController.shared
    @ObservedObject private var judge = ViceController.shared.judge

    @State private var bar: Double
    @State private var model: String
    @State private var notAllowed: String
    @State private var allowed: String

    init(feedback: EditFeedback) {
        self.feedback = feedback
        let settings = ViceController.shared.config.classifier
        _bar = State(initialValue: Double(settings.threshold))
        _model = State(initialValue: settings.model)
        _notAllowed = State(initialValue: settings.notAllowed)
        _allowed = State(initialValue: settings.allowed)
    }

    private var settings: ClassifierSettings { vice.config.classifier }

    var body: some View {
        Section {
            LabeledContent("Status") {
                if let problem = judge.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Label("Answering", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }

            LabeledContent("Bar") {
                HStack(spacing: 8) {
                    Text("50").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $bar, in: 50...100, step: 1) { editing in
                        if !editing { setBar() }
                    }
                    .frame(width: 200)
                    Text("100").font(.caption).foregroundStyle(.secondary)
                    Text("\(Int(bar))")
                        .monospacedDigit()
                        .frame(width: 30, alignment: .trailing)
                }
            }
            if let pending = vice.waiting(.setThreshold(0)), case .setThreshold(let new) = pending.edit {
                WaitLine("A bar of \(new) \(When.waits(pending))")
            }
            ErrorLine(feedback["bar"])

            LabeledContent("Model") {
                HStack(spacing: 6) {
                    if model.trimmingCharacters(in: .whitespaces) != settings.model {
                        Button("Set") { submit(.setModel(model.trimmingCharacters(in: .whitespaces)), "model") }
                    }
                    TextField("", text: $model)
                        .labelsHidden()
                        .frame(width: 180)
                        .onSubmit { submit(.setModel(model.trimmingCharacters(in: .whitespaces)), "model") }
                }
            }
            if let pending = vice.waiting(.setModel("")), case .setModel(let new) = pending.edit {
                WaitLine("\(new) \(When.waits(pending))")
            }
            ErrorLine(feedback["model"])

            PolicyEditor(title: "Not allowed", text: $notAllowed)
            PolicyEditor(title: "Allowed", text: $allowed)
            HStack {
                if let pending = vice.waiting(.setPolicy(notAllowed: "", allowed: "")) {
                    WaitLine("New wording \(When.waits(pending))")
                }
                Spacer()
                Button("Revert") {
                    notAllowed = settings.notAllowed
                    allowed = settings.allowed
                    feedback.clear("policy")
                }
                .disabled(!policyChanged)
                Button("Save Wording") {
                    submit(.setPolicy(notAllowed: notAllowed, allowed: allowed), "policy")
                }
                .disabled(!policyChanged)
            }
            ErrorLine(feedback["policy"])
        } header: {
            Text("Classifier")
        } footer: {
            Text("The model judges each Reddit page or search against the two descriptions above. The bar is how sure it has to be before it blocks: lower blocks more. While the model isn't answering, what it would judge is blocked. Lowering the bar applies now. Raising it, or changing the model or the wording, waits 24 hours.")
        }
        .onChange(of: settings) { _, new in
            bar = Double(new.threshold)
            model = new.model
            notAllowed = new.notAllowed
            allowed = new.allowed
        }
    }

    private var policyChanged: Bool { notAllowed != settings.notAllowed || allowed != settings.allowed }

    private func setBar() {
        let value = Int(bar.rounded())
        submit(.setThreshold(value), "bar")
    }

    private func submit(_ edit: ViceEdit, _ key: String) {
        feedback.submit(edit, key: key)
        // What is in force stays on show. A change that waits has its own line.
        bar = Double(settings.threshold)
        model = settings.model
        if key == "policy", feedback[key] == nil {
            notAllowed = settings.notAllowed
            allowed = settings.allowed
        }
    }
}

private struct PolicyEditor: View {
    let title: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            TextEditor(text: $text)
                .font(.callout)
                .frame(minHeight: 64, maxHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))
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
                Text("Items")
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
                AppAddMenu(exclude: Set(apps.map(\.bundleID))) { picked in
                    for app in picked where !apps.contains(app) { apps.append(app) }
                    if name.trimmingCharacters(in: .whitespaces).isEmpty, let first = picked.first { name = first.name }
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
                    Spacer()
                    Button("Add", action: add)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ErrorLine(feedback["add"])
            } header: {
                Text("Add an item")
            } footer: {
                Text("Adding applies now. Leave the limit empty to only count the time, and add blocked times once it is made.")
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
