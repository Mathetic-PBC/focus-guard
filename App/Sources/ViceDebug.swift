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
                + "model=\(vice.adult.problem ?? "up")")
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
