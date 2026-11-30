import AppKit
import FocusGuardCore
import SwiftUI

/// The people who can unlock a category by replying YES to a text. The last
/// part of the Passes pane, so that asking a friend and adding one are in
/// the same place.
struct FriendsSection: View {
    @ObservedObject private var vice = ViceController.shared
    @StateObject private var feedback = EditFeedback()

    @State private var name = ""
    @State private var number = ""

    var body: some View {
        let adding = vice.state.pending.compactMap { pending -> (PendingEdit, Friend)? in
            guard case .addFriend(let friend) = pending.edit else { return nil }
            return (pending, friend)
        }
        Section {
            ForEach(vice.config.friends) { friend in
                HStack {
                    Image(systemName: "person.crop.circle").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(friend.name)
                        Text(phoneText(friend.number)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { feedback.submit(.removeFriend(friend.id), key: "list") }
                }
            }
            ForEach(adding, id: \.0.id) { pending, friend in
                HStack {
                    Image(systemName: "person.crop.circle.badge.clock").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(friend.name)
                        Text("\(phoneText(friend.number)) · \(When.waits(pending).capitalizedFirst)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Call Off") { vice.cancelPending(pending.id) }
                }
            }
            if vice.config.friends.isEmpty, adding.isEmpty {
                Text("No friends yet.").foregroundStyle(.secondary)
            }
            ErrorLine(feedback["list"])

            HStack {
                TextField("Name", text: $name, prompt: Text("A friend's name"))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                TextField("Number", text: $number, prompt: Text("Number, like (415) 555-0132"))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .onSubmit(add)
                Button("Add Friend", action: add)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty
                        || number.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ErrorLine(feedback["add"])
            NoteLine(feedback.notes["add"])

            if let problem = vice.messagesProblem {
                LabeledContent {
                    Button("Open Full Disk Access") { NSWorkspace.shared.open(PeopleImporter.fullDiskAccessSettings) }
                } label: {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Label("Focus Guard can read Messages, so it will see a reply.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            NamedDisclosure("What a request says", name: "friend-request") {
                Text("“\(FriendRequest.messageText(person: vice.personName, categoryTitle: ViceCategory.entertainment.title, minutes: 60))”")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Fine("Only a reply of YES and nothing more counts, and only within 15 minutes of the text.")
            }
        } header: {
            Text("Friends")
        } footer: {
            Text("A friend approves an unlock by replying YES to a text Focus Guard sends from this Mac. Give the number your friend texts from, with the area code, or + and the country code outside the US and Canada. Your own number can't be added. Adding a friend takes a day. Removing one applies now.")
        }
    }

    private func add() {
        let waiting = vice.state.pending.compactMap { pending -> Friend? in
            guard case .addFriend(let friend) = pending.edit else { return nil }
            return friend
        }
        switch FriendBook.validate(
            name: name, number: number, existing: vice.config.friends + waiting, own: Set(vice.config.ownHandles)) {
        case .failure(let error):
            feedback.fail("add", error.message)
        case .success(let friend):
            if feedback.submit(.addFriend(friend), key: "add") {
                if let pending = vice.waiting(.addFriend(friend)) {
                    feedback.note("add", "\(friend.name) \(When.waits(pending)).")
                }
                name = ""
                number = ""
            }
        }
    }
}

extension String {
    /// "waits until…" as "Waits until…"
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
