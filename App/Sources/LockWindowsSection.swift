import FocusGuardCore
import SwiftUI

/// A profile's lock windows: a session started inside one can't be ended
/// until its lock runs out. Changes go through the limits' ledger, so adding
/// one applies now and removing one waits.
struct LockWindowsSection: View {
    let profile: Profile
    let disabled: Bool
    @ObservedObject private var vice = ViceController.shared
    @StateObject private var feedback = EditFeedback()

    @State private var start = When.today(at: 8 * 60)
    @State private var end = When.today(at: 10 * 60)
    @State private var hours = "4"
    @State private var minutes = "0"

    var body: some View {
        Section {
            ForEach(profile.lockWindows) { window in
                let removal = vice.waiting(.removeLockWindow(profileID: profile.id, windowID: window.id))
                HStack {
                    Image(systemName: "lock").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Self.text(window))
                        if let removal {
                            Text("Removal \(When.waits(removal))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let removal {
                        Button("Call Off") { vice.cancelPending(removal.id) }
                    } else {
                        Button {
                            feedback.submit(.removeLockWindow(profileID: profile.id, windowID: window.id), key: "lock")
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(Self.text(window))")
                    }
                }
            }
            if profile.lockWindows.isEmpty {
                Text("None").foregroundStyle(.secondary)
            }

            LabeledContent("New window") {
                HStack(spacing: 6) {
                    DatePicker("From", selection: $start, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .datePickerStyle(.field)
                    Text("to").foregroundStyle(.secondary)
                    DatePicker("To", selection: $end, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .datePickerStyle(.field)
                }
            }
            LabeledContent("Locks for") {
                HStack(spacing: 6) {
                    TextField("", text: $hours)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 40)
                    Text("h").foregroundStyle(.secondary)
                    TextField("", text: $minutes)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 40)
                    Text("min").foregroundStyle(.secondary)
                    Button("Add", action: add)
                }
            }
            ErrorLine(feedback["lock"])
        } header: {
            Text("Lock windows")
        } footer: {
            Text("A session started inside a lock window can't be ended until the lock runs out, even after the window closes. Focus Guard doesn't switch the Focus on for you. Adding one applies now. Removing one waits 24 hours.")
        }
        .disabled(disabled)
    }

    /// "8 am–10 am, locks for 4 hours"
    static func text(_ window: LockWindow) -> String {
        "\(DayWindow(start: window.start, end: window.end).text), locks for \(DurationText.spoken(minutes: window.lockMinutes))"
    }

    private func add() {
        let h = Int(hours.trimmingCharacters(in: .whitespaces).isEmpty ? "0" : hours.trimmingCharacters(in: .whitespaces))
        let m = Int(minutes.trimmingCharacters(in: .whitespaces).isEmpty ? "0" : minutes.trimmingCharacters(in: .whitespaces))
        guard let h, let m, h >= 0, m >= 0 else {
            feedback.fail("lock", "Type the lock's length in whole hours and minutes.")
            return
        }
        let window = LockWindow(start: When.minute(of: start), end: When.minute(of: end), lockMinutes: h * 60 + m)
        feedback.submit(.addLockWindow(profileID: profile.id, window), key: "lock")
    }
}
