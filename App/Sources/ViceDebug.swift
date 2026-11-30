#if DEBUG
import Foundation
import FocusGuardCore

/// Scripted stand-ins for the settings panes, so the limits can be driven
/// and read back without a window. Compiled out of release builds, where
/// they would be a way around the waits.
@MainActor
enum ViceDebug {
    static func run(_ command: String) {
        let vice = ViceController.shared
        let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        let fields = argument.split(separator: "|").map(String.init)
        switch parts[0] {
        case "limits-edit":
            // "limits-edit:{…}" takes one change as the JSON it is saved in.
            guard let edit = try? JSONDecoder().decode(ViceEdit.self, from: Data(argument.utf8)) else {
                Log.write("debug: limits-edit could not be read")
                return
            }
            switch vice.submit(edit) {
            case .success(.applied): Log.write("debug: edit applied")
            case .success(.unchanged): Log.write("debug: edit changed nothing")
            case .success(.waiting(let pending)): Log.write("debug: edit waits until \(pending.effectiveAt): \(pending.summary)")
            case .failure(let error): Log.write("debug: edit refused: \(error.message)")
            }
        case "limits-dump":
            let snapshot = vice.snapshot
            let blocked = snapshot.tracked.compactMap { $0.block?.reason }
            Log.write("debug: limits adultLocked=\(snapshot.adultLocked) watches=\(snapshot.watchesSites) "
                + "hosts=\(snapshot.networkHosts) apps=\(snapshot.blockedApps.sorted()) blocked=\(blocked) "
                + "usage=\(vice.state.usage.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }) "
                + "passes=\(vice.state.passes.count) waiting=\(vice.state.pending.map(\.summary)) "
                + "model=\(vice.judge.problem ?? "up")")
        case "limits-import":
            // "limits-import:<base64url>" stages a list exactly as the link
            // focusguard://import?d=<base64url> does. A debug build answers
            // to another scheme, so real links never reach it.
            ImportModel.shared.stage(encoded: argument)
            AppDelegate.showSettings(pane: .review)
            let model = ImportModel.shared
            if let proposal = model.proposal {
                let plan = ViceImport.plan(proposal, config: vice.config)
                Log.write("debug: import staged: " + plan.edits.map { "\($0.summary)\($0.waits ? " (waits)" : "")" }.joined(separator: "; "))
            } else {
                Log.write("debug: import not read: \(model.problem ?? "?")")
            }
        case "limits-import-apply":
            // Presses Add These.
            let model = ImportModel.shared
            guard model.proposal != nil else {
                Log.write("debug: no list to add")
                return
            }
            model.apply()
            if let outcome = model.outcome {
                Log.write("debug: import applied=\(outcome.applied.count) unchanged=\(outcome.unchanged) "
                    + "waiting=\(outcome.waiting.map { "\($0.summary) until \($0.effectiveAt)" }) "
                    + "refused=\(outcome.refused.map { "\($0.summary): \($0.message)" })")
            }
        case "limits-import-dismiss":
            // Presses Don't Add, or Done.
            ImportModel.shared.dismiss()
        case "pass-book":
            // "pass-book:adult|540|30" books 30 minutes starting 540 minutes from now.
            guard fields.count == 3, let category = ViceCategory(rawValue: fields[0]),
                  let offset = Double(fields[1]), let minutes = Int(fields[2])
            else { return }
            switch vice.book(category, start: Date().addingTimeInterval(offset * 60), minutes: minutes) {
            case .success(let pass): Log.write("debug: booked \(pass.id) \(pass.start) to \(pass.end)")
            case .failure(let error): Log.write("debug: booking refused: \(error.message)")
            }
        case "pass-cancel":
            switch vice.cancelPass(argument) {
            case .success: Log.write("debug: pass cancelled")
            case .failure(let error): Log.write("debug: cancel refused: \(error.message)")
            }
        case "friend-ask":
            // "friend-ask:<friend id>|entertainment|60"
            guard fields.count == 3, let category = ViceCategory(rawValue: fields[1]), let minutes = Int(fields[2]) else { return }
            if let problem = vice.ask(friendID: fields[0], category: category, minutes: minutes) {
                Log.write("debug: ask refused: \(problem)")
            } else {
                Log.write("debug: asked")
            }
        default:
            Log.write("debug: unknown command \(parts[0])")
        }
    }
}
#endif
