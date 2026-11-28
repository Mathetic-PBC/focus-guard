// TEMPORARY: stand-ins for types being written in parallel branches. Deleted at merge.
import Foundation
public struct ClassifierSettings: Codable, Equatable, Sendable {
    public var endpoint = "http://localhost:11434"; public var model = "gemma4:e4b"; public var threshold = 85
    public var notAllowed = "x"; public var allowed = "y"
    public init() {}
}
