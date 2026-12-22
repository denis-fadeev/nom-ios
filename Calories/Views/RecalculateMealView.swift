import SwiftUI

struct RecalculateMealView: View {
    let meal: Meal
    let store: MealStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MealComposerView(purpose: .recalculate) { comment, _ in
            try MealAnalysisQueue.shared.enqueueRecalculation(for: meal, comment: comment, store: store)
            dismiss()
        }
    }
}

struct MealRecalculationStatus: View {
    let job: PendingMealAnalysis
    private let queue = MealAnalysisQueue.shared

    var needsConnection: Bool { job.analyzedJSON == nil && !ChatGPTAccount.shared.isConnected }
    var isRunning: Bool { queue.running == job.id }
    var failure: String? {
        if let failure = job.failure { return failure }
        guard queue.running == nil, queue.pending.first(where: { $0.failure == nil })?.id == job.id else { return nil }
        return queue.status
    }

    private var title: String {
        if needsConnection { return "Sign in to recalculate" }
        if failure != nil { return "Recalculation failed" }
        if isRunning { return queue.isSaving ? "Updating nutrition…" : "Recalculating meal…" }
        return "Waiting to recalculate…"
    }

    var body: some View {
        HStack(spacing: 6) {
            if isRunning && !needsConnection {
                ProgressView().progressViewStyle(.circular).controlSize(.mini)
                    .tint(Color(uiColor: .secondaryLabel))
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: failure != nil || needsConnection ? "exclamationmark.circle" : "clock")
                    .accessibilityHidden(true)
            }
            Text(title)
        }
        .foregroundStyle(failure != nil && !needsConnection ? Color.red : Color(uiColor: .secondaryLabel))
    }
}

struct MealRecalculationDetails: View {
    let job: PendingMealAnalysis
    let store: MealStore
    @State private var showingSettings = false
    @State private var error: String?

    var body: some View {
        let status = MealRecalculationStatus(job: job)
        VStack(alignment: .leading, spacing: 8) {
            status.font(.subheadline)
            if let comment = job.recalculation?.comment {
                Text(comment).font(.footnote)
            }
            if let message = error ?? (status.needsConnection ? nil : status.failure) {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            if !status.isRunning {
                ViewThatFits(in: .horizontal) {
                    HStack { actions(for: status) }
                    VStack(alignment: .leading) { actions(for: status) }
                }
                .buttonStyle(.borderless)
            }
        }
        .sheet(isPresented: $showingSettings) { SettingsView(store: store) }
    }

    @ViewBuilder private func actions(for status: MealRecalculationStatus) -> some View {
        if status.needsConnection {
            Button("Connect ChatGPT") { showingSettings = true }
        } else if status.failure != nil {
            Button("Try Again") { perform { try MealAnalysisQueue.shared.retry(job, store: store) } }
        }
        Button(status.failure != nil && !status.needsConnection ? "Dismiss" : "Cancel Request") {
            perform { try MealAnalysisQueue.shared.discard(job) }
        }
        .tint(.secondary)
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
