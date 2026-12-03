//
//  ClipLifetime.swift
//  Sphir
//
//  A temporary clip lives 30 days (odd/tasks/clips.md S2). Past 80% of that
//  (6 days left) My clips warns; past 95% (1.5 days left) it warns more
//  strongly (S3, in-app only).
//

import Foundation

enum ClipLifetime {
    static let lifetime: TimeInterval = 30 * 86_400

    enum WarningLevel: Equatable {
        case none, warning, urgent
    }

    static func warningLevel(expiresAt: Date, now: Date = Date()) -> WarningLevel {
        let left = expiresAt.timeIntervalSince(now)
        if left <= lifetime * 0.05 { return .urgent }
        if left <= lifetime * 0.20 { return .warning }
        return .none
    }

    /// Whole days left, rounded up; 0 once expired.
    static func daysLeft(expiresAt: Date, now: Date = Date()) -> Int {
        let left = expiresAt.timeIntervalSince(now)
        return left <= 0 ? 0 : Int((left / 86_400).rounded(.up))
    }

    /// "Deletes in 6 days" / "Deletes in 1 day" / "Deletes today".
    static func sunsetLabel(daysLeft: Int) -> String {
        daysLeft <= 0 ? String(localized: "Deletes today") : String(localized: "Deletes in \(daysLeft) days")
    }
}
