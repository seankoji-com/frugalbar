import Foundation
#if canImport(SQLite3)
import SQLite3
#endif

/// Persistence for AI-platform events and the watcher state behind them.
///
/// Two tables, both additive to the schema that shipped (see
/// `HistorySchema.createTablesSQL`):
///
/// - `event`: every `AIEvent` ever recorded, keyed by its deterministic id.
///   `recordEvents` is the deduplication point — the engine hands it every
///   candidate and acts only on the ones that were actually new.
/// - `account_model`: every model each account's own model list has carried,
///   so the next poll can be diffed against it for newly selectable models.
extension QuotaHistoryStore {

    // MARK: - Events

    /// Inserts the events whose id is not already stored and returns exactly
    /// those, in the order given.
    ///
    /// The return value is the notification contract: a caller that fires a
    /// banner for every element of the returned array fires each event once,
    /// however many polls re-derive it and however often the app restarts.
    /// A replay can repair an ambiguous tracker date, but it remains the same
    /// event and is never returned to the notification caller as new.
    @discardableResult
    public func recordEvents(_ events: [AIEvent]) async throws -> [AIEvent] {
        try await ensureOpen()
        guard !events.isEmpty else { return [] }
        let rows = events

        return try await database.perform { db -> [AIEvent] in
            #if canImport(SQLite3)
            try db.beginTransaction()
            var didCommit = false
            defer { if !didCommit { try? db.rollbackTransaction() } }

            let sql = """
            INSERT OR IGNORE INTO event (
              id, kind, vendor, instance_id, title, detail, occurred_at, observed_at, source, url
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            let stmt = try db.prepare(sql: sql)
            defer { db.finalize(stmt) }
            let repair = try db.prepare(sql: """
                UPDATE event SET occurred_at = ?, observed_at = ?
                WHERE id = ? AND vendor = ? AND source = ?
                  AND kind = 'vendor_reset' AND occurred_at >= observed_at;
                """)
            defer { db.finalize(repair) }

            var inserted: [AIEvent] = []
            // Within one batch two candidates can share an id (two bars of
            // one vendor resetting at the same instant with the same label is
            // ruled out upstream, but a feed can carry a duplicate guid).
            // `sqlite3_changes` reports the second as ignored, as it should.
            for event in rows {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                try db.bindText(stmt, 1, event.id)
                try db.bindText(stmt, 2, event.kind.rawValue)
                try db.bindText(stmt, 3, event.vendorId.rawValue)
                try db.bindText(stmt, 4, event.instanceId)
                try db.bindText(stmt, 5, event.title)
                try db.bindText(stmt, 6, event.detail)
                try db.bindInt64(stmt, 7, Int64(event.occurredAt.timeIntervalSince1970))
                try db.bindInt64(stmt, 8, Int64(event.observedAt.timeIntervalSince1970))
                try db.bindText(stmt, 9, event.source.rawValue)
                try db.bindText(stmt, 10, event.url?.absoluteString)

                let status = sqlite3_step(stmt)
                guard status == SQLITE_DONE else {
                    throw HistoryDatabaseError.stepFailed(code: status, message: db.lastErrorMessage)
                }
                if db.changesInLastStatement() > 0 {
                    inserted.append(event)
                } else if event.kind == .vendorReset, case .resetTracker = event.source {
                    let landed = Int64(event.occurredAt.timeIntervalSince1970)
                    let observed = Int64(event.observedAt.timeIntervalSince1970)
                    // The old future-date clamp stored both timestamps in the
                    // same second. Require an independently earlier landed
                    // second from the same tracker before correcting the row.
                    guard landed < observed else { continue }
                    sqlite3_reset(repair)
                    try db.bindInt64(repair, 1, landed)
                    try db.bindInt64(repair, 2, observed)
                    try db.bindText(repair, 3, event.id)
                    try db.bindText(repair, 4, event.vendorId.rawValue)
                    try db.bindText(repair, 5, event.source.rawValue)
                    _ = try db.step(repair)
                }
            }

            try db.commitTransaction()
            didCommit = true
            return inserted
            #else
            return []
            #endif
        }
    }

    /// Events newest first, optionally narrowed by vendor, instance, kind, and
    /// time.
    ///
    /// `since` applies to `occurredAt`, so an event recorded late (a status
    /// page incident from last week, read today) is found by the week it
    /// belongs to.
    ///
    /// `instanceID` is a `QuotaSnapshot.id`. It narrows the vendor's events to
    /// one instance *plus the vendor's own* (`instance_id IS NULL`): a
    /// status-page incident, a news item or a model on the account's list is
    /// the vendor's, not one subscription's, and hiding it from every
    /// workspace would be the other kind of wrong. Two OpenCode Go workspaces
    /// therefore never see each other's resets or restores, and both still see
    /// the vendor's own.
    ///
    /// Rows from the retired catalog and news-feed watchers (`price_change`,
    /// and `new_model` from any source but the account's own list) are never
    /// returned. They stay on disk until retention prunes them, but filtering
    /// them here, before `limit`, is what stops a backlog of them from taking
    /// every slot of a limited query (see `AIEvent.isSurfaced`).
    public func fetchEvents(
        vendor: VendorIdentifier? = nil,
        instanceID: String? = nil,
        kinds: Set<AIEventKind>? = nil,
        since: Date? = nil,
        limit: Int? = nil
    ) async throws -> [AIEvent] {
        try await readEvents(vendor: vendor, instanceID: instanceID, kinds: kinds, since: since, limit: limit)
    }

    /// The three newest unusual resets in the past week. Filter before the
    /// limit so routine events and ambiguous legacy tracker dates take no slots.
    public func fetchResetNews(now: Date) async throws -> [AIEvent] {
        try await readEvents(
            kinds: [.vendorReset, .usageRestored, .resetCreditGranted],
            since: now.addingTimeInterval(-7 * 86_400),
            limit: 3,
            resetNewsAt: now
        )
    }

    private func readEvents(
        vendor: VendorIdentifier? = nil,
        instanceID: String? = nil,
        kinds: Set<AIEventKind>?,
        since: Date?,
        limit: Int?,
        resetNewsAt: Date? = nil
    ) async throws -> [AIEvent] {
        try await ensureOpen()

        let vendorString = vendor?.rawValue
        let kindStrings = kinds.map { $0.map(\.rawValue).sorted() }
        let sinceEpoch = since.map { Int64($0.timeIntervalSince1970) }
        let untilEpoch = resetNewsAt.map { Int64($0.timeIntervalSince1970) }
        let instanceKeys = instanceID.map { instanceKeyLookup($0) }

        return try await database.perform { db -> [AIEvent] in
            #if canImport(SQLite3)
            var conditions: [String] = [Self.retiredRowsExcluded]
            if vendorString != nil { conditions.append("vendor = ?") }
            if let instanceKeys {
                let slots = Array(repeating: "?", count: instanceKeys.count).joined(separator: ",")
                conditions.append("(instance_id IN (\(slots)) OR instance_id IS NULL)")
            }
            if instanceID?.hasPrefix(ClaudeAccount.instancePrefix) == true
                || instanceID?.hasPrefix(AntigravityAccount.instancePrefix) == true {
                // Old unbound account observations cannot be attributed to a
                // newly named subscription. Status and community events are
                // vendor-wide and still belong in every account's timeline.
                conditions.append("(instance_id IS NOT NULL OR kind IN ('vendor_reset', 'outage_started', 'outage_resolved'))")
            }
            if let kindStrings {
                // An empty kind set is a real filter that matches nothing,
                // not "no filter": a UI with every kind unticked shows nothing.
                if kindStrings.isEmpty {
                    conditions.append("0")
                } else {
                    let placeholders = Array(repeating: "?", count: kindStrings.count).joined(separator: ", ")
                    conditions.append("kind IN (\(placeholders))")
                }
            }
            if sinceEpoch != nil { conditions.append("occurred_at >= ?") }
            if untilEpoch != nil {
                conditions.append("occurred_at <= ?")
                conditions.append("""
                    ((kind = 'vendor_reset' AND source LIKE 'tracker:%' AND occurred_at < observed_at)
                     OR (kind != 'vendor_reset' AND source = 'quota-poll'))
                    """)
            }

            var sql = """
            SELECT id, kind, vendor, instance_id, title, detail, occurred_at, observed_at, source, url
            FROM event
            """
            if !conditions.isEmpty {
                sql += " WHERE " + conditions.joined(separator: " AND ")
            }
            sql += " ORDER BY occurred_at DESC, observed_at DESC, id ASC"
            if let limit, limit > 0 { sql += " LIMIT \(limit)" }
            sql += ";"

            let stmt = try db.prepare(sql: sql)
            defer { db.finalize(stmt) }

            var bindIdx: Int32 = 1
            if let vendorString {
                try db.bindText(stmt, bindIdx, vendorString)
                bindIdx += 1
            }
            if let instanceKeys {
                for key in instanceKeys {
                    try db.bindText(stmt, bindIdx, key)
                    bindIdx += 1
                }
            }
            if let kindStrings {
                for kind in kindStrings {
                    try db.bindText(stmt, bindIdx, kind)
                    bindIdx += 1
                }
            }
            if let sinceEpoch {
                try db.bindInt64(stmt, bindIdx, sinceEpoch)
                bindIdx += 1
            }
            if let untilEpoch {
                try db.bindInt64(stmt, bindIdx, untilEpoch)
            }

            var results: [AIEvent] = []
            while try db.step(stmt) {
                guard let idText = sqlite3_column_text(stmt, 0),
                      let kindText = sqlite3_column_text(stmt, 1),
                      let vendorText = sqlite3_column_text(stmt, 2),
                      let titleText = sqlite3_column_text(stmt, 4),
                      let sourceText = sqlite3_column_text(stmt, 8)
                else { continue }

                // A row written by a build with a kind, vendor, or source this
                // build does not know is skipped rather than mis-filed under
                // some default: an event of unknown kind is not a price change.
                guard let kind = AIEventKind(rawValue: String(cString: kindText)),
                      let vendorId = VendorIdentifier(rawValue: String(cString: vendorText)),
                      let source = AIEventSource(rawValue: String(cString: sourceText))
                else { continue }

                // NULL stays nil: the event is the vendor's own, not a
                // workspace's, and `fetchEvents` shows it for every instance.
                let instanceId = sqlite3_column_text(stmt, 3).map { String(cString: $0) }
                let detail = sqlite3_column_text(stmt, 5).map { String(cString: $0) }
                let occurredAt = Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 6)))
                let observedAt = Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 7)))
                let url = sqlite3_column_text(stmt, 9)
                    .map { String(cString: $0) }
                    .flatMap { URL(string: $0) }

                results.append(AIEvent(
                    id: String(cString: idText),
                    kind: kind,
                    vendorId: vendorId,
                    instanceId: instanceId,
                    title: String(cString: titleText),
                    detail: detail,
                    occurredAt: occurredAt,
                    observedAt: observedAt,
                    source: source,
                    url: url
                ))
            }
            return results
            #else
            return []
            #endif
        }
    }

    /// The SQL form of the retired-row half of `AIEvent.isSurfaced`.
    static let retiredRowsExcluded = """
    NOT (kind = '\(AIEventKind.priceChange.rawValue)' OR \
    (kind = '\(AIEventKind.newModel.rawValue)' AND source <> '\(AIEventSource.accountModels.rawValue)'))
    """

    /// Deletes events that occurred before `cutoff`. Events are small and
    /// useful for a long time, so callers prune on a far longer horizon than
    /// readings (see `AIEventEngine.eventRetentionInterval`).
    public func pruneEvents(before cutoff: Date) async throws {
        try await ensureOpen()
        let epoch = Int64(cutoff.timeIntervalSince1970)
        try await database.perform { db in
            #if canImport(SQLite3)
            let stmt = try db.prepare(sql: "DELETE FROM event WHERE occurred_at < ?;")
            defer { db.finalize(stmt) }
            try db.bindInt64(stmt, 1, epoch)
            let status = sqlite3_step(stmt)
            guard status == SQLITE_DONE else {
                throw HistoryDatabaseError.stepFailed(code: status, message: db.lastErrorMessage)
            }
            #endif
        }
    }

    // MARK: - Account models

    /// Every model ever seen on `vendor`'s own model list, keyed by model id.
    /// Rows are never deleted, so a model that drops out of one response and
    /// comes back is not announced a second time.
    public func accountModels(vendor: VendorIdentifier) async throws -> [String: AccountModelRecord] {
        try await ensureOpen()
        let vendorString = vendor.rawValue
        return try await database.perform { db -> [String: AccountModelRecord] in
            #if canImport(SQLite3)
            let stmt = try db.prepare(sql: """
            SELECT model_id, name, first_seen, last_seen FROM account_model WHERE vendor = ?;
            """)
            defer { db.finalize(stmt) }
            try db.bindText(stmt, 1, vendorString)

            var result: [String: AccountModelRecord] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let idText = sqlite3_column_text(stmt, 0) else { continue }
                let modelId = String(cString: idText)
                result[modelId] = AccountModelRecord(
                    vendorId: vendor,
                    modelId: modelId,
                    name: sqlite3_column_text(stmt, 1).map { String(cString: $0) },
                    firstSeen: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 2))),
                    lastSeen: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 3)))
                )
            }
            return result
            #else
            return [:]
            #endif
        }
    }

    /// Upserts the given records. Callers carry `firstSeen` forward for a
    /// model already known, so this is a plain replace.
    public func upsertAccountModels(_ records: [AccountModelRecord]) async throws {
        try await ensureOpen()
        guard !records.isEmpty else { return }
        let rows = records

        try await database.perform { db in
            #if canImport(SQLite3)
            try db.beginTransaction()
            var didCommit = false
            defer { if !didCommit { try? db.rollbackTransaction() } }

            let stmt = try db.prepare(sql: """
            INSERT OR REPLACE INTO account_model (vendor, model_id, name, first_seen, last_seen)
            VALUES (?, ?, ?, ?, ?);
            """)
            defer { db.finalize(stmt) }

            for row in rows {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                try db.bindText(stmt, 1, row.vendorId.rawValue)
                try db.bindText(stmt, 2, row.modelId)
                try db.bindText(stmt, 3, row.name)
                try db.bindInt64(stmt, 4, Int64(row.firstSeen.timeIntervalSince1970))
                try db.bindInt64(stmt, 5, Int64(row.lastSeen.timeIntervalSince1970))
                let status = sqlite3_step(stmt)
                guard status == SQLITE_DONE else {
                    throw HistoryDatabaseError.stepFailed(code: status, message: db.lastErrorMessage)
                }
            }

            try db.commitTransaction()
            didCommit = true
            #endif
        }
    }
}

#if canImport(SQLite3)
extension HistoryDatabase {
    /// Rows changed by the most recent INSERT/UPDATE/DELETE on this
    /// connection. Zero after an `INSERT OR IGNORE` that hit an existing key.
    func changesInLastStatement() -> Int {
        guard let handle = rawHandle else { return 0 }
        return Int(sqlite3_changes(handle))
    }
}
#endif
