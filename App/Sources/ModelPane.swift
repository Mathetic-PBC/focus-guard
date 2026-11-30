import AppKit
import FocusGuardCore
import SwiftUI

/// The local model that judges Reddit pages and searches. It serves every
/// category, so it has a pane of its own.
struct ModelPane: View {
    @StateObject private var feedback = EditFeedback()

    var body: some View {
        Form {
            Section {
                PaneHeader(
                    title: "Model",
                    text: "A model running on this Mac judges Reddit pages and searches from their words: the subreddit name, the post title, the search query. While Adult is locked it asks whether a page is seeking sexual images or video. While Social, Entertainment or Games is closed it asks whether a page is a way to play, watch or scroll, so that searching for a game that plays on the results page is closed with the rest. A page is held on a checking screen until the model has read it, about a second, longer when the model has to load. No images or screenshots are ever examined.")
            }
            ClassifierSection(feedback: feedback)
            WaitingSection(scope: .model)
        }
        .formStyle(.grouped)
    }
}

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

            Toggle("Also judge searches and Reddit for Social, Entertainment and Games", isOn: Binding(
                get: { settings.judgesLeisure },
                set: { feedback.submit(.setJudgesLeisure($0), key: "leisure") }))
            if let pending = vice.waiting(.setJudgesLeisure(false)), case .setJudgesLeisure(let on) = pending.edit {
                WaitLine("Switching it \(on ? "on" : "off") \(When.waits(pending))")
            }
            ErrorLine(feedback["leisure"])

            LabeledContent("Adult bar") {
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

            NamedDisclosure("Adult wording", name: "model-wording") {
                PolicyEditor(title: "Not allowed", text: $notAllowed)
                PolicyEditor(title: "Allowed", text: $allowed)
                HStack {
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
            }
            if let pending = vice.waiting(.setPolicy(notAllowed: "", allowed: "")) {
                WaitLine("New wording \(When.waits(pending))")
            }
            ErrorLine(feedback["policy"])
        } footer: {
            Text("The bar is how sure the model has to be before it blocks for Adult: lower blocks more. It judges Adult against the two descriptions under Adult wording. For the other three the wording and the bar (85) are fixed, a pass opens a category's searches along with its sites, and a category that is open is never judged. While the model isn't answering, what it would judge is blocked. Lowering the bar and switching the judging on apply now. Raising the bar, switching the judging off, or changing the model or the wording waits 24 hours.")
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
