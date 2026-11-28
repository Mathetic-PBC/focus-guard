import AppKit
import FocusGuardCore
import SQLite3
import UniformTypeIdentifiers

/// Files attached to drafts. Each is copied into the drafts' own folder when
/// attached, so a draft doesn't break when the original is moved.
enum DraftMedia {
    /// The formats X takes as they are. Anything else is saved as PNG.
    private static let kept: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]
    /// X's limit for a photo.
    static let sizeLimit = 5 * 1024 * 1024

    static func url(for name: String) -> URL {
        Paths.media.appendingPathComponent(name)
    }

    static func store(fileAt source: URL) -> String? {
        let ext = source.pathExtension.lowercased()
        if kept.contains(ext) {
            let name = "\(UUID().uuidString).\(ext)"
            do {
                try FileManager.default.createDirectory(at: Paths.media, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: source, to: url(for: name))
                return name
            } catch {
                Log.write("drafts: could not copy image: \(error)")
                return nil
            }
        }
        guard let data = try? Data(contentsOf: source) else { return nil }
        return store(imageData: data)
    }

    /// Saves image data in whatever format it arrived in, as a PNG.
    static func store(imageData data: Data) -> String? {
        guard let image = NSBitmapImageRep(data: data) ?? NSImage(data: data)?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)),
              let png = image.representation(using: .png, properties: [:])
        else { return nil }
        let name = "\(UUID().uuidString).png"
        do {
            try FileManager.default.createDirectory(at: Paths.media, withIntermediateDirectories: true)
            try png.write(to: url(for: name), options: .atomic)
            return name
        } catch {
            Log.write("drafts: could not save image: \(error)")
            return nil
        }
    }

    static func size(of name: String) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url(for: name).path))?[.size] as? Int ?? 0
    }

    /// Copies a file to be attached to an email. It keeps its name, in a
    /// folder of its own, because the name travels with the message.
    static func storeAttachment(fileAt source: URL) -> String? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isFolder), !isFolder.boolValue
        else { return nil }
        let folder = UUID().uuidString
        let path = "\(folder)/\(source.lastPathComponent)"
        do {
            try FileManager.default.createDirectory(
                at: Paths.media.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: url(for: path))
            return path
        } catch {
            Log.write("drafts: could not copy attachment: \(error)")
            try? FileManager.default.removeItem(at: Paths.media.appendingPathComponent(folder, isDirectory: true))
            return nil
        }
    }

    /// The name a stored file is shown and sent under.
    static func displayName(of name: String) -> String {
        (name as NSString).lastPathComponent
    }

    /// Deletes files that no draft points at any more. An email's attachment
    /// is kept by the folder it sits in.
    static func removeUnused(keeping inUse: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: Paths.media.path) else { return }
        let kept = Set(inUse.map { ($0 as NSString).pathComponents.first ?? $0 })
        for file in files where !kept.contains(file) {
            try? FileManager.default.removeItem(at: url(for: file))
        }
    }

    @discardableResult
    static func copy(text: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Puts the files on a pasteboard the way Finder's Copy does, which is
    /// what a browser's paste reads as attached files.
    @discardableResult
    static func copy(_ names: [String], to pasteboard: NSPasteboard) -> Bool {
        let urls = names.map { url(for: $0) }
        guard !urls.isEmpty else { return false }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(urls as [NSURL]) else { return false }
        // Finder also writes the files as one list under an older name, and
        // that list is what Chrome reads. Without it Chrome's paste carries
        // the first file and drops the rest.
        pasteboard.setPropertyList(urls.map(\.path), forType: fileList)
        return true
    }

    private static let fileList = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    /// The image files on a pasteboard, and failing that an image copied as
    /// data, such as a screenshot. Text that came with an image wins: copying
    /// a paragraph from a page must paste as the paragraph.
    static func images(on pasteboard: NSPasteboard) -> (files: [URL], data: Data?) {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        if !files.isEmpty { return (files, nil) }
        if pasteboard.string(forType: .string) == nil,
           let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            return ([], data)
        }
        return ([], nil)
    }
}

/// Adds what the address couldn't carry to a compose page after it is
/// opened, by telling the browser to paste: a post's images into X's box, an
/// email's attachments into Gmail's message. See `ComposeAttach`.
@MainActor
final class ComposeAttacher {
    enum State: Equatable {
        case working
        /// The page shows everything that was pasted.
        case attached
        /// The page shows this much of it.
        case partial(Int)
        /// Pasted, and the page couldn't be checked: the browser doesn't
        /// allow it, or the site's page isn't known well enough to trust.
        case pasted
        /// Nothing was pasted, or it didn't take. It is on the clipboard for
        /// the person to paste.
        case manual
    }

    // Its own thread: waiting for a page to load must not hold up the
    // scripts that watch tabs during a session.
    private let runner = ScriptRunner()

    /// `clipboard` is the pasteboard's change count right after the files or
    /// text were copied. If something else is copied while the page loads,
    /// pasting would put that into the box, so nothing is pasted. `count` is
    /// how much the page should gain, in the units the site counts in.
    func attach(
        count: Int, to address: URL, clipboard: Int, site: ComposeAttach.Site = .x,
        update: @escaping (State) -> Void
    ) {
        let name = site.name
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: address),
              let bundleID = Bundle(url: app)?.bundleIdentifier,
              Browsers.readable[bundleID] == .chromium
        else {
            Log.write("drafts: left on the clipboard for \(name); this browser can't be told to paste")
            return update(.manual)
        }
        update(.working)
        let locate = ComposeAttach.locateScript(bundleID: bundleID, address: address.absoluteString, site: site)
        runner.run(locate) { [runner] result in
            guard case .success(let output) = result, let target = ComposeAttach.parseLocate(output) else {
                if case .failure(let error) = result {
                    Log.write("drafts: could not reach \(name)'s compose page: \(error.code) \(error.message)")
                } else {
                    Log.write("drafts: \(name)'s compose page didn't turn up; left on the clipboard")
                }
                return update(.manual)
            }
            if !site.countTrusted {
                // Until this site's page has been seen to be read rightly,
                // what was found is written down so it can be.
                Log.write("drafts: \(name) page found; looking \(target.canLook ? "allowed" : "not allowed"), box \(target.boxFound ? "seen" : "not seen"), count \(target.alreadyAttached)")
            }
            guard NSPasteboard.general.changeCount == clipboard else {
                Log.write("drafts: the clipboard changed while \(name) loaded; nothing pasted")
                return update(.manual)
            }
            let paste = ComposeAttach.pasteScript(bundleID: bundleID, target: target, expecting: count, site: site)
            runner.run(paste) { result in
                guard case .success(let output) = result else {
                    if case .failure(let error) = result {
                        Log.write("drafts: paste into \(name) failed: \(error.code) \(error.message)")
                    }
                    return update(.manual)
                }
                switch ComposeAttach.parsePaste(output, target: target) {
                case .attached(let added) where added >= count:
                    Log.write("drafts: \(name) shows \(added) added")
                    update(.attached)
                case .attached(let added) where !site.countTrusted:
                    // The count may be looking in the wrong place, so a low
                    // one isn't taken to mean the paste failed.
                    Log.write("drafts: pasted into \(name); the page shows \(added) of \(count) by a count not yet confirmed")
                    update(.pasted)
                case .attached(0):
                    Log.write("drafts: pasted, but \(name) shows nothing added")
                    update(.manual)
                case .attached(let added):
                    Log.write("drafts: \(name) shows \(added) of \(count)")
                    update(.partial(added))
                case .pasted:
                    Log.write("drafts: pasted into \(name), unchecked")
                    update(.pasted)
                }
            }
        }
    }
}

/// Builds the people directory from the profiles opened in Chromium-family
/// browsers on this Mac. It reads two columns of the browser's history file,
/// address and page title, for X profile pages only, and sends nothing
/// anywhere. It runs when the person asks for it and at no other time.
enum PeopleImporter {
    /// Folders under Application Support, and the name each browser goes by.
    private static let browsers: [(folder: String, name: String)] = [
        ("Google/Chrome", "Chrome"), ("Google/Chrome Beta", "Chrome Beta"),
        ("BraveSoftware/Brave-Browser", "Brave"), ("Microsoft Edge", "Edge"), ("Arc/User Data", "Arc"),
        ("Vivaldi", "Vivaldi"), ("Chromium", "Chromium"), ("com.operasoftware.Opera", "Opera"),
    ]

    /// Every history file found, and the browsers whose folder macOS refused
    /// to open. A browser that isn't installed is neither.
    static func historyFiles() -> (files: [(file: URL, browser: String)], refused: [String]) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var files: [(file: URL, browser: String)] = []
        var refused: [String] = []
        for browser in browsers {
            let root = support.appendingPathComponent(browser.folder, isDirectory: true)
            let profiles: [String]
            do {
                profiles = try FileManager.default.contentsOfDirectory(atPath: root.path)
            } catch {
                if isRefusal(error) { refused.append(browser.name) }
                continue
            }
            let candidates = [root] + profiles
                .filter { $0 == "Default" || $0.hasPrefix("Profile ") }
                .map { root.appendingPathComponent($0, isDirectory: true) }
            for folder in candidates {
                let history = folder.appendingPathComponent("History")
                if FileManager.default.fileExists(atPath: history.path) { files.append((history, browser.name)) }
            }
        }
        return (files, refused)
    }

    /// Reads every history file found. Call off the main thread.
    static func run() -> (people: [Person], filesRead: Int, refused: [String]) {
        var entries: [(url: String, title: String, visits: Int)] = []
        let found = historyFiles()
        var refused = found.refused
        var read = 0
        for (file, browser) in found.files {
            // The browser keeps its file locked while it runs. A copy isn't.
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("focusguard-history-\(UUID().uuidString).sqlite")
            defer { try? FileManager.default.removeItem(at: copy) }
            do {
                try FileManager.default.copyItem(at: file, to: copy)
            } catch {
                if isRefusal(error), !refused.contains(browser) { refused.append(browser) }
                continue
            }
            read += 1
            entries += profilePages(in: copy)
        }
        return (XProfilePage.people(from: entries), read, refused)
    }

    /// A refusal by macOS, as opposed to a folder that isn't there. From
    /// macOS 27 it comes back as a permission error, with no prompt.
    static func isRefusal(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoPermissionError { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(EPERM) || error.code == Int(EACCES) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? Error { return isRefusal(underlying) }
        return false
    }

    /// The Full Disk Access list in System Settings.
    static let fullDiskAccessSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    private static func profilePages(in file: URL) -> [(url: String, title: String, visits: Int)] {
        var database: OpaquePointer?
        guard sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(database)
            return []
        }
        defer { sqlite3_close(database) }
        let query = """
            SELECT url, title, visit_count FROM urls
            WHERE title LIKE '%(@%'
              AND (url LIKE 'https://x.com/%' OR url LIKE 'https://twitter.com/%'
                OR url LIKE 'https://www.x.com/%' OR url LIKE 'https://www.twitter.com/%'
                OR url LIKE 'https://mobile.x.com/%' OR url LIKE 'https://mobile.twitter.com/%')
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var rows: [(url: String, title: String, visits: Int)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let url = sqlite3_column_text(statement, 0), let title = sqlite3_column_text(statement, 1) else { continue }
            rows.append((String(cString: url), String(cString: title), Int(sqlite3_column_int64(statement, 2))))
        }
        return rows
    }
}
