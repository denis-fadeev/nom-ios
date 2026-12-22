import AVFAudio
import SwiftUI

struct MealComposerView: View {
    enum Purpose {
        case describe, recalculate
    }

    var purpose: Purpose = .describe
    var startsDictation = false
    let onSubmit: (String, [MealDraftPhoto]) throws -> Void
    @State private var photos: [MealDraftPhoto] = []
    @State private var showingLibrary = false
    @State private var showingCamera = false
    @State private var pendingPhoto: PendingMealPhoto?
    @Environment(\.displayScale) private var displayScale
    private var loadingPhotos: Bool { pendingPhoto != nil }

    init(purpose: Purpose = .describe, startsDictation: Bool = false, pendingPhoto: PendingMealPhoto? = nil,
         onSubmit: @escaping (String, [MealDraftPhoto]) throws -> Void) {
        self.purpose = purpose
        self.startsDictation = startsDictation
        _pendingPhoto = State(initialValue: pendingPhoto)
        self.onSubmit = onSubmit
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var description = ""
    @State private var descriptionBeforeDictation = ""
    @State private var acceptsDictationResults = false
    @State private var isSubmitting = false
    @State private var isPresented = false
    @State private var startedDictation = false
    @AppStorage("mealComposer.dockedKeyboardHeight") private var keyboardHeight = 336.0
    @State private var submissionError: String?
    @State private var dictation = MealDictation()

    private var trimmedDescription: String {
        let text = acceptsDictationResults && !dictation.transcript.isEmpty
            ? descriptionBeforeDictation + dictation.transcript : description
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isRecalculating: Bool { purpose == .recalculate }
    private var isTooLong: Bool { trimmedDescription.count > 4_000 || trimmedDescription.utf8.count > 20_000 }

    var body: some View {
        NavigationStack {
            Group {
                if isRecalculating {
                    MealComposerLayout(content: editor, action: submitButton) { isPresented = true }
                } else {
                    addMealLayout
                }
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .navigationTitle(isRecalculating ? "Recalculate Meal" : "Add Meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .task {
                if startsDictation && !startedDictation {
                    startedDictation = true
                    startDictation()
                }
            }
            .onChange(of: dictation.transcript) { _, text in
                if acceptsDictationResults, !text.isEmpty { description = descriptionBeforeDictation + text }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { dictation.interrupt() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
                .receive(on: RunLoop.main)) { event in
                if event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                    dictation.interrupt()
                }
            }
            .onDisappear { dictation.cancel() }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }

    private var addMealLayout: some View {
        GeometryReader { space in
            // Reserve only the part of the docked keyboard above the bottom safe area.
            // The whole stack moves with the sheet, including during interactive dismissal.
            let inset = max(0, keyboardHeight - space.safeAreaInsets.bottom)
            VStack(spacing: 8) {
                editor
                submitButton
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            }
            .padding(.bottom, min(inset + 16, max(0, space.size.height - 275)))
        }
        .onAppear { isPresented = true }
        .onChange(of: MealInputNavigation.shared.pending?.id, initial: true) { _, _ in
            resumeInput()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { resumeInput() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { event in
            guard !showingLibrary, !showingCamera, dictation.phase == .idle,
                  let frame = event.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  frame.height > 150, frame.width >= frame.height else { return }
            keyboardHeight = frame.height
        }
        .modifier(MealPhotoPicker(library: $showingLibrary, camera: $showingCamera) { photo in
            submissionError = nil
            pendingPhoto = photo
        })
        .task(id: pendingPhoto?.id) {
            guard let pending = pendingPhoto else { return }
            do {
                let photo = try await pending.prepare()
                guard !Task.isCancelled, pendingPhoto?.id == pending.id else { return }
                if !photos.contains(where: { $0.id == photo.id }) { photos.append(photo) }
            } catch {
                guard !Task.isCancelled, pendingPhoto?.id == pending.id else { return }
                submissionError = error.localizedDescription
            }
            pendingPhoto = nil
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                if !photos.isEmpty || loadingPhotos { attachmentStrip }
                MealDescriptionEditor(
                    text: $description,
                    autofocus: isPresented && !startsDictation,
                    isDictating: dictation.phase != .idle,
                    accessibilityIdentifier: isRecalculating ? "recalculationComment" : "mealDescription",
                    accessibilityLabel: isRecalculating ? "Comment" : "Meal description"
                ) {
                    acceptsDictationResults = false
                    dictation.cancel()
                }
                .frame(minHeight: isRecalculating ? 116 : 44,
                       maxHeight: isRecalculating ? 116 : .infinity)
                .clipped()
                .contentShape(.rect)
                HStack(spacing: 4) {
                    if !isRecalculating {
                        attachmentButton(camera: true)
                        attachmentButton(camera: false)
                    }
                    Spacer()
                    dictationControl
                }
                .frame(height: 44)
            }
            .padding(8)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            if let message = editorError {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
            if isRecalculating { Spacer(minLength: 0) }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func attachmentButton(camera: Bool) -> some View {
        Button {
            pickPhoto(camera: camera)
        } label: {
            Image(systemName: camera ? "camera.fill" : "photo.fill")
                .font(.title3.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(camera ? "Take Photo" : "Choose Photo")
        .accessibilityIdentifier(camera ? "captureMealPhoto" : "attachMealPhotos")
    }

    private var editorError: String? {
        if isTooLong {
            return isRecalculating ? "Enter a comment of up to 4,000 characters."
                : "Shorten your description to continue (up to 4,000 characters)."
        }
        return submissionError ?? dictation.error
    }

    private var attachmentStrip: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(photos) { photo in
                        if let image = UIImage(data: photo.preview) {
                            attachmentTile {
                                Image(uiImage: image).resizable().scaledToFill()
                            } remove: {
                                photos.removeAll { $0.id == photo.id }
                            }
                        }
                    }
                    if let pendingPhoto {
                        attachmentTile {
                            ProgressView().accessibilityLabel("Preparing photo")
                        } remove: {
                            self.pendingPhoto = nil
                        }
                        .id(pendingPhoto.id)
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, 4)
                .padding(.top, 9)
                .padding(.bottom, 4)
            }
            .scrollIndicators(.hidden)
            .frame(height: 89)
            .onChange(of: pendingPhoto?.id) { _, id in
                if let id { scroll.scrollTo(id, anchor: .trailing) }
            }
        }
    }

    private func attachmentTile<Content: View>(@ViewBuilder content: () -> Content,
                                               remove: @escaping () -> Void) -> some View {
        let side: CGFloat = 76
        let shape = MealThumbnailStyle.shape(side: side)
        return content()
            .frame(width: side, height: side)
            .background(.quaternary)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.black.opacity(0.2), lineWidth: 1 / displayScale) }
            .overlay(alignment: .topLeading) {
                Button {
                    remove()
                    submissionError = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 26, height: 26)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .frame(width: 44, height: 44, alignment: .topLeading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .offset(x: -7, y: -7)
                .accessibilityLabel("Remove photo")
            }
    }

    private func resumeInput() {
        guard scenePhase == .active, let request = MealInputNavigation.shared.pending else { return }
        MealInputNavigation.shared.pending = nil
        guard !showingCamera, !showingLibrary, !isSubmitting else { return }
        switch request.mode {
        case .camera: pickPhoto(camera: true)
        case .library: pickPhoto(camera: false)
        case .dictation: if dictation.phase == .idle { startDictation() }
        case .text: break
        }
    }

    private func pickPhoto(camera: Bool) {
        guard !loadingPhotos, !isSubmitting else { return }
        if camera && !UIImagePickerController.isSourceTypeAvailable(.camera) {
            submissionError = "Camera is unavailable. Choose a photo instead."
            return
        }
        acceptsDictationResults = false
        dictation.cancel()
        if camera { MealCameraView.present($showingCamera) } else { showingLibrary = true }
    }

    private var submitButton: some View {
        Button(action: submit) {
            Text(isRecalculating ? "Send" : "Analyze")
                .primaryActionLabel()
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .primaryActionStyle()
        .buttonSizing(.flexible)
        .controlSize(.large)
        .disabled(loadingPhotos || (isRecalculating && (isSubmitting || trimmedDescription.isEmpty || isTooLong)))
        .accessibilityIdentifier(isRecalculating ? "sendRecalculation" : "analyzeDescription")
    }

    private var dictationControl: some View {
        let listening = dictation.phase == .listening
        let isBusy = dictation.phase == .requestingAccess || dictation.phase == .finishing

        return Button {
            if listening { dictation.stop() }
            else { startDictation() }
        } label: {
            let transition: AnyTransition = reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.85))
            if listening {
                DictationWaveform(inputLevel: dictation.inputLevel, reduceMotion: reduceMotion)
                    .transition(transition)
            } else {
                Image(systemName: isRecalculating ? "mic" : "mic.fill")
                    .font(.title3.weight(.medium))
                    .transition(transition)
            }
        }
        .buttonStyle(DictationButtonStyle(isListening: listening))
        .disabled(isBusy)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: listening)
        .accessibilityLabel(dictationControlLabel)
        .accessibilityIdentifier("mealDictationToggle")
    }

    private var dictationControlLabel: String {
        switch dictation.phase {
        case .idle: "Start dictation"
        case .requestingAccess: "Waiting for access"
        case .listening: "Stop dictation"
        case .finishing: "Finishing dictation"
        }
    }

    private func submit() {
        let text = trimmedDescription
        guard !isSubmitting, !loadingPhotos, !text.isEmpty || !photos.isEmpty, !isTooLong else { return }
        isSubmitting = true
        acceptsDictationResults = false
        dictation.cancel()
        do {
            try onSubmit(text, photos)
        } catch {
            submissionError = error.localizedDescription
            isSubmitting = false
        }
    }

    private func startDictation() {
        descriptionBeforeDictation = description
        if description.last?.isWhitespace == false { descriptionBeforeDictation += " " }
        acceptsDictationResults = true
        dictation.start()
    }
}

private struct MealComposerLayout<Content: View, Action: View>: UIViewControllerRepresentable {
    let content: Content
    let action: Action
    let onPresent: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        Controller(content: content, action: action, onPresent: onPresent)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.contentHost.rootView = content
        controller.actionHost.rootView = action
    }

    final class Controller: UIViewController {
        let contentHost: UIHostingController<Content>
        let actionHost: UIHostingController<Action>
        private let onPresent: () -> Void

        init(content: Content, action: Action, onPresent: @escaping () -> Void) {
            contentHost = UIHostingController(rootView: content)
            actionHost = UIHostingController(rootView: action)
            self.onPresent = onPresent
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onPresent()
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .systemGroupedBackground
            actionHost.sizingOptions = [.intrinsicContentSize]
            let editor = embed(contentHost)
            let button = embed(actionHost)
            let safeArea = view.safeAreaLayoutGuide

            NSLayoutConstraint.activate([
                editor.topAnchor.constraint(equalTo: safeArea.topAnchor),
                editor.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
                editor.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
                button.topAnchor.constraint(equalToSystemSpacingBelow: editor.bottomAnchor, multiplier: 1),
                button.leadingAnchor.constraint(equalToSystemSpacingAfter: safeArea.leadingAnchor, multiplier: 2),
                safeArea.trailingAnchor.constraint(equalToSystemSpacingAfter: button.trailingAnchor, multiplier: 2),
                view.keyboardLayoutGuide.topAnchor.constraint(equalToSystemSpacingBelow: button.bottomAnchor, multiplier: 1)
            ])
        }

        private func embed(_ host: UIHostingController<some View>) -> UIView {
            // The container's keyboard guide handles movement for both hosted views.
            host.safeAreaRegions = []
            addChild(host)
            let child = host.view!
            child.translatesAutoresizingMaskIntoConstraints = false
            child.backgroundColor = .clear
            view.addSubview(child)
            host.didMove(toParent: self)
            return child
        }
    }
}

private struct DictationWaveform: View {
    let inputLevel: DictationInputLevel
    let reduceMotion: Bool
    @State private var readyAt: Date?
    private let maximumHeights: [CGFloat] = [15.6, 25.2, 20.4, 16.8]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let levels = reduceMotion ? SIMD4<Float>(0.4, 0.8, 0.7, 0.4) : inputLevel.values
            HStack(spacing: 2.5) {
                ForEach(maximumHeights.indices, id: \.self) { index in
                    let level = max(CGFloat(levels[index]), readyWave(at: context.date, bar: index))
                    let height = 3 + (maximumHeights[index] - 3) * level
                    Capsule()
                        .frame(width: 2.5, height: height)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.085), value: height)
                }
            }
            .frame(width: 22, height: 26)
        }
        .onAppear { readyAt = .now }
        .accessibilityHidden(true)
    }

    private func readyWave(at date: Date, bar: Int) -> CGFloat {
        guard !reduceMotion, let readyAt else { return 0 }
        let elapsed = date.timeIntervalSince(readyAt) - 0.08 - Double(bar) * 0.06
        let progress = elapsed / 0.16
        guard progress > 0, progress < 1 else { return 0 }
        return CGFloat(sin(.pi * progress))
    }
}

private struct DictationButtonStyle: ButtonStyle {
    let isListening: Bool

    func makeBody(configuration: Configuration) -> some View {
        let isActive = configuration.isPressed || isListening
        configuration.label
            .foregroundStyle(isActive ? Color.white : .primary)
            .frame(width: 44, height: 44)
            .background(isActive ? Color.black : .clear, in: .circle)
            .contentShape(.circle)
    }
}
