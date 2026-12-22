import Foundation

/// The Achievements screen's filters (LB/RB).
public enum AchievementFilter: CaseIterable, Sendable {
    case all, unlocked, locked
}

/// The order of the screen's list (Y), inside the filter. Default: unlocked newest first, then locked most
/// common first. By rarity, the achievements whose rarity is unknown come last; ties keep the default order.
public enum AchievementOrder: CaseIterable, Sendable {
    case `default`, rarest, commonest
}

/// One achievement as the card and the screen show it. A hidden achievement still locked is masked.
public struct AchievementRow: Equatable, Identifiable, Sendable {
    /// Steam's API name.
    public let id: String
    public let name: String
    public let description: String
    /// The color icon once unlocked, the gray one while locked.
    public let icon: String?
    public let unlockedAt: Date?
    /// Share of Steam's players who have it, 0–100; nil while unknown.
    public let percent: Double?
    public let isMasked: Bool

    /// Its crystal from its rarity; nil while the rarity is unknown.
    public var tier: AchievementTier? { AchievementTier.forPercent(percent) }
}

/// The immutable data shared by the achievement screen and its input model for one filter/order.
public final class AchievementScreenProjection: Sendable {
    public static let recentLimit = 12
    public let rows: [AchievementRow]
    public let recent: [String]
    public let tierCounts: [AchievementTier: TierCount]
    public let hasRarity: Bool

    fileprivate init(rows: [AchievementRow], recent: [String],
                     tierCounts: [AchievementTier: TierCount], hasRarity: Bool) {
        self.rows = rows
        self.recent = recent
        self.tierCounts = tierCounts
        self.hasRarity = hasRarity
    }
}

/// One bounded, synchronized entry owned by a particular immutable summary revision.
/// A copied summary shares this memo, but a newly read summary always gets a fresh one.
private final class AchievementScreenProjectionCache: @unchecked Sendable {
    private let lock = NSLock()
    private var active: (filter: AchievementFilter, order: AchievementOrder, projection: AchievementScreenProjection)?

    func get(filter: AchievementFilter, order: AchievementOrder,
             make: () -> AchievementScreenProjection) -> AchievementScreenProjection {
        lock.lock()
        defer { lock.unlock() }
        if let active, active.filter == filter, active.order == order {
            return active.projection
        }
        let projection = make()
        active = (filter, order, projection)
        return projection
    }
}

/// A game's achievements for the page's card and the Achievements screen, from `SteamAchievementReader` and
/// Steam's public rarity. Pure: the views only render it.
public struct AchievementSummary: Equatable, Sendable {
    public let total: Int
    public let unlocked: Int
    private let unlockedRows: [AchievementRow]
    private let lockedRows: [AchievementRow]
    private let screenCache = AchievementScreenProjectionCache()

    public init(achievements: [SteamAchievement], percents: [String: Double]) {
        let rows = achievements.enumerated().map { index, achievement in
            (index, Self.row(achievement, percent: percents[achievement.apiName]))
        }
        total = achievements.count
        unlockedRows = rows.filter { $0.1.unlockedAt != nil }
            .sorted { ($0.1.unlockedAt!, -$0.0) > ($1.1.unlockedAt!, -$1.0) }.map(\.1)
        unlocked = unlockedRows.count
        // Most common first; unknown rarity after, in Steam's order.
        lockedRows = rows.filter { $0.1.unlockedAt == nil }
            .sorted { Self.commoner($0.1.percent, $0.0, than: $1.1.percent, $1.0) }.map(\.1)
    }

    /// Memoization is not part of the summary's value or refresh identity.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.total == rhs.total && lhs.unlocked == rhs.unlocked &&
            lhs.unlockedRows == rhs.unlockedRows && lhs.lockedRows == rhs.lockedRows
    }

    /// Reuse one active projection across focus moves. Filter/order changes replace the entry;
    /// new unlocks, rarity or localized rows construct a new summary and cannot reuse stale rows.
    public func screenProjection(_ filter: AchievementFilter, order: AchievementOrder = .default) -> AchievementScreenProjection {
        screenCache.get(filter: filter, order: order) {
            AchievementScreenProjection(
                rows: rows(filter, order: order),
                recent: recentUnlockedIcons(limit: AchievementScreenProjection.recentLimit),
                tierCounts: tierCounts,
                hasRarity: hasRarity
            )
        }
    }

    /// Counts for the filter pills do not need an allocated or ordered array.
    public func count(_ filter: AchievementFilter) -> Int {
        switch filter {
        case .all: return total
        case .unlocked: return unlocked
        case .locked: return total - unlocked
        }
    }

    /// Every achievement unlocked, which earns Arcane; never without achievements.
    public var isComplete: Bool { total > 0 && unlocked == total }

    /// Rounded to a whole percent; 0 without achievements.
    public var percentComplete: Int {
        total > 0 ? Int((Double(unlocked) * 100 / Double(total)).rounded()) : 0
    }

    /// The last three unlocked with an icon, newest first; before any unlock, the first three locked ones in gray.
    /// Rows, not file names: the card shows a secret among them locked (`AchievementRow.isMasked`).
    public var recentIcons: [AchievementRow] {
        Array((unlockedRows.isEmpty ? lockedRows : unlockedRows).filter { $0.icon != nil }.prefix(3))
    }

    /// Unlocked and total per tier. Arcane is one per game, lit when everything is unlocked (0/0 without
    /// achievements); the others count the achievements whose rarity is known.
    public var tierCounts: [AchievementTier: TierCount] {
        var counts: [AchievementTier: TierCount] = [
            .arcane: TierCount(unlocked: isComplete ? 1 : 0, total: total > 0 ? 1 : 0),
        ]
        for tier in [AchievementTier.gold, .silver, .bronze] {
            counts[tier] = TierCount(unlocked: unlockedRows.filter { $0.tier == tier }.count,
                                     total: (unlockedRows + lockedRows).filter { $0.tier == tier }.count)
        }
        return counts
    }

    /// The best crystal earned, for the page's card: Arcane with everything unlocked, otherwise the rarest tier
    /// among the unlocked achievements; nil with nothing unlocked or while their rarity is unknown.
    public var bestTier: AchievementTier? {
        if isComplete { return .arcane }
        let earned = Set(unlockedRows.compactMap(\.tier))
        return AchievementTier.allCases.first { earned.contains($0) }
    }

    /// Whether Steam's rarity has arrived for any achievement.
    public var hasRarity: Bool { (unlockedRows + lockedRows).contains { $0.percent != nil } }

    /// When the newest unlock happened.
    public var lastUnlockedAt: Date? { unlockedRows.first?.unlockedAt }

    /// The Achievements screen's Recently unlocked strip: the newest unlocked icons first, at most `limit`;
    /// none before the first unlock.
    public func recentUnlockedIcons(limit: Int) -> [String] {
        Array(unlockedRows.compactMap(\.icon).prefix(limit))
    }

    public func rows(_ filter: AchievementFilter, order: AchievementOrder = .default) -> [AchievementRow] {
        let rows: [AchievementRow]
        switch filter {
        case .all: rows = unlockedRows + lockedRows
        case .unlocked: rows = unlockedRows
        case .locked: rows = lockedRows
        }
        guard order != .default else { return rows }
        let rarestFirst = order == .rarest
        // The default position breaks ties, so a re-read never shuffles them.
        let known: [(position: Int, percent: Double, row: AchievementRow)] = rows.enumerated().compactMap { item in
            item.element.percent.map { (item.offset, $0, item.element) }
        }
        let sorted = known.sorted { a, b in
            if a.percent == b.percent { return a.position < b.position }
            return rarestFirst ? a.percent < b.percent : a.percent > b.percent
        }
        return sorted.map(\.row) + rows.filter { $0.percent == nil }
    }

    private static func commoner(_ a: Double?, _ ai: Int, than b: Double?, _ bi: Int) -> Bool {
        switch (a, b) {
        case let (a?, b?): return a != b ? a > b : ai < bi
        case (.some, nil): return true
        case (nil, .some): return false
        case (nil, nil): return ai < bi
        }
    }

    private static func row(_ achievement: SteamAchievement, percent: Double?) -> AchievementRow {
        let unlocked = achievement.unlockedAt != nil
        let masked = !unlocked && achievement.hidden
        return AchievementRow(
            id: achievement.apiName,
            name: masked ? L10n.text("Hidden achievement") : achievement.name,
            description: masked ? L10n.text("Keep playing to reveal it.") : achievement.description,
            // A masked row never falls back to the color icon: it would give the secret away.
            icon: unlocked ? (achievement.icon ?? achievement.grayIcon)
                : masked ? achievement.grayIcon : (achievement.grayIcon ?? achievement.icon),
            unlockedAt: achievement.unlockedAt,
            percent: percent,
            isMasked: masked)
    }
}
