import SwiftData
import SwiftUI
import UIKit

struct TodayView: View {
    let store: MealStore
    @AppStorage("latestCaloriesBuild") private var latestBuild = 0
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Meal.capturedAt, order: .reverse) private var allMeals: [Meal]
    @State private var path: [UUID] = []
    @State private var selectedDate: Date?
    @State private var lastCheck = Date.distantPast
    @AppStorage("seenCaloriesBuild") private var seenBuild = 0
    private var showUpdateDot: Bool { latestBuild > max(AppRelease.installed, seenBuild) }

    @State private var showingSettings = false
    @State private var descriptionInput: DescriptionInput?
    @State private var showingPhotoPicker = false
    @State private var submittedDraft = false
    @State private var showingCamera = false
    private let account = ChatGPTAccount.shared
    @State private var mealSubmissionID: UUID?
    @State private var error: ErrorAlert?

    private struct DescriptionInput: Identifiable {
        let id = UUID()
        var dictating = false
        var pendingPhoto: PendingMealPhoto?
    }

    private struct ErrorAlert {
        var title = "Nom!"
        let message: String
        var canRetryAnalysis = false
        var retryMode: ManualAnalysis.InputMode = .photo
    }

    var body: some View {
        NavigationStack(path: $path) {
            TimelineView(.periodic(from: .now, by: 30)) { timeline in
                DayContentView(date: selectedDate ?? timeline.date, today: timeline.date,
                               allMeals: allMeals, store: store, submissionID: mealSubmissionID,
                               selectedDate: $selectedDate) {
                    presentInput(.text)
                }
            }
            .navigationTitle(selectedDate.map { $0.formatted(.dateTime.month(.abbreviated).day().year().locale(AppFormat.locale)) } ?? "Today")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selectedDate != nil {
                        Button { selectedDate = nil } label: {
                            HStack(spacing: 4) {
                                Text("Today").lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .offset(y: 1)
                                    .accessibilityHidden(true)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("returnToToday")
                    }
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: {
                        Label("Settings", systemImage: "gear")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 18, weight: .medium))
                            .frame(width: 48, height: 48)
                            .contentShape(.circle)
                            .overlay {
                                if showUpdateDot {
                                    Circle().fill(.red).frame(width: 9, height: 9)
                                        .offset(x: 9, y: -9)
                                }
                            }
                            .accessibilityValue(showUpdateDot ? "Update available" : "")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings")
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItemGroup(placement: .bottomBar) {
                    mealButton("Take Photo", symbol: "camera.fill", id: "takeMealPhoto", action: showCamera)
                    mealButton("Choose Photo", symbol: "photo.fill", id: "chooseMealPhoto") {
                        presentInput(.photo)
                    }
                    mealButton("Dictate Meal", symbol: "mic.fill", id: "dictateMeal") {
                        descriptionInput = DescriptionInput(dictating: true)
                    }
                    mealButton("Describe Meal", symbol: "text.bubble.fill", id: "describeMeal") {
                        presentInput(.text)
                    }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
            }
            .navigationDestination(for: UUID.self) { id in
                if let meal = allMeals.first(where: { $0.id == id }) {
                    MealDetailView(meal: meal, store: store) {
                        selectedDate = nil
                        path = []
                    }
                } else {
                    ContentUnavailableView("Meal deleted", systemImage: "fork.knife")
                }
            }
            .onOpenURL(perform: handleURL)
            .onChange(of: MealInputNavigation.shared.pending?.id, initial: true) { _, _ in
                openMealInput()
            }
            .sheet(isPresented: $showingSettings) { SettingsView(store: store) }
            .sheet(item: $descriptionInput, onDismiss: {
                guard submittedDraft else { return }
                submittedDraft = false
                processPendingMeals()
            }) { input in
                MealComposerView(startsDictation: input.dictating, pendingPhoto: input.pendingPhoto) { text, photos in
                    try MealAnalysisQueue.shared.enqueueDraft(text: text, photos: photos, store: store)
                    submittedDraft = true
                    descriptionInput = nil
                }
                .presentationDetents([.large])
            }
            .modifier(MealPhotoPicker(library: $showingPhotoPicker, camera: $showingCamera) { photo in
                descriptionInput = DescriptionInput(pendingPhoto: photo)
            })
            .onChange(of: AppNavigation.shared.mealID, initial: true) { _, _ in
                openNotifiedMeal()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    if Date.now.timeIntervalSince(lastCheck) >= 900,
                       let build = try? await AppRelease.fetch(), !Task.isCancelled {
                        latestBuild = build
                        lastCheck = .now
                    }
                    do { try await Task.sleep(for: .seconds(900)) }
                    catch { return }
                }
            }
            .onChange(of: scenePhase, initial: true) { _, _ in
                if scenePhase == .active {
                    openMealInput()
                    // Allow foreground controls to present the camera before diary maintenance.
                    Task(priority: .utility) {
                        try? await Task.sleep(for: .milliseconds(400))
                        ManualAnalysis.handoff.purgeExpired()
                        await store.syncHealth()
                        await MealAnalysisQueue.shared.process(store: store)
                    }
                }
                openNotifiedMeal()
            }
            .onChange(of: account.isConnected) { _, isConnected in
                if isConnected { Task { await MealAnalysisQueue.shared.process(store: store) } }
            }
            .task {
                do { _ = try store.targets() } catch { self.error = ErrorAlert(message: error.localizedDescription) }
            }
            .alert(error?.title ?? "Nom!", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                if error?.canRetryAnalysis == true {
                    Button("Try Again") {
                        let mode = error?.retryMode ?? .photo
                        error = nil
                        presentInput(mode)
                    }
                }
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error?.message ?? "") }
        }
        .ignoresSafeArea(descriptionInput == nil ? [] : .keyboard, edges: .bottom)
    }

    private func mealButton(_ title: String, symbol: String, id: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(minWidth: 48, minHeight: 52)
                .contentShape(.rect)
        }
        .accessibilityIdentifier(id)
    }

    private func openMealInput() {
        guard scenePhase == .active, descriptionInput == nil,
              let request = MealInputNavigation.shared.pending else { return }
        MealInputNavigation.shared.pending = nil
        guard !showingCamera, !showingPhotoPicker else { return }
        showingSettings = false
        path = []
        selectedDate = nil
        switch request.mode {
        case .camera: showCamera()
        case .library: presentInput(.photo)
        case .dictation: descriptionInput = DescriptionInput(dictating: true)
        case .text: presentInput(.text)
        }
    }

    private func presentInput(_ mode: ManualAnalysis.InputMode) {
        switch mode {
        case .text: descriptionInput = DescriptionInput()
        case .photo: showingPhotoPicker = true
        }
    }

    private func showCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            error = ErrorAlert(message: "The camera is unavailable. You can choose a photo instead.")
            return
        }
        MealCameraView.present($showingCamera)
    }

    private func processPendingMeals() {
        selectedDate = nil
        path = []
        mealSubmissionID = UUID()
        if !account.isConnected { showingSettings = true }
        Task { await MealAnalysisQueue.shared.process(store: store) }
    }

    private func handleURL(_ url: URL) {
        guard url.scheme == "mealdiary-example" else { return }
        Task { await MealActivityController.dismissFinishedActivity(openedFrom: url) }
        if url.host == "meal", let id = UUID(uuidString: String(url.path.dropFirst())) {
            AppNavigation.shared.mealID = id
            openNotifiedMeal()
            return
        }
        guard url.host == "manual" || url.host == "today" else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        if url.host == "manual", let requestID = query?.first(where: { $0.name == "request" })?.value {
            ManualAnalysis.clearHandoff(requestID: requestID)
        }
        selectedDate = nil
        path = []
        showingSettings = false
        if url.path == "/error" {
            let mode = (query?.first(where: { $0.name == "entry" })?.value)
                .flatMap(ManualAnalysis.InputMode.init(rawValue:)) ?? .photo
            let message = query?.first(where: { $0.name == "errorMessage" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let message, message.localizedCaseInsensitiveContains("ChatGPT"),
               message.localizedCaseInsensitiveContains("failed to process the request") {
                // Retry opens native input again; unfinished input is not retained.
                error = ErrorAlert(title: "Analysis failed",
                                   message: "ChatGPT couldn't analyze this meal, so it wasn't added. Try again and \(mode == .photo ? "choose the photo" : "enter your description") again. If it keeps failing, open Calories in Shortcuts and check the ChatGPT action.",
                                   canRetryAnalysis: true, retryMode: mode)
            } else {
                error = ErrorAlert(message: message.flatMap { $0.isEmpty ? nil : String($0.prefix(2_000)) }
                                   ?? "Shortcuts couldn't finish. Check that the updated shortcut is named Calories, then try again.")
            }
        }
    }

    private func openNotifiedMeal() {
        guard scenePhase == .active, let id = AppNavigation.shared.mealID else { return }
        showingSettings = false
        path = [id]
        AppNavigation.shared.mealID = nil
    }
}

// Only the indicator reads distance, so pulling doesn't invalidate the diary.
@Observable private final class MealPullState {
    var distance: CGFloat = 0
    var isDragging = false
}

private struct MealPullIndicator: View {
    let pull: MealPullState
    let threshold: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let progress = min(1, pull.distance / threshold)
        Image(systemName: "fork.knife").resizable().scaledToFit()
            .frame(width: 28, height: 32)
            .foregroundStyle(progress >= 1 ? Color.primary : Color.secondary)
            .scaleEffect(reduceMotion ? 1 : progress)
            .opacity(progress)
            .offset(y: -16 - pull.distance / 2)
            .sensoryFeedback(.impact(weight: .light), trigger: pull.distance >= threshold) { _, ready in
                ready && pull.isDragging
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct DayContentView: View {
    let date: Date
    let today: Date
    let allMeals: [Meal]
    let store: MealStore
    let submissionID: UUID?
    @Binding var selectedDate: Date?
    let addMeal: () -> Void
    @State private var pull = MealPullState()
    private let addThreshold: CGFloat = 72

    private func pullAmount(_ geometry: ScrollGeometry) -> CGFloat {
        max(0, -geometry.contentOffset.y - geometry.contentInsets.top)
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let queue = MealAnalysisQueue.shared
    @Query private var targets: [DailyTargets]
    @State private var paging = MealPagingState()
    @State private var summaryHeight: CGFloat = 0
    @State private var viewport = ScrollViewport()

    private struct ScrollViewport: Equatable {
        var height: CGFloat = 0
        var unobscuredHeight: CGFloat = 0
    }

    private var meals: [Meal] { allMeals.filter { DiaryDay.contains($0.capturedAt, inDayOf: date) } }
    private func entries(on date: Date) -> [MealEntry] {
        let meals = allMeals.filter { DiaryDay.contains($0.capturedAt, inDayOf: date) }
        let savedIDs = Set(allMeals.map(\.id))
        return (meals.map(MealEntry.saved) + queue.pending.filter {
            $0.recalculation == nil && DiaryDay.contains($0.capturedAt, inDayOf: date) && !savedIDs.contains($0.id)
        }.map(MealEntry.pending)).sorted {
            if $0.capturedAt != $1.capturedAt { return $0.capturedAt > $1.capturedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private enum MealEntry: Identifiable {
        case saved(Meal)
        case pending(PendingMealAnalysis)

        var id: UUID {
            switch self {
            case .saved(let meal): meal.id
            case .pending(let meal): meal.id
            }
        }

        var capturedAt: Date {
            switch self {
            case .saved(let meal): meal.capturedAt
            case .pending(let meal): meal.capturedAt
            }
        }
    }
    private var consumed: Nutrition { meals.reduce(Nutrition()) { $0 + $1.nutrition } }
    private var dayTargets: DailyTargets? { DailyTargets.applicable(in: targets, on: date) }
    private var target: Nutrition { dayTargets?.nutrition ?? Nutrition(calories: 2100, protein: 120, fat: 70, carbs: 248) }
    private var history: DayHistory { DayHistory(allMeals.map { (date: $0.capturedAt, calories: $0.calories) }) }

    var body: some View {
        // Keep the scroll view at the root so its content can underlap the entire navigation bar.
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    DailySummaryView(consumed: consumed, target: target,
                                     fiber: DailyFiberSummary(meals.map(\.fiber)),
                                     fiberTarget: dayTargets?.fiber ?? DailyTargets.defaultFiber)
                        .padding(.horizontal, 22).padding(.top, 24).padding(.bottom, 30)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .systemBackground))
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { summaryHeight = $0 }

                    mealPage(on: date)
                        .id("meals")
                        .modifier(MealPaging(offset: paging, visibleHeight: viewport.unobscuredHeight - summaryHeight, page: mealPage))
                        .background {
                            // Continue the lower background beyond the content during bottom bounce.
                            GeometryReader { section in
                                Color(uiColor: .systemGroupedBackground)
                                    .frame(height: section.size.height + viewport.height)
                            }
                        }
                }
                .contentShape(.rect)
                // Recognize on the content only, and cancel row taps once a horizontal pan begins.
                .gesture(DaySwipeGesture { distance, width, velocity in
                    paging.update(distance, width: width, endingVelocity: velocity,
                                  reduceMotion: reduceMotion, neighbor: adjacentDay) { next in
                        selectedDate = next == DiaryDay.start(for: today) ? nil : next
                    }
                })
                .onChange(of: DiaryDay.start(for: date)) { paging.reset() }
                .onDisappear { paging.reset() }
                .overlay(alignment: .top) {
                    MealPullIndicator(pull: pull, threshold: addThreshold)
                }
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .onScrollGeometryChange(for: CGFloat.self) { pullAmount($0) } action: { _, distance in
                pull.distance = distance
            }
            .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.contentOffset.y + $0.contentInsets.top) } action: { _, y in
                paging.scrollY = y
            }
            .onScrollPhaseChange { old, new, context in
                pull.isDragging = new == .interacting
                guard old == .interacting, new == .decelerating || new == .idle,
                      pullAmount(context.geometry) >= addThreshold else { return }
                addMeal()
            }
            .onScrollGeometryChange(for: ScrollViewport.self) { geometry in
                ScrollViewport(height: geometry.containerSize.height,
                               unobscuredHeight: max(0, geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom))
            } action: { _, viewport in
                self.viewport = viewport
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
            .safeAreaBar(edge: .top, spacing: 0) {
                // Extend the system's scroll edge effect through the timeline; no separate material layer.
                VStack(spacing: 0) {
                    DayHistoryStrip(history: history, today: today, targets: targets, selectedDate: $selectedDate)
                    Divider()
                }
            }
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .onChange(of: submissionID) { _, _ in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    scroll.scrollTo("meals", anchor: .top)
                }
            }
        }
    }

    private func adjacentDay(forward: Bool) -> Date? {
        let calendar = Calendar.autoupdatingCurrent
        let current = DiaryDay.start(for: date, calendar: calendar)
        let todayStart = DiaryDay.start(for: today, calendar: calendar)
        let days = Set(history.caloriesByDay.keys.filter { $0 <= todayStart })
            .union([todayStart]).sorted()
        return forward ? days.first(where: { $0 > current }) : days.last(where: { $0 < current })
    }

    private func mealPage(on date: Date) -> some View {
        mealSection(entries(on: date))
            .padding(.horizontal, 18).padding(.top, 24).padding(.bottom, 100)
            .frame(maxWidth: .infinity, minHeight: max(0, viewport.unobscuredHeight - summaryHeight), alignment: .topLeading)
    }

    private func mealSection(_ entries: [MealEntry]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Meals · \(entries.count)")
                .font(.headline)
                .padding(.horizontal, 16)
            if entries.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "camera").font(.title).foregroundStyle(.tertiary)
                    Text(allMeals.isEmpty ? "Your diary starts with a meal" : "No meals yet").font(.headline)
                    Text("Take a photo, choose one from your library, or describe your meal.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(entries) { entry in
                        Group {
                            switch entry {
                            case .saved(let meal):
                                NavigationLink(value: meal.id) { MealRow(meal: meal) }
                                    .buttonStyle(.plain)
                                    .onAppear { store.requestReferencePhoto(for: meal) }
                                    .contextMenu {
                                        if meal.photoData == nil, meal.referencePhotoData != nil,
                                           let credit = meal.referencePhotoCredit {
                                            Link(credit.author.map { "Reference photo by \($0)" } ?? "Reference photo source",
                                                 destination: credit.page)
                                            Link(credit.license, destination: credit.licenseURL)
                                        }
                                    }
                            case .pending(let meal):
                                PendingMealRow(meal: meal, store: store)
                            }
                        }
                        if entry.id != entries.last?.id {
                            Divider()
                                .padding(.leading, MealRowMetrics.textInset)
                                .padding(.trailing, MealRowMetrics.inset)
                        }
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(.rect(cornerRadius: 20))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: queue.pending.map(\.id))
            }
        }
    }
}

@Observable @MainActor
private final class MealPagingState {
    var scrollY: CGFloat = 0
    var translation: CGFloat = 0
    var destination: Date?
    var side: CGFloat = 0
    private var settling = false
    private var generation = 0

    func reset() {
        generation += 1
        settling = false
        translation = 0
        side = 0
        destination = nil
    }

    func update(_ distance: CGFloat, width: CGFloat, endingVelocity: CGFloat?, reduceMotion: Bool,
                neighbor: (Bool) -> Date?, select: @escaping (Date) -> Void) {
        guard !settling, width > 0 else { return }
        let direction: CGFloat = distance < 0 ? 1 : -1
        if side != direction {
            side = direction
            destination = neighbor(direction > 0)
        }
        let travel = min(abs(distance), width)
        translation = -side * (destination == nil ? min(42, travel * 0.16) : travel)
        guard let velocity = endingVelocity else { return }
        let projected = travel - side * velocity * 0.16
        let advance = destination != nil && travel > 8 && projected > width * 0.35
        let token = generation
        settling = true
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24), completionCriteria: .removed) {
            translation = advance ? -side * width : 0
        } completion: {
            guard self.generation == token else { return }
            if advance, let destination = self.destination { select(destination) }
            self.reset()
        }
    }
}

// Keep the current page in charge of vertical scroll geometry throughout the drag.
private struct MealPaging<Page: View>: ViewModifier {
    let offset: MealPagingState
    let visibleHeight: CGFloat
    let page: (Date) -> Page

    func body(content: Content) -> some View {
        let offsetSide = offset.side
        return content
            .overlay(alignment: .topLeading) {
                if let day = offset.destination {
                    let bottom = visibleHeight + offset.scrollY
                    page(day)
                        .fixedSize(horizontal: false, vertical: true)
                        .visualEffect { view, geometry in
                            view.offset(x: geometry.size.width * offsetSide, y: max(0, bottom - geometry.size.height))
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .offset(x: offset.translation)
    }
}

private struct DaySwipeGesture: UIGestureRecognizerRepresentable {
    let onSwipe: (CGFloat, CGFloat, CGFloat?) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = true
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard let view = recognizer.view else { return }
        let distance = recognizer.translation(in: view).x
        switch recognizer.state {
        case .began, .changed:
            onSwipe(distance, view.bounds.width, nil)
        case .ended:
            onSwipe(distance, view.bounds.width, recognizer.velocity(in: view).x)
        case .failed, .cancelled:
            onSwipe(0, view.bounds.width, 0)
        default: break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.5
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Let the enclosing scroll view start only after we reject a vertical drag.
            guard let scrollView = otherGestureRecognizer.view as? UIScrollView,
                  gestureRecognizer.view?.isDescendant(of: scrollView) == true else { return false }
            return otherGestureRecognizer === scrollView.panGestureRecognizer
        }
    }
}

private struct DailySummaryView: View {
    let consumed: Nutrition
    let target: Nutrition
    let fiber: DailyFiberSummary
    let fiberTarget: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var remaining: Double { target.calories - consumed.calories }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(remaining >= 0 ? "REMAINING" : "OVER TARGET")
                        .nutritionSectionHeading(weight: .medium).foregroundStyle(.secondary)
                    Text("\(remaining.formatted(.number.locale(AppFormat.locale).precision(.fractionLength(0))).replacingOccurrences(of: "-", with: "−")) kcal")
                        .calorieDisplayStyle()
                        .minimumScaleFactor(0.6).lineLimit(1)
                        .contentTransition(.numericText())
                        .accessibilityIdentifier("remainingCalories")
                        .accessibilityValue("\(Int(remaining.rounded()))".replacingOccurrences(of: "-", with: "−"))
                }
                VStack(spacing: 6) {
                    TargetProgressBar(consumed: consumed.calories, target: target.calories)
                        .accessibilityLabel("Daily calorie target")
                    HStack(alignment: .firstTextBaseline) {
                        TargetValueText(value: Int(consumed.calories.rounded()).formatted(.number.locale(AppFormat.locale)),
                                        target: Int(target.calories.rounded()).formatted(.number.locale(AppFormat.locale)),
                                        unit: "kcal", isOverTarget: consumed.calories > target.calories)
                            .nutritionMetricFont()
                            .accessibilityIdentifier("consumedCalories")
                        Spacer()
                    }
                }
            }
            if dynamicTypeSize.isAccessibilitySize {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 18) {
                    GridRow { protein; fat }
                    GridRow { carbs; fiberProgress }
                }
            } else {
                HStack(alignment: .top, spacing: 14) { protein; fat; carbs; fiberProgress }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: consumed)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: fiber)
    }

    private var protein: some View { MacroProgress(title: "Protein", consumed: consumed.protein, target: target.protein, identifier: "dailyProtein") }
    private var fat: some View { MacroProgress(title: "Fat", consumed: consumed.fat, target: target.fat, identifier: "dailyFat") }
    private var carbs: some View { MacroProgress(title: "Carbs", consumed: consumed.carbs, target: target.carbs, identifier: "dailyCarbs") }
    private var fiberProgress: some View {
        MacroProgress(title: "Fiber", consumed: fiber.isPartial ? nil : fiber.grams, target: fiberTarget, identifier: "dailyFiber")
    }
}

private struct MacroProgress: View {
    let title: String
    let consumed: Double?
    let target: Double
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).foregroundStyle(.primary)
                TargetValueText(value: consumed.map(NutritionDisplay.wholeGrams) ?? "—",
                                target: NutritionDisplay.wholeGrams(target), unit: "g",
                                isOverTarget: consumed.map { $0 > target } ?? false)
                    .lineLimit(1).minimumScaleFactor(0.7).accessibilityIdentifier(identifier)
            }
            .nutritionMetricFont()
            TargetProgressBar(consumed: consumed, target: target)
                .accessibilityLabel("\(title) target progress")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TargetProgressBar: View {
    @Environment(\.colorScheme) private var colorScheme
    let consumed: Double?
    let target: Double

    private var ratio: Double { target > 0 ? max(0, consumed ?? 0) / target : 0 }

    var body: some View {
        GeometryReader { geometry in
            // Below target the width represents the target, and above target it represents consumption.
            let targetFraction = min(ratio, 1) / max(ratio, 1)
            let excessFraction = min(ratio, 1) - targetFraction
            HStack(spacing: 0) {
                Color.primary.frame(width: geometry.size.width * targetFraction)
                Color.red.frame(width: geometry.size.width * excessFraction)
            }
        }
        .frame(height: 5)
        .background(.primary.opacity(colorScheme == .dark ? 0.18 : 0.12))
        .clipShape(.capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityValue(consumed == nil
                            ? Text("Unavailable")
                            : Text(ratio, format: .percent.precision(.fractionLength(0))))
    }
}

private struct TargetValueText: View {
    let value: String
    let target: String
    let unit: String
    let isOverTarget: Bool

    private var text: AttributedString {
        var result = AttributedString(value)
        if isOverTarget { result.foregroundColor = .red }
        var goal = AttributedString(" / \(target) \(unit)")
        goal.foregroundColor = .secondary
        result.append(goal)
        return result
    }

    var body: some View { Text(text) }
}

private struct MealRow: View {
    let meal: Meal
    private let queue = MealAnalysisQueue.shared
    @ScaledMetric(relativeTo: .caption) private var caloriesSize = 12.0

    var body: some View {
        let job = queue.recalculation(for: meal)
        MealRowLayout(photo: meal.listPhotoData, capturedAt: job == nil ? nil : meal.capturedAt,
                      needsReview: job == nil && meal.clarification != nil, titleLines: 2, subtitleLines: 2) {
            Text(meal.name)
        } subtitle: {
            if let job {
                MealRecalculationStatus(job: job)
            } else {
                let calories = Text("\(Int(meal.calories.rounded())) kcal")
                    .font(.tabularSystem(size: caloriesSize, weight: .regular))
                    .foregroundColor(.primary)
                let time = Text(meal.capturedAt, style: .time)
                let timestamp = Text("· \(time)").foregroundColor(.secondary)
                Text("\(calories) \(timestamp)")
            }
        }
    }
}

struct MealPhoto: View {
    let data: Data?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let data, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill().accessibilityHidden(true)
        } else {
            let dark = Color(white: 0.10)
            let light = Color(white: 0.95)
            Rectangle().fill(colorScheme == .dark ? light : dark).overlay {
                Image(systemName: "fork.knife").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 24, height: 28)
                    .foregroundStyle(colorScheme == .dark ? dark : light)
            }
                .accessibilityHidden(true)
        }
    }
}
