import Foundation

/// A tab that is waiting for the model. A search or Reddit page is not shown
/// until the model has read it: the tab is sent to a local page that says
/// so, and that page's address carries the address the tab came from, so
/// that it can be sent back, or to the block page, once there is a verdict.
///
/// Without this the order was the wrong way round: the results were on
/// screen for the seconds the model took, long enough to play the game in
/// them or to click through to a site that is on no list.
public enum HeldPage {
    /// Only letters, digits and these survive unescaped, so the held address
    /// can't be cut short by a character that means something in a fragment.
    private static let plain = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// The address to park a tab at: the holding page, with the page being
    /// held in its fragment.
    public static func address(holdPage: URL, original: String) -> String {
        let escaped = original.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
        return holdPage.absoluteString + "#" + escaped
    }

    /// True when `address` is the holding page, with or without anything
    /// after it. A browser may write the space in the folder's name as it
    /// is or escaped; both are the same file.
    public static func isHoldPage(_ address: String, holdPage: URL) -> Bool {
        let page = address.firstIndex(of: "#").map { String(address[..<$0]) } ?? address
        guard page.lowercased().hasPrefix("file:") else { return false }
        let path = page.dropFirst(5).drop(while: { $0 == "/" })
        let written = "/" + (String(path).removingPercentEncoding ?? String(path))
        return written == holdPage.path
    }

    /// The page a parked tab came from, or nil when `address` is not the
    /// holding page or carries nothing that could be gone back to. Only a web
    /// address is ever returned: a tab is never sent anywhere else from here.
    public static func original(from address: String, holdPage: URL) -> String? {
        guard let mark = address.firstIndex(of: "#"), isHoldPage(address, holdPage: holdPage) else { return nil }
        let fragment = String(address[address.index(after: mark)...])
        guard let original = fragment.removingPercentEncoding,
              let scheme = URLComponents(string: original)?.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return original
    }
}
