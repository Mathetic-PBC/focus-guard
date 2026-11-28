import Foundation

/// A large set of host names, answered by set lookup, never a scan.
///
/// The Adult category's list runs to tens of thousands of hosts and is asked
/// about every tab. Walking the list for each tab would be slow; walking the
/// tab's own host up through its parent domains takes a few steps at most,
/// each one a hash lookup.
public struct HostSet: Sendable {
    private let hosts: Set<String>

    /// One host per line. Blank lines and lines starting with "#" are skipped,
    /// and so is anything without a dot, since a bare top-level label would
    /// otherwise match every site under it.
    public init<S: Sequence>(lines: S) where S.Element: StringProtocol {
        var hosts = Set<String>()
        for line in lines {
            if let host = HostSet.entry(line) { hosts.insert(host) }
        }
        self.hosts = hosts
    }

    /// Reads a list such as App/Resources/adult-hosts.txt.
    public init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url)
        let lines = data.split(separator: UInt8(ascii: "\n")).map { String(decoding: $0, as: UTF8.self) }
        self.init(lines: lines)
    }

    public var count: Int { hosts.count }

    /// True for a listed host and for any subdomain of one. "www." is ignored.
    /// A bare top-level label ("com") never matches, and neither does a parent
    /// of a listed host: listing a.example.com says nothing about example.com.
    public func contains(host: String) -> Bool {
        var name = host.lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        if name.hasPrefix("www.") { name.removeFirst(4) }

        var rest = Substring(name)
        while let dot = rest.firstIndex(of: ".") {
            if hosts.contains(String(rest)) { return true }
            rest = rest[rest.index(after: dot)...]
        }
        return false
    }

    /// The same question for a page address. Anything that is not an http or
    /// https page (browser pages, local files, blank tabs) is never listed.
    public func contains(address: String) -> Bool {
        guard let page = WebAddress(address) else { return false }
        return contains(host: page.host)
    }

    /// A line as it is stored, or nil when it is not a host.
    private static func entry<S: StringProtocol>(_ line: S) -> String? {
        var host = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty, !host.hasPrefix("#") else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        guard host.contains("."), !host.hasPrefix("."), !host.contains(" ") else { return nil }
        return host
    }
}

/// The parts of a web page's address that the Adult category reads: the host
/// (lowercased, without "www." or a trailing dot), the path, and the query
/// with "+" and percent-escapes decoded. Nil for anything that is not http(s).
struct WebAddress {
    let host: String
    /// The path, percent-decoded, without trailing slashes ("" for the root).
    let path: String
    /// The path's non-empty segments, so "/r/aww/" is ["r", "aww"].
    let segments: [String]
    let query: [(name: String, value: String)]

    init?(_ address: String) {
        guard let components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              var host = components.host?.lowercased(), !host.isEmpty
        else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        self.host = host

        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        self.path = path
        segments = path.split(separator: "/").map(String.init)

        query = (components.percentEncodedQuery ?? "")
            .split(separator: "&")
            .map { pair in
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = WebAddress.decode(parts[0])
                let value = parts.count > 1 ? WebAddress.decode(parts[1]) : ""
                return (name, value)
            }
    }

    /// The first value given for a query name, if the name appears at all.
    func value(_ name: String) -> String? {
        query.first { $0.name == name }?.value
    }

    /// True when the host is `domain` or a subdomain of it.
    func isOn(_ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    /// Form encoding: "+" is a space, then percent-escapes. A malformed escape
    /// leaves the text as it was rather than dropping it.
    private static func decode(_ raw: Substring) -> String {
        let spaced = raw.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }
}
