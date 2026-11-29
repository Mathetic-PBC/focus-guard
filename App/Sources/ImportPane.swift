import AppKit
import FocusGuardCore
import SwiftUI

/// A list of sites and apps that a link has proposed, held until the person
/// looks at it. Nothing in it is in force: staging only reads it.
@MainActor
final class ImportModel: ObservableObject {
    static let shared = ImportModel()

    struct Refusal: Hashable {
        let summary: String
        let message: String
    }

    /// What pressing Add These did.
    struct Outcome {
        var applied: [String] = []
        var unchanged = 0
        var waiting: [PendingEdit] = []
        var refused: [Refusal] = []
        /// The first category something was added to, to show next.
        var firstCategory: ViceCategory?
    }

    @Published private(set) var proposal: ViceProposal?
    /// Why the last link couldn't be read.
    @Published private(set) var problem: String?
    @Published private(set) var outcome: Outcome?

    /// True while there is something for the pane to show.
    var isStaged: Bool { proposal != nil || problem != nil || outcome != nil }

    func stage(link: URL) {
        take(ViceImport.decode(link: link))
    }

    func stage(encoded: String) {
        take(ViceImport.decode(encoded: encoded))
    }

    private func take(_ result: Result<ViceProposal, ImportError>) {
        outcome = nil
        switch result {
        case .success(let proposal):
            self.proposal = proposal
            problem = nil
            let plan = ViceImport.plan(proposal, config: ViceController.shared.config)
            Log.write("limits: a list to review: \(plan.newSiteCount) site(s), \(plan.newAppCount) app(s), "
                + "\(plan.edits.count) change(s), \(plan.waitingCount) of them waiting, \(plan.rejectedCount) left out")
        case .failure(let error):
            proposal = nil
            problem = error.message
            Log.write("limits: a list could not be read: \(error.message)")
        }
    }

    /// Add These. Each change goes through the same ledger as a change made
    /// in the panes, so one that loosens waits like any other.
    func apply() {
        guard let proposal else { return }
        let vice = ViceController.shared
        let plan = ViceImport.plan(proposal, config: vice.config)
        var result = Outcome()
        for planned in plan.edits {
            switch vice.submit(planned.edit) {
            case .success(.applied):
                result.applied.append(planned.summary)
                if result.firstCategory == nil, case .addItem(let item) = planned.edit { result.firstCategory = item.category }
            case .success(.unchanged):
                result.unchanged += 1
            case .success(.waiting(let pending)):
                result.waiting.append(pending)
            case .failure(let error):
                result.refused.append(Refusal(summary: planned.summary, message: error.message))
            }
        }
        Log.write("limits: list added: \(result.applied.count) applied, \(result.waiting.count) waiting, \(result.refused.count) refused")
        self.proposal = nil
        problem = nil
        outcome = result
    }

    /// Don't Add, or Done once the outcome has been read.
    func dismiss() {
        if proposal != nil { Log.write("limits: list not added") }
        let next = outcome?.firstCategory
        proposal = nil
        problem = nil
        outcome = nil
        let router = SettingsRouter.shared
        if router.selection == .review { router.show(next.map(SettingsView.Selection.category) ?? .setup) }
    }
}

/// The list a link proposed, laid out as what it would add, what is already
/// there and what it leaves out, with the one button that adds it.
struct ImportPane: View {
    @ObservedObject private var model = ImportModel.shared
    @ObservedObject private var vice = ViceController.shared

    var body: some View {
        Form {
            Section {
                PaneHeader(title: "Review a list", text: headline)
            }

            if let outcome = model.outcome {
                OutcomeSection(outcome: outcome)
            } else if let problem = model.problem {
                Section {
                    ErrorLine(problem)
                    HStack {
                        Spacer()
                        Button("Close") { model.dismiss() }
                    }
                } footer: {
                    Text("Nothing was added.")
                }
            } else if let proposal = model.proposal {
                let plan = ViceImport.plan(proposal, config: vice.config)
                ForEach(plan.parts) { part in
                    PartSection(part: part, rules: vice.config[part.category], adultOn: vice.config.adultOn)
                }
                if !plan.newOther.isEmpty || !plan.presentOther.isEmpty || !plan.rejectedOther.isEmpty {
                    OtherSection(plan: plan)
                }
                if !plan.unknownCategories.isEmpty {
                    Section("Left out") {
                        ForEach(plan.unknownCategories, id: \.self) { key in
                            RejectedRow(item: .init(key, "Not a category. The categories are Social, Entertainment, Games and Adult."))
                        }
                    }
                }
                DecisionSection(plan: plan)
            } else {
                Section {
                    Text("No list is waiting.").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var headline: String {
        if model.outcome != nil { return "The list has been added. Here is what that did." }
        if model.problem != nil { return "A link brought a list that couldn't be read." }
        return "Nothing here is in force until you press Add These. Adding applies at once, and removing anything later takes 24 hours."
    }
}

/// One category's share: its limit, what will be added, what is already
/// there, and what is left out.
private struct PartSection: View {
    let part: ImportPlan.Part
    let rules: CategoryRules
    let adultOn: Bool

    var body: some View {
        Section {
            if let limit = part.limit {
                LabeledContent("Minutes a day") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(limitText(limit.from)) → \(limitText(limit.to))")
                        Text(limit.direction == .looser
                             ? "waits until \(When.dayAndClock(Date().addingTimeInterval(ViceEdits.looseningDelay)))"
                             : "applies now")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(part.newSites, id: \.self) { site in
                Row(icon: AnyView(Globe()), title: site)
            }
            ForEach(part.newApps) { app in
                Row(icon: AnyView(AppIcon(bundleID: app.bundleID)), title: app.name)
            }
            ForEach(part.presentSites, id: \.self) { site in
                Row(icon: AnyView(Globe()), title: site, note: "already in Focus Guard").foregroundStyle(.secondary)
            }
            ForEach(part.presentApps) { app in
                Row(icon: AnyView(AppIcon(bundleID: app.bundleID).opacity(0.5)), title: app.name, note: "already in Focus Guard")
                    .foregroundStyle(.secondary)
            }
            ForEach(part.rejected, id: \.self) { item in
                RejectedRow(item: item)
            }
            if part.newSites.isEmpty, part.newApps.isEmpty, part.limit == nil, part.presentSites.isEmpty,
               part.presentApps.isEmpty, part.rejected.isEmpty {
                Text("Nothing for \(part.category.title).").foregroundStyle(.secondary)
            }
        } header: {
            Text(part.category.title)
        } footer: {
            Text(footer)
        }
    }

    private func limitText(_ limit: Int?) -> String {
        guard let limit else { return "no limit" }
        return limit == 0 ? "0, blocked without a pass" : "\(limit) min"
    }

    private var footer: String {
        let things = [
            part.newSites.isEmpty ? nil : count(part.newSites.count, "site"),
            part.newApps.isEmpty ? nil : count(part.newApps.count, "app"),
        ].compactMap { $0 }
        let total = part.newSites.count + part.newApps.count
        let head = total == 0
            ? "Nothing new to add here."
            : "\(things.joined(separator: " and ")) to add, \(total == 1 ? "as an item" : "each as an item") of its own. Adding applies now."
        let limit = part.limit?.to ?? rules.limitMinutes
        switch part.category {
        case .adult:
            return head + (adultOn ? " Blocked with the bundled list unless a pass is active." : " Adult is off, so these are not blocked until it is switched on.")
        default:
            if limit == nil, rules.cliffs.isEmpty {
                return head + " \(part.category.title) has no limit or blocked time, so time on these is counted but nothing is blocked."
            }
            if limit == 0 { return head + " \(part.category.title) is blocked unless a pass is active." }
            return head
        }
    }
}

private struct OtherSection: View {
    let plan: ImportPlan

    var body: some View {
        Section {
            // By name: the plan is worked out afresh on each look, with new ids.
            ForEach(plan.newOther, id: \.name) { item in
                Row(icon: AnyView(Globe()), title: item.name, note: describe(item))
            }
            ForEach(plan.presentOther, id: \.self) { name in
                Row(icon: AnyView(Globe()), title: name, note: "already in Focus Guard").foregroundStyle(.secondary)
            }
            ForEach(plan.rejectedOther, id: \.self) { item in
                RejectedRow(item: item)
            }
        } header: {
            Text("Other")
        } footer: {
            Text("Each is an item of its own, with its own limit. No pass opens it. Adding applies now.")
        }
    }

    private func describe(_ item: ViceItem) -> String {
        let things = (item.sites + item.apps.map(\.name)).joined(separator: ", ")
        let limit = item.limitMinutes.map { $0 == 0 ? "always blocked" : "\($0) min a day" } ?? "time counted, no limit"
        return "\(things) · \(limit)"
    }
}

/// What adding comes to, and the two buttons.
private struct DecisionSection: View {
    let plan: ImportPlan
    @ObservedObject private var model = ImportModel.shared

    var body: some View {
        Section {
            if plan.hasChanges {
                Text(summary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Don't Add") { model.dismiss() }
                    Button("Add These") { model.apply() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                Text("Nothing new: everything on this list is already in Focus Guard or left out above.")
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Close") { model.dismiss() }
                }
            }
        }
    }

    private var summary: String {
        var parts: [String] = []
        let now = plan.edits.filter { !$0.waits }.count
        if now > 0 { parts.append("\(count(now, "change")) \(now == 1 ? "applies" : "apply") as soon as you press Add These.") }
        let waiting = plan.edits.filter(\.waits)
        if !waiting.isEmpty {
            parts.append("\(count(waiting.count, "change")) \(waiting.count == 1 ? "loosens a rule and waits" : "loosen a rule and wait") 24 hours.")
        }
        if plan.rejectedCount > 0 { parts.append("\(count(plan.rejectedCount, "entry", "entries")) left out.") }
        return parts.joined(separator: " ")
    }
}

/// What Add These did.
private struct OutcomeSection: View {
    let outcome: ImportModel.Outcome
    @ObservedObject private var model = ImportModel.shared

    var body: some View {
        Section {
            NoteLine(outcome.applied.isEmpty ? "Nothing was added." : "Added \(count(outcome.applied.count, "change")). They are in force now.")
            ForEach(outcome.waiting) { pending in
                WaitLine("\(pending.summary) \(When.waits(pending))")
            }
            ForEach(outcome.refused, id: \.self) { refusal in
                ErrorLine("\(refusal.summary): \(refusal.message)")
            }
            if outcome.unchanged > 0 {
                Text("\(count(outcome.unchanged, "change")) changed nothing: it was already so.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Done") { model.dismiss() }
            }
        } header: {
            Text("Added")
        } footer: {
            Text("Each is under its category now. Removing one there waits 24 hours. A change that waits can be called off in its category's pane.")
        }
    }
}

private struct Row: View {
    let icon: AnyView
    let title: String
    var note: String?

    var body: some View {
        HStack {
            icon
            Text(title)
            Spacer()
            if let note {
                Text(note).font(.caption).lineLimit(2).multilineTextAlignment(.trailing)
            }
        }
    }
}

private struct RejectedRow: View {
    let item: ImportPlan.Rejected

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "xmark.circle").foregroundStyle(.orange).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.text)
                Text(item.reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct Globe: View {
    var body: some View {
        Image(systemName: "globe").foregroundStyle(.secondary).frame(width: 20)
    }
}

/// "1 site", "3 sites"
private func count(_ number: Int, _ word: String, _ plural: String? = nil) -> String {
    "\(number) \(number == 1 ? word : plural ?? word + "s")"
}
