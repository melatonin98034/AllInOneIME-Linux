import Foundation

/// An engine that owes a failed schema selection a retry, as the bridge
/// settles it ahead of the next key (`SessionBridge.settleSchemaSelectionRetry`):
/// the tests' stand-in answers it as `RimeEngine` does.
protocol SchemaSelectionRetrying: AnyObject {
    var selectionOwed: Bool { get }
}

/// The retries a failed schema selection is owed (`RimeEngine.selectSchema`):
/// the core asks once and latches the answer, so this engine invalidates
/// itself to be asked again — a few times for the same schema in the same
/// librime generation, which covers an ask that raced the follow's write
/// and deployment or a redeploy dropping the session under it, and no
/// more, so a scheme whose data truly isn't installed stands (typed as
/// before, said in the field) instead of invalidating the engine on every
/// key. A new generation (a redeploy, which is what compiles a scheme
/// picked meanwhile) owes the ask again however often it failed before it.
/// The bridge settles the retries in one go ahead of a key, so the fresh
/// engine each invalidation makes never resets the field's language
/// under the user's typing (`SessionBridge.settleSchemaSelectionRetry`).
struct SchemaSelectionRetry: Equatable {
    /// Retries after the first failed ask, per schema per generation.
    static let retryLimit = 3

    private(set) var failedSchema: String?
    private(set) var failedGeneration: Int?
    private(set) var failures = 0

    /// A selection's outcome recorded; whether a retry is owed for it now.
    /// A success (or the schema already in use, `reset`) owes nothing and
    /// forgets the failures; a failure of another schema, or in another
    /// generation, starts its own count.
    @discardableResult
    mutating func record(schema: String, generation: Int, selected: Bool) -> Bool {
        if selected {
            reset()
            return false
        }
        if failedSchema == schema, failedGeneration == generation {
            failures += 1
        } else {
            failedSchema = schema
            failedGeneration = generation
            failures = 1
        }
        return owed(generation: generation)
    }

    /// Whether the failed selection is owed another ask in `generation`:
    /// within the retry limit, or a redeploy has landed since it failed.
    func owed(generation: Int) -> Bool {
        guard failedSchema != nil else { return false }
        return failures <= Self.retryLimit || generation != failedGeneration
    }

    mutating func reset() {
        failedSchema = nil
        failedGeneration = nil
        failures = 0
    }
}
