import Foundation
import Observation
import UIKit

struct PendingMealAnalysis: Codable, Identifiable, Sendable {
    struct Recalculation: Codable, Sendable {
        let mealID: UUID
        let comment: String

        @MainActor func input(for meal: Meal) -> String {
            """
            Latest correction from the user:
            \(comment)

            Previous correction from the user:
            \(meal.lastRecalculationComment ?? "None")

            Original description:
            \(meal.inputText ?? "None")

            Current diary entry (previous estimate, for context):
            \(meal.name)
            \(meal.summary)
            Components: \(meal.components.joined(separator: " · "))
            \(meal.calories) kcal; protein \(meal.protein) g; fat \(meal.fat) g; carbs \(meal.carbs) g.
            """
        }
    }

    let id: UUID
    let captureKey: String
    let digest: String
    let capturedAt: Date
    let queuedAt: Date
    let photo: Data?
    let text: String?
    var additionalPhotos: [Data]?
    var analyzedJSON: String?
    var analysisSources: [MealAnalysis.Source]?
    var referencePhoto: MealReferencePhoto?
    var failure: String?
    // Optional so requests saved by earlier versions can still be resumed.
    var showsLiveActivity: Bool?
    var recalculation: Recalculation?
}

@MainActor @Observable
final class MealAnalysisQueue {
    static let shared = MealAnalysisQueue()

    private(set) var pending: [PendingMealAnalysis] = []
    private(set) var running: UUID?
    private(set) var status: String?
    private(set) var isSaving = false
    @ObservationIgnored private var worker: Task<Void, Never>?

    private var directory: URL {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing") {
            return FileManager.default.temporaryDirectory.appending(path: "UITestPendingMeals", directoryHint: .isDirectory)
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "PendingMeals", directoryHint: .isDirectory)
    }

    @discardableResult
    func enqueue(photo: PhotoAttachment, takenAt: Date, store: MealStore,
                 showsLiveActivity: Bool = false) throws -> Bool {
        try enqueue(PendingMealAnalysis(id: UUID(), captureKey: photo.captureKey, digest: photo.digest,
                                       capturedAt: takenAt, queuedAt: .now, photo: photo.thumbnail, text: nil,
                                       showsLiveActivity: showsLiveActivity), store: store)
    }

    func enqueueDraft(text: String, photos: [MealDraftPhoto], store: MealStore) throws {
        guard let first = photos.first else {
            try enqueue(text: text, store: store)
            return
        }
        let request = PendingMealAnalysis(
            id: UUID(), captureKey: first.attachment.captureKey, digest: first.attachment.digest,
            capturedAt: first.takenAt, queuedAt: .now, photo: first.attachment.thumbnail,
            text: text.isEmpty ? nil : text,
            additionalPhotos: photos.dropFirst().map { $0.attachment.thumbnail }
        )
        guard try enqueue(request, store: store) else {
            throw MealImportError.invalid("The first photo is already in your diary or waiting for analysis.")
        }
    }

    func enqueue(text: String, store: MealStore) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...4_000).contains(trimmed.count), trimmed.utf8.count <= 20_000 else {
            throw MealImportError.invalid("Enter a description of up to 4,000 characters.")
        }
        let id = UUID()
        let key = "text:" + id.uuidString
        _ = try enqueue(PendingMealAnalysis(id: id, captureKey: key, digest: key,
                                       capturedAt: .now, queuedAt: .now, photo: nil, text: trimmed), store: store)
    }

    func enqueueRecalculation(for meal: Meal, comment: String, store: MealStore) throws {
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...4_000).contains(trimmed.count), trimmed.utf8.count <= 20_000 else {
            throw MealImportError.invalid("Enter a comment of up to 4,000 characters.")
        }
        reload()
        guard recalculation(for: meal) == nil else {
            throw MealImportError.invalid("This meal already has a recalculation request.")
        }
        if let applied = pending.first(where: { $0.id == meal.lastRecalculationID }) {
            try remove(applied)
            reload()
        }
        let id = UUID()
        let key = "recalculation:" + id.uuidString
        let job = PendingMealAnalysis(id: id, captureKey: key, digest: key,
                                      capturedAt: meal.capturedAt, queuedAt: .now, photo: nil, text: nil,
                                      recalculation: .init(mealID: meal.id, comment: trimmed))
        try write(job)
        pending.append(job)
        Task { await process(store: store) }
    }

    func recalculation(for meal: Meal) -> PendingMealAnalysis? {
        pending.first { $0.recalculation?.mealID == meal.id && $0.id != meal.lastRecalculationID }
    }

    private func enqueue(_ request: PendingMealAnalysis, store: MealStore) throws -> Bool {
        guard request.capturedAt.timeIntervalSince1970.isFinite,
              request.capturedAt <= Date.now.addingTimeInterval(300) else {
            throw MealImportError.invalid("Check the meal time.")
        }
        reload()
        if pending.contains(where: { $0.captureKey == request.captureKey || $0.digest == request.digest }) {
            return false
        }
        if try store.hasImported(key: request.captureKey, digest: request.digest) { return false }
        try write(request)
        pending.append(request)
        return true
    }

    func reload() {
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            pending = files.filter { $0.pathExtension == "json" }.compactMap {
                guard let data = try? Data(contentsOf: $0) else { return nil }
                return try? JSONDecoder().decode(PendingMealAnalysis.self, from: data)
            }.sorted { $0.queuedAt < $1.queuedAt }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            pending = []
        } catch {
            status = "Pending meals are temporarily unavailable."
        }
    }

    func retry(_ request: PendingMealAnalysis, store: MealStore) throws {
        guard running != request.id, var job = pending.first(where: { $0.id == request.id }) else { return }
        job.failure = nil
        try write(job)
        reload()
        Task { await process(store: store) }
    }

    func discard(_ request: PendingMealAnalysis) throws {
        guard running != request.id else { return }
        try remove(request)
        reload()
    }

    func process(store: MealStore) async {
        if let worker {
            await worker.value
            return
        }
        let task = Task {
            defer { worker = nil }
            await drain(store: store)
        }
        worker = task
        // If the system cancels an App Intent, keep its saved input for the next run.
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func drain(store: MealStore) async {
        reload()
        guard pending.contains(where: { $0.failure == nil }) else { return }
        ChatGPTAccount.shared.recheckConnection()
        let application = UIApplication.shared
        let background = application.beginBackgroundTask(withName: "Analyze meal") { [weak self] in
            Task { @MainActor in self?.worker?.cancel() }
        }
        defer {
            if background != .invalid { application.endBackgroundTask(background) }
            running = nil
            isSaving = false
        }

        while !Task.isCancelled, var job = pending.first(where: { $0.failure == nil }) {
            running = job.id
            isSaving = false
            status = nil
            var activity: String?
            do {
                let existingMeal: Meal?
                if let recalculation = job.recalculation {
                    guard let meal = try store.mealAwaitingRecalculation(id: recalculation.mealID, requestID: job.id) else {
                        try remove(job)
                        reload()
                        continue
                    }
                    existingMeal = meal
                } else {
                    existingMeal = nil
                }
                if job.analyzedJSON == nil, !ChatGPTAccount.shared.isConnected {
                    status = "Connect ChatGPT to analyze pending meals."
                    return
                }
                if job.showsLiveActivity == true { activity = await MealActivityController.start() }
                if job.recalculation == nil, try store.hasImported(key: job.captureKey, digest: job.digest) {
                    try remove(job)
                    await MealActivityController.cancel(activity)
                    reload()
                    continue
                }
                let response: ChatGPTAPI.AnalysisResult
                let saved = job.analyzedJSON
                if let saved {
                    response = try ChatGPTAPI.AnalysisResult(json: saved, sources: job.analysisSources ?? [],
                                                             referencePhoto: job.referencePhoto)
                } else if let recalculation = job.recalculation, let existingMeal {
                    response = try await ChatGPTAccount.shared.analyze(photos: existingMeal.photoData.map { [$0] } ?? [],
                        text: recalculation.input(for: existingMeal), prompt: Self.recalculationPrompt())
                } else {
                    let photos = [job.photo].compactMap { $0 } + (job.additionalPhotos ?? [])
                    var prompt = try Self.prompt()
                    if photos.count > 1 {
                        prompt += "\nTreat all photos and the description as one meal. Combine distinct foods, but do not count multiple views of the same food or its label twice."
                    }
                    response = try await ChatGPTAccount.shared.analyze(photos: photos, text: job.text,
                        prompt: prompt, lookUpPhoto: photos.isEmpty && job.text != nil)
                }
                if saved == nil {
                    job.analyzedJSON = response.json
                    job.analysisSources = response.sources.isEmpty ? nil : response.sources
                    job.referencePhoto = response.referencePhoto
                    try write(job)
                }
                try Task.checkCancellation()
                isSaving = true
                if let recalculation = job.recalculation {
                    try store.applyRecalculation(id: recalculation.mealID, requestID: job.id, comment: recalculation.comment,
                                                 analysis: response.meal, sources: response.sources)
                    try remove(job)
                    reload()
                    continue
                }
                await MealActivityController.saving(activity)
                let outcome = try store.insert(analysis: response.meal, photo: job.photo, captureKey: job.captureKey,
                                               digest: job.digest, capturedAt: job.capturedAt,
                                               mealID: job.id, inputText: job.text, sources: response.sources,
                                               referencePhoto: response.referencePhoto)
                try remove(job)
                reload()
                await MealActivityController.finish(activity, outcome: outcome)
                await store.syncHealth()
            } catch {
                if Task.isCancelled || error is CancellationError {
                    await MealActivityController.cancel(activity)
                    return
                }
                let description = error.localizedDescription
                status = description
                await MealActivityController.fail(activity, error: error)
                if job.recalculation != nil {
                    if let accountError = error as? ChatGPTError, accountError.needsSignIn,
                       !ChatGPTAccount.shared.isConnected { return }
                } else if let accountError = error as? ChatGPTError, accountError.needsSignIn || accountError.isRetryable {
                    return
                }
                if job.recalculation == nil && (error is URLError || job.analyzedJSON != nil) { return }
                job.failure = description
                do {
                    try write(job)
                    reload()
                    if job.recalculation != nil { status = nil }
                } catch {
                    status = error.localizedDescription
                    return
                }
            }
        }
    }

    private func write(_ request: PendingMealAnalysis) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(request).write(to: url(for: request),
                                                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func remove(_ request: PendingMealAnalysis) throws {
        do { try FileManager.default.removeItem(at: url(for: request)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }

    private func url(for request: PendingMealAnalysis) -> URL {
        directory.appending(path: request.id.uuidString + ".json")
    }

    private static func prompt() throws -> String {
        guard let url = Bundle.main.url(forResource: "ManualMeal-Prompt", withExtension: "txt"),
              let detailURL = Bundle.main.url(forResource: "Additional-Nutrients-Prompt", withExtension: "txt") else {
            throw MealImportError.invalid("The meal analysis instructions could not be loaded.")
        }
        return try String(contentsOf: url, encoding: .utf8) + "\n\n" + String(contentsOf: detailURL, encoding: .utf8)
    }

    private static func recalculationPrompt() throws -> String {
        try prompt() + "\n\n" + """
        Recalculate one existing diary meal. Use the latest user correction for facts about what was eaten.
        Keep prior corrections to the portion and ingredients unless the latest correction supersedes them.
        When older evidence conflicts with the corrected portion or ingredients in the current diary entry, prefer the corrected details.
        Use the original description and photo for remaining details.
        The previous estimate is context, not a nutrition label. Do not count the description, photo and diary entry as separate servings.
        Return a complete new estimate for the whole consumed meal, in the same JSON schema.
        """
    }
}
