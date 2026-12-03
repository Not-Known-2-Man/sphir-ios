//
//  ClipDetailView.swift
//  Sphir
//
//  The expanded clip (odd/tasks/clips.md S5, S6; Alissa's mockup, panels 2-3):
//  tapping a clip in My clips opens the Sphir Clip screen with that clip, to
//  review and edit it and pick its collections. "Save to collection(s)" turns
//  it into a regular card, "Back" leaves it in My clips, "Delete clip" deletes
//  it now.
//

import SwiftUI

struct ClipDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ClipFlowModel

    init(clip: Card, store: AppStore) {
        _model = StateObject(wrappedValue: ClipFlowModel(
            content: SharedContent(urlString: clip.content),
            sharedCollections: AppStore.sharedCollections(from: store.collections),
            inApp: true,
            queue: { _ in UUID() },
            createCollection: { name in
                let created = await store.addCollectionAwaitingServer(name: name)
                return ClipCollection(name: created.name, serverID: created.serverID, localID: created.id)
            },
            promoting: clip,
            promoteClip: { edited, imageChanged, folderIDs in
                await store.saveClip(clip, edited: edited, imageChanged: imageChanged, folderServerIDs: folderIDs)
            },
            deleteClip: { await store.deleteClip(clip) }))
    }

    var body: some View {
        ClipFlowView(
            model: model,
            onCrop: nil,
            onView: { _ in dismiss() },
            onViewCollection: { _ in dismiss() },
            onClipAnother: { dismiss() },
            onDismiss: { dismiss() },
            onCancel: { dismiss() }
        )
        .onChange(of: model.closed) { _, closed in
            if closed { dismiss() }
        }
    }
}
