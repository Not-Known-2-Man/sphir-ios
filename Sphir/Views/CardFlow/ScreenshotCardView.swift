//
//  ScreenshotCardView.swift
//  Sphir
//
//  Screenshot + OCR flow: pick a screenshot, extract its text with Vision,
//  auto-fill an editable card, and save it (image + text) to a collection.
//

import SwiftUI

struct ScreenshotCardView: View {
    @EnvironmentObject private var flow: CardFlowCoordinator
    @EnvironmentObject private var appStore: AppStore

    @State private var image: UIImage?
    @State private var imageData: Data?
    @State private var pickedImage: UIImage?           // full image, awaiting crop
    @State private var isCropping = false
    @State private var normalizedRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var title: String = ""
    @State private var content: String = ""
    @State private var isProcessing = false
    @State private var isAILoading = false
    @State private var showAILabel = false
    /// The AI was asked and gave no useful answer.
    @State private var aiMissed = false
    /// Identifies the latest screenshot, so a late AI answer for an older one is ignored.
    @State private var aiRequestID = UUID()
    /// What OCR wrote, so a card saved before the AI answered is completed later.
    @State private var draft: PendingPhoto?
    /// Waiting for the user to answer the AI question.
    @State private var pendingAI: AIRequest?
    @AppStorage(AIConsent.key, store: AIConsent.store) private var aiConsent: AIConsent?
    @State private var noTextFound = false
    @State private var showPicker = false
    @State private var showSuccess = false
    @State private var selectedCollectionID: UUID?
    @State private var didStart = false
    @State private var contentKind: ContentKind?
    /// True once the user touches the kind picker, so the AI answer no longer changes it.
    @State private var userPickedKind = false
    /// Same for the collection picker.
    @State private var userPickedCollection = false

    private var selectedCollection: Collection? {
        appStore.collections.first { $0.id == selectedCollectionID }
    }

    private var canSave: Bool {
        image != nil && !isProcessing && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            SphirColor.background.ignoresSafeArea()

            VStack(spacing: 0) {
                navBar

                if isCropping, let pickedImage {
                    croppingArea(pickedImage)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            syncStrip
                            imagePreview

                            if isProcessing {
                                extracting
                            } else if image != nil {
                                if noTextFound, !isAILoading, !showAILabel {
                                    Text("No text found in this image. You can still add a title and save it.")
                                        .font(SphirFont.body(12))
                                        .foregroundColor(SphirColor.mutedText)
                                }
                                if let pendingAI {
                                    AIConsentCard { consent in
                                        aiConsent = consent
                                        self.pendingAI = nil
                                        if consent.allowsAI {
                                            Task { await enrichWithAI(pendingAI) }
                                        }
                                    }
                                }
                                PhotoAIStatus(isLoading: isAILoading, isFilled: showAILabel, isMissed: aiMissed)
                                formField(label: "Title") {
                                    TextField("Card title", text: $title)
                                        .textFieldStyle(.plain)
                                }
                                formField(label: "Extracted Text") {
                                    TextField("Extracted text will appear here…", text: $content, axis: .vertical)
                                        .textFieldStyle(.plain)
                                        .lineLimit(4...12)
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
        .sheet(isPresented: $showPicker) {
            ScreenshotPicker(
                onPick: handlePick,
                onCancel: {
                    showPicker = false
                    // Backed out without choosing anything → return to the
                    // source list (dismiss just this cover).
                    if image == nil && pickedImage == nil { flow.showScreenshotForm = false }
                }
            )
            .ignoresSafeArea()
        }
        .onAppear {
            guard !didStart else { return }
            didStart = true
            selectedCollectionID = appStore.collections.first?.id
            showPicker = true
        }
    }

    // MARK: - Actions

    private func handlePick(_ picked: UIImage) {
        showPicker = false
        // Normalize orientation so crop coordinates map correctly, then let
        // the user select a region before OCR.
        pickedImage = picked.normalizedUp()
        isCropping = true
    }

    /// Crop to the user's selection, then OCR only that region.
    private func extractSelection() {
        guard let pickedImage else { return }
        finish(with: pickedImage.cropped(toNormalized: normalizedRect))
    }

    /// Skip cropping and use the whole image.
    private func useWholeImage() {
        guard let pickedImage else { return }
        finish(with: pickedImage)
    }

    private func finish(with img: UIImage) {
        image = img
        imageData = downscaledJPEG(img)
        isCropping = false
        isProcessing = true
        showAILabel = false
        aiMissed = false
        pendingAI = nil
        let requestID = UUID()
        aiRequestID = requestID
        Task {
            let text = await OCRService.recognizeText(in: img)
            let ocrTitle = firstLine(of: text)
            content = text
            title = ocrTitle
            draft = PendingPhoto(title: ocrTitle, content: text, details: "", textRead: true)
            noTextFound = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            isProcessing = false

            // Mock and signed-out sessions have no credentials: no AI call.
            guard aiRequestID == requestID, KeychainService.hasCredentials else { return }
            let request = AIRequest(id: requestID, ocrText: text, ocrTitle: ocrTitle)
            if aiConsent == nil {
                pendingAI = request
            } else {
                await enrichWithAI(request)
            }
        }
    }

    private struct AIRequest {
        let id: UUID
        let ocrText: String
        let ocrTitle: String
    }

    private func enrichWithAI(_ request: AIRequest) async {
        guard let consent = aiConsent, consent.allowsAI else { return }
        isAILoading = true
        defer { if aiRequestID == request.id { isAILoading = false } }
        let response = await PhotoAI.answer(onSlow: {
            guard aiRequestID == request.id else { return }
            isAILoading = false
            aiMissed = true
        }) {
            await PhotoAI.answer(imageData: imageData, ocrText: request.ocrText, consent: consent)
        }
        // No answer keeps the OCR result; another screenshot picked meanwhile makes it stale.
        guard aiRequestID == request.id else { return }
        guard let response else {
            aiMissed = PhotoAI.hasSomethingToSend(imageData: imageData, ocrText: request.ocrText, consent: consent)
            return
        }
        let merged = ScreenshotAI.merge(
            currentTitle: title,
            currentContent: content,
            ocrTitle: request.ocrTitle,
            ocrContent: request.ocrText,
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

    private func save() {
        draft?.kindPicked = userPickedKind
        aiRequestID = UUID()   // an answer still on its way is no longer needed
        appStore.addScreenshotCard(
            title: title,
            content: content,
            imageData: imageData,
            collectionID: selectedCollectionID,
            contentKind: contentKind,
            pending: showAILabel || aiConsent?.allowsPhotos == false ? nil : draft
        )
        showSuccess = true
    }

    private func firstLine(of text: String) -> String {
        let line = text
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init) ?? ""
        return line.isEmpty ? "Screenshot" : String(line.prefix(80))
    }

    private func downscaledJPEG(_ image: UIImage, maxDimension: CGFloat = 1200) -> Data? {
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
        return target.jpegData(compressionQuality: 0.7)
    }

    // MARK: - Subviews

    private var navBar: some View {
        ZStack {
            Text("Screenshot")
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
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 32))
                        .foregroundColor(SphirColor.lightTaupe)
                )
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
        }
    }

    private func croppingArea(_ image: UIImage) -> some View {
        VStack(spacing: 16) {
            Text("Drag the handles to select the area to extract.")
                .font(SphirFont.body(13))
                .foregroundColor(SphirColor.mutedText)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
                .padding(.horizontal, 20)

            ImageCropView(image: image, normalizedRect: $normalizedRect)
                .padding(.horizontal, 16)

            HStack(spacing: 12) {
                Button(action: useWholeImage) {
                    Text("Use Whole Image")
                        .font(SphirFont.body(15, weight: .semibold))
                        .foregroundColor(SphirColor.taupe)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: 22)
                                .fill(SphirColor.cardBackground)
                                .overlay(RoundedRectangle(cornerRadius: 22).stroke(SphirColor.taupe, lineWidth: 1))
                        )
                }
                .buttonStyle(.plain)

                Button(action: extractSelection) {
                    Text("Extract This")
                        .font(SphirFont.body(15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 22).fill(SphirColor.taupe))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("extractThisButton")
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
    }

    private var extracting: some View {
        HStack(spacing: 10) {
            ProgressView().tint(SphirColor.taupe)
            Text("Extracting text…")
                .font(SphirFont.body(15, weight: .medium))
                .foregroundColor(SphirColor.mutedText)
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
