import Foundation

/// Something 问问 may propose doing with an item a result listed, which only the person's tap does: the reply it
/// drafted to a review now, an issue to file later. The model fills in the fields; the app shows the proposal on the
/// item's card under the answer, `confirm` on its button, and performs it there (for a reply: the editor, with the
/// draft, to change and publish). Tools never change anything outside the phone; a scheduled task's answer and the
/// brief propose nothing.
public struct ActionSpec: Sendable, Identifiable {
    /// Its name; never changes once shipped.
    public let name: String
    /// The kind of item it acts on, which the answer names by "rN.k".
    public let subject: AskItems.Kind
    /// What the model fills in, each cut to its length.
    public let fields: [Field]
    /// The confirm button's words.
    public let confirm: @Sendable () -> String

    public var id: String { name }

    public struct Field: Sendable {
        public let name: String
        public let maxLength: Int
    }

    public func field(_ name: String) -> Field? { fields.first { $0.name == name } }
}

/// An action an answer proposes: which, on which item (its id once checked), with what.
public struct AskProposal: Hashable, Sendable {
    public var action: String
    public var item: String
    public var fields: [String: String]

    public var spec: ActionSpec? { AskActions[action] }
}

/// Every action an answer may propose.
public enum AskActions {
    /// A reply to a store review, in its language, the length Google Play takes: the person edits and publishes it.
    public static let reviewReply = ActionSpec(
        name: "review_reply",
        subject: .review,
        fields: [ActionSpec.Field(name: "reply", maxLength: 350)],
        confirm: { String(localized: "用这段回复", bundle: .module, comment: "The button under a review Ask drafted a reply to: opens the reply with the draft, to edit and publish.") }
    )

    public static let all: [ActionSpec] = [reviewReply]

    public static subscript(name: String) -> ActionSpec? { all.first { $0.name == name } }
}

extension AskAnswer {
    /// What the answer proposes doing, in its order: a reply for each review it drafted one for.
    public var proposals: [AskProposal] {
        reviews.compactMap { pick in
            pick.reply.map { AskProposal(action: AskActions.reviewReply.name, item: pick.review, fields: ["reply": $0]) }
        }
    }
}
