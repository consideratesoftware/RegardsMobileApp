import Foundation

/// Every table at once (TF-15, §10 item 7): Export my data reads it, and
/// Delete everything erases it. The other repositories read decoded rows of
/// one table each, so this is the only seam that sees every table.
public protocol AppDataRepository: Sendable {
    /// A JSON object `{"exportedAt", "schema", "tables"}`. `tables` maps each
    /// table name to its rows. The GRDB backend exports the stored values of
    /// every user table, so a corrupt row and a later table are exported too.
    func exportJSON(exportedAt: Date) async throws -> Data

    /// Leaves every table as a fresh database holds it, except 3 UserProfile
    /// values: `trialStartedAt`, `entitlementTier` and `entitlementRefreshedAt`
    /// stay, so a trial that ended stays ended. A throw changes nothing.
    func eraseAll() async throws
}
