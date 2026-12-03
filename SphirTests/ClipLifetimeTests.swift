//
//  ClipLifetimeTests.swift
//  SphirTests
//
//  S3: a clip lives 30 days; past 80% of that (6 days left) it warns, past
//  95% (1.5 days left) it warns more strongly.
//

import Testing
import Foundation
@testable import Sphir

struct ClipLifetimeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func expires(in seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    @Test func lifetimeIsThirtyDays() {
        #expect(ClipLifetime.lifetime == 30 * day)
    }

    @Test func noWarningBeforeEightyPercent() {
        #expect(ClipLifetime.warningLevel(expiresAt: expires(in: 30 * day), now: now) == .none)
        #expect(ClipLifetime.warningLevel(expiresAt: expires(in: 6 * day + 1), now: now) == .none)
    }

    @Test func warningFromEightyPercent() {
        #expect(ClipLifetime.warningLevel(expiresAt: expires(in: 6 * day), now: now) == .warning)
        #expect(ClipLifetime.warningLevel(expiresAt: expires(in: 1.5 * day + 1), now: now) == .warning)
    }

    @Test func urgentFromNinetyFivePercent() {
        #expect(ClipLifetime.warningLevel(expiresAt: expires(in: 1.5 * day), now: now) == .urgent)
        #expect(ClipLifetime.warningLevel(expiresAt: expires(in: 60), now: now) == .urgent)
        #expect(ClipLifetime.warningLevel(expiresAt: expires(in: -60), now: now) == .urgent)
    }

    @Test func daysLeftRoundsUpAndNeverGoesNegative() {
        #expect(ClipLifetime.daysLeft(expiresAt: expires(in: 30 * day), now: now) == 30)
        #expect(ClipLifetime.daysLeft(expiresAt: expires(in: 6 * day), now: now) == 6)
        #expect(ClipLifetime.daysLeft(expiresAt: expires(in: 5.2 * day), now: now) == 6)
        #expect(ClipLifetime.daysLeft(expiresAt: expires(in: 0.3 * day), now: now) == 1)
        #expect(ClipLifetime.daysLeft(expiresAt: expires(in: 0), now: now) == 0)
        #expect(ClipLifetime.daysLeft(expiresAt: expires(in: -day), now: now) == 0)
    }

    @Test func sunsetLabel() {
        #expect(ClipLifetime.sunsetLabel(daysLeft: 12) == "Deletes in 12 days")
        #expect(ClipLifetime.sunsetLabel(daysLeft: 1) == "Deletes in 1 day")
        #expect(ClipLifetime.sunsetLabel(daysLeft: 0) == "Deletes today")
    }
}
