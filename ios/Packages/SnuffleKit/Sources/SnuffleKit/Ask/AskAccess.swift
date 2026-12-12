import CryptoKit
import Foundation

/// What the phone could read for a question. A local checkpoint keeps a digest for each grant, never account or
/// resource ids. Card numbers, names and layout may change without invalidating a conversation.
public struct AskAccess: Codable, Hashable, Sendable {
    private var grants: Set<Data> = []

    public init(projects: [Project]) {
        for project in projects {
            let id = project.id.uuidString
            insert([id])
            for link in project.links {
                insert([id, link.connector.rawValue, link.connectionId?.uuidString ?? "", link.resourceId])
            }
        }
    }

    public func includes(_ previous: AskAccess) -> Bool {
        grants.isSuperset(of: previous.grants)
    }

    /// The conversation index keeps one fixed-size stamp per turn. The detailed grants live only in its thread.
    public var stamp: Data {
        var hash = SHA256()
        for grant in grants.sorted(by: { $0.lexicographicallyPrecedes($1) }) { hash.update(data: grant) }
        return Data(hash.finalize())
    }

    /// Standalone callers such as AskEval have only the model's short ids and source names. The app always supplies
    /// its full local scope. A checkpoint from before access checks has neither stamp and cannot be reused.
    static func inferred(from context: String) -> AskAccess {
        let projects = JSONValue.parse(context)?["projects"]?.items ?? []
        var access = AskAccess(projects: [])
        for project in projects {
            access.insert([project["id"]?.string ?? ""] + (project["sources"]?.items?.compactMap(\.string) ?? []))
        }
        return access
    }

    private mutating func insert(_ fields: [String]) {
        let text = AskJSON.array(fields.map(AskJSON.string)).text
        grants.insert(Data(SHA256.hash(data: Data(text.utf8))))
    }
}
