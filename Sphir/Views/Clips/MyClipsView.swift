//
//  MyClipsView.swift
//  Sphir
//
//  My clips (odd/tasks/clips.md S3, S5): what was shared into Sphir without a
//  collection. Each clip shows when it deletes itself; tapping one opens it.
//

import SwiftUI

struct MyClipsView: View {
    @EnvironmentObject private var appStore: AppStore
    @State private var openClip: Card?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Clips are deleted automatically after 30 days unless you save them to a collection.")
                .font(SphirFont.body(13))
                .foregroundColor(SphirColor.mutedText)
                .accessibilityIdentifier("myClipsNote")

            if appStore.clips.isEmpty {
                EmptyStateView(icon: "paperclip", title: "No clips yet",
                               message: "Content you share to Sphir from other apps lands here.")
                    .padding(.top, 24)
            } else {
                ForEach(appStore.clips) { clip in
                    Button { openClip = clip } label: { ClipRowView(clip: clip) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("clipRow_\(clip.serverID ?? clip.title)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await appStore.loadClips() }
        .sheet(item: $openClip) { clip in
            ClipDetailView(clip: clip, store: appStore)
        }
    }
}

/// Image, title and sunset ("Deletes in N days") of one clip; past 80% of its
/// life the sunset becomes a warning, past 95% a stronger one.
struct ClipRowView: View {
    let clip: Card
    var now = Date()

    var body: some View {
        HStack(spacing: 12) {
            ClipImage(url: clip.imageURL, type: clip.cardType)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                Text(clip.title)
                    .font(SphirFont.body(15, weight: .semibold))
                    .foregroundColor(SphirColor.textPrimary)
                    .lineLimit(2)
                if !clip.site.isEmpty {
                    Text(clip.site)
                        .font(SphirFont.body(12))
                        .foregroundColor(SphirColor.mutedText)
                        .lineLimit(1)
                }
                if let expires = clip.clipExpiresAt {
                    ClipSunsetLabel(expiresAt: expires, now: now)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(SphirColor.mutedText)
                .accessibilityHidden(true)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

struct ClipSunsetLabel: View {
    let expiresAt: Date
    var now = Date()

    var body: some View {
        let level = ClipLifetime.warningLevel(expiresAt: expiresAt, now: now)
        let text = ClipLifetime.sunsetLabel(daysLeft: ClipLifetime.daysLeft(expiresAt: expiresAt, now: now))
        Label {
            Text(text)
        } icon: {
            Image(systemName: level == .none ? "clock" : "exclamationmark.triangle.fill")
        }
        .font(SphirFont.body(12, weight: level == .none ? .regular : .semibold))
        .foregroundColor(level == .urgent ? .red : level == .warning ? .orange : SphirColor.mutedText)
        .accessibilityIdentifier("clipSunset")
    }
}

struct ClipImage: View {
    let url: String?
    let type: CardType

    var body: some View {
        ZStack {
            SphirColor.taupe.opacity(0.12)
            if let url, let link = URL(string: url) {
                AsyncImage(url: link) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { icon }
                }
            } else {
                icon
            }
        }
    }

    private var icon: some View {
        Image(systemName: type.iconName).font(.system(size: 18)).foregroundColor(SphirColor.taupe)
    }
}
