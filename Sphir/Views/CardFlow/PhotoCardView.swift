//
//  PhotoCardView.swift
//  Sphir
//
//  Photos / Camera flow: pick a photo (or capture one), read its EXIF
//  metadata (date, camera) and its text, auto-fill an editable card
//  (with AI when possible), and save it to a collection.
//

import SwiftUI

struct PhotoCardView: View {
    @EnvironmentObject private var flow: CardFlowCoordinator
    @EnvironmentObject private var appStore: AppStore

    @State private var image: UIImage?
    @State private var imageData: Data?
    @State private var title: String = ""
    @State private var content: String = ""
    @State private var showPhotoPicker = false
    @State private var showCamera = false
    @State private var cameraUnavailable = false
    @State private var showSuccess = false
    @State private var selectedCollectionID: UUID?
    @State private var contentKind: ContentKind?
    @State private var didStart = false
    /// True once the user touches the kind picker, so the AI answer no longer changes it.
    @State private var userPickedKind = false
    /// Same for the collection picker.
    @State private var userPickedCollection = false
    @State private var isAILoading = false
    /// What the app wrote by itself, so a card saved early is completed later.
    @State private var draft: PendingPhoto?
    @State private var recognition: Task<Void, Never>?
    @State private var showAILabel = false
    /// The AI was asked and gave no useful answer.
    @State private var aiMissed = false
    /// Waiting for the user to answer the AI question.
    @State private var pendingAI: AIRequest?
    @AppStorage(AIConsent.key, store: AIConsent.store) private var aiConsent: AIConsent?

    private var isCamera: Bool { flow.selectedSource == .camera }

    private var navTitle: String { isCamera ? "Take Photo" : "Photo" }

    private var selectedCollection: Collection? {
        appStore.collections.first { $0.id == selectedCollectionID }
    }

    private var canSave: Bool {
        image != nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            SphirColor.background.ignoresSafeArea()

            VStack(spacing: 0) {
                navBar

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        syncStrip
                        imagePreview

                        if cameraUnavailable {
                            unavailableNotice
                        } else if image != nil {
                            if let pendingAI {
                                AIConsentCard { consent in
                                    aiConsent = consent
                                    self.pendingAI = nil
                                    if consent.allowsAI {
                                        recognition = Task { await enrichWithAI(pendingAI) }
                                    }
                                }
                            }
                            PhotoAIStatus(isLoading: isAILoading, isFilled: showAILabel, isMissed: aiMissed)
                            formField(label: "Title") {
                                TextField("Card title", text: $title)
                                    .textFieldStyle(.plain)
                            }
                            formField(label: "Details") {
                                TextField("Add details…", text: $content, axis: .vertical)
                                    .textFieldStyle(.plain)
                                    .lineLimit(3...10)
                            }
                            ContentKindPicker(kind: Binding(
                                get: { contentKind },
                                set: { contentKind = $0; userPickedKind = true }
                            ))

                            collectionPicker
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 24)
                }

                doneButton
            }
        }
        .overlay {
            if showSuccess {
                SuccessView(
                    onAddAnother: {
                        showSuccess = false
                        flow.addAnother()
                    },
                    onDismissAll: {
                        showSuccess = false
                        flow.dismissAll()
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showSuccess)
        .sheet(isPresented: $showPhotoPicker) {
            PhotoPicker(onPick: handlePhotoData, onCancel: cancelPicker)
                .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker(onCapture: handleCapture, onCancel: cancelPicker)
                .ignoresSafeArea()
        }
        .onAppear(perform: start)
    }

    // MARK: - Lifecycle

    private func start() {
        guard !didStart else { return }
        didStart = true
        selectedCollectionID = appStore.collections.first?.id

        if isCamera {
            if CameraPicker.isAvailable {
                showCamera = true
            } else {
                cameraUnavailable = true
            }
        } else {
            showPhotoPicker = true
        }
    }

    private func cancelPicker() {
        showPhotoPicker = false
        showCamera = false
        // Nothing chosen → return to the source list.
        if image == nil { flow.showPhotoForm = false }
    }

    // MARK: - Handling results

    private func handlePhotoData(_ data: Data) {
        showPhotoPicker = false
        guard let picked = UIImage(data: data) else {
            flow.showPhotoForm = false
            return
        }
        image = picked
        imageData = downscaledJPEG(picked)
        fill(from: picked, metadata: ExifService.metadata(from: data))
    }

    private func handleCapture(_ picked: UIImage, _ info: [UIImagePickerController.InfoKey: Any]) {
        showCamera = false
        image = picked
        imageData = downscaledJPEG(picked)
        fill(from: picked, metadata: ExifService.metadata(fromPickerInfo: info))
    }

    private func fill(from picked: UIImage, metadata: PhotoMetadata) {
        aiMissed = false
        let details = metadata.summaryLines.joined(separator: "\n")
        content = details
        if let date = metadata.dateTaken {
            title = "Photo — \(Self.titleDateFormatter.string(from: date))"
        } else {
            title = "Photo"
        }
        let defaultTitle = title
        draft = PendingPhoto(title: defaultTitle, content: details, details: details, textRead: false)
        recognition = Task { await recognize(picked, defaultTitle: defaultTitle, details: details) }
    }

    private struct AIRequest {
        let ocrText: String
        let details: String
        /// What the form held before the AI: a field the user changed since is not overwritten.
        let draftTitle: String
        let draftContent: String
    }

    /// On-device text first (it also works offline), then the AI.
    private func recognize(_ picked: UIImage, defaultTitle: String, details: String) async {
        let text = await OCRService.recognizeText(in: picked)
        guard !Task.isCancelled else { return }
        let draft = PhotoAI.photoDraft(ocrText: text, defaultTitle: defaultTitle, metadata: details)
        self.draft = PendingPhoto(title: draft.title, content: draft.content, details: details, textRead: true)
        if title == defaultTitle { title = draft.title }
        if content == details { content = draft.content }

        // Mock and signed-out sessions have no credentials: no AI call.
        guard KeychainService.hasCredentials else { return }
        let request = AIRequest(ocrText: text, details: details, draftTitle: draft.title, draftContent: draft.content)
        if aiConsent == nil {
            pendingAI = request
        } else {
            await enrichWithAI(request)
        }
    }

    private func enrichWithAI(_ request: AIRequest) async {
        guard let consent = aiConsent, consent.allowsAI else { return }
        isAILoading = true
        defer { isAILoading = false }
        let answer = await PhotoAI.answer(onSlow: {
            isAILoading = false
            aiMissed = true
        }) {
            await PhotoAI.answer(imageData: imageData, ocrText: request.ocrText, consent: consent)
        }
        guard !Task.isCancelled else { return }   // saved meanwhile: the card gets the answer
        guard var response = answer else {
            aiMissed = PhotoAI.hasSomethingToSend(imageData: imageData, ocrText: request.ocrText, consent: consent)
            return
        }
        if !response.description.isEmpty {
            response.description = PhotoAI.joined(response.description, request.details)
        }
        let merged = ScreenshotAI.merge(
            currentTitle: title,
            currentContent: content,
            ocrTitle: request.draftTitle,
            ocrContent: request.draftContent,
            currentCollectionID: selectedCollectionID,
            currentContentKind: contentKind,
            userPickedKind: userPickedKind,
            userPickedCollection: userPickedCollection,
            response: response,
            collections: appStore.collections
        )
        title = merged.title
        content = merged.content
        selectedCollectionID = merged.selectedCollectionID
        contentKind = merged.contentKind
        showAILabel = merged.showAILabel
    }

    /// Never makes the user wait: whatever is unfinished continues after saving.
    private func save() {
        recognition?.cancel()
        draft?.kindPicked = userPickedKind
        let unfinished = draft.flatMap { !showAILabel && (aiConsent?.allowsPhotos != false || !$0.textRead) ? $0 : nil }
        appStore.addPhotoCard(
            title: title,
            content: content,
            imageData: imageData,
            collectionID: selectedCollectionID,
            contentKind: contentKind,
            pending: unfinished
        )
        showSuccess = true
    }

    private func downscaledJPEG(_ image: UIImage, maxDimension: CGFloat = 1400) -> Data? {
        let longest = max(image.size.width, image.size.height)
        let target: UIImage
        if longest > maxDimension, longest > 0 {
            let scale = maxDimension / longest
            let newSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: newSize)
            target = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
        } else {
            target = image
        }
        return target.jpegData(compressionQuality: 0.8)
    }

    private static let titleDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    // MARK: - Subviews

    private var navBar: some View {
        ZStack {
            Text(navTitle)
                .font(SphirFont.body(17, weight: .semibold))
                .foregroundColor(SphirColor.textPrimary)

            HStack {
                Button {
                    flow.dismissAll()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(SphirColor.textPrimary)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(
            SphirColor.background
                .overlay(
                    Rectangle().fill(SphirColor.border).frame(height: 1),
                    alignment: .bottom
                )
        )
    }

    private var syncStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
            Text("Saved locally")
                .font(SphirFont.body(12, weight: .semibold))
        }
        .foregroundColor(SphirColor.success)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(SphirColor.success.opacity(0.12)))
    }

    @ViewBuilder
    private var imagePreview: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .frame(maxHeight: 260)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
        } else {
            RoundedRectangle(cornerRadius: 12)
                .fill(SphirColor.cardBackgroundAlt)
                .frame(height: 200)
                .overlay(
                    Image(systemName: isCamera ? "camera" : "photo")
                        .font(.system(size: 32))
                        .foregroundColor(SphirColor.lightTaupe)
                )
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
        }
    }

    private var unavailableNotice: some View {
        VStack(spacing: 6) {
            Text("Camera not available")
                .font(SphirFont.body(15, weight: .semibold))
                .foregroundColor(SphirColor.textPrimary)
            Text("This device has no camera. Try “From Photos” instead.")
                .font(SphirFont.body(13))
                .foregroundColor(SphirColor.mutedText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    @ViewBuilder
    private func formField<Content: View>(
        label: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(SphirFont.body(13, weight: .semibold))
                .foregroundColor(SphirColor.mutedText)
            content()
                .font(SphirFont.body(15))
                .foregroundColor(SphirColor.textPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
        }
    }

    private var collectionPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Collection")
                .font(SphirFont.body(13, weight: .semibold))
                .foregroundColor(SphirColor.mutedText)

            Menu {
                ForEach(appStore.collections) { collection in
                    Button {
                        selectedCollectionID = collection.id
                        userPickedCollection = true
                    } label: {
                        if collection.id == selectedCollectionID {
                            Label(collection.name, systemImage: "checkmark")
                        } else {
                            Text(collection.name)
                        }
                    }
                }
            } label: {
                HStack {
                    Text(selectedCollection?.name ?? "Select a collection")
                        .font(SphirFont.body(15))
                        .foregroundColor(selectedCollection == nil ? SphirColor.mutedText : SphirColor.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 12))
                        .foregroundColor(SphirColor.mutedText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
            }
        }
    }

    private var doneButton: some View {
        Button {
            save()
        } label: {
            Text("Save")
                .font(SphirFont.body(16, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: 22).fill(SphirColor.taupe))
        }
        .buttonStyle(.plain)
        .disabled(!canSave)
        .opacity(canSave ? 1 : 0.5)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .background(SphirColor.background)
    }
}
