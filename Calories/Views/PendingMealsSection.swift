import SwiftUI

/// Uses the queued request's identity, which is retained by the saved diary meal.
struct PendingMealRow: View {
    let meal: PendingMealAnalysis
    let store: MealStore
    private let queue = MealAnalysisQueue.shared
    private let account = ChatGPTAccount.shared
    @State private var error: String?
    @State private var showingDetails = false
    @State private var showingSettings = false

    private var isRunning: Bool { queue.running == meal.id }
    private var interruption: String? {
        guard queue.running == nil,
              queue.pending.first(where: { $0.failure == nil })?.id == meal.id else { return nil }
        return queue.status
    }
    private var message: String? { error ?? meal.failure ?? interruption }
    private var needsConnection: Bool { !account.isConnected && meal.analyzedJSON == nil }
    private var statusColor: Color {
        message != nil && !needsConnection ? .red : Color(uiColor: .secondaryLabel)
    }
    private var status: String {
        if needsConnection { return "Sign in to continue" }
        if message != nil { return "Meal not added" }
        if isRunning { return queue.isSaving ? "Adding nutrition…" : "Analyzing meal…" }
        return "Waiting to analyze…"
    }

    var body: some View {
        Group {
            if isRunning {
                row
            } else {
                Button { showingDetails = true } label: { row }
                    .buttonStyle(.plain)
                    .accessibilityHint("Show details and actions for this pending meal")
            }
        }
        // Use neutral actions in the dialog; the destructive role supplies red for Remove.
        .tint(Color(uiColor: .label))
        .accessibilityIdentifier("pendingMeal-\(meal.id.uuidString)")
        .alert(needsConnection ? "Connect ChatGPT" : message != nil ? "Meal not added" : "Pending meal",
               isPresented: $showingDetails) {
            if needsConnection {
                Button("Connect ChatGPT") { showingSettings = true }
            } else if message != nil {
                Button("Try Again") {
                    run { try queue.retry(meal, store: store) }
                }
            }
            Button("Remove", role: .destructive) { run { try queue.discard(meal) } }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(message ?? (needsConnection
                ? "Connect ChatGPT to analyze this meal. Your input is saved."
                : "This meal is saved and waiting to be analyzed."))
        }
        .sheet(isPresented: $showingSettings) { SettingsView(store: store) }
    }

    private var row: some View {
        MealRowLayout(photo: meal.photo, capturedAt: meal.capturedAt, showsDisclosure: !isRunning) {
            if let text = meal.text {
                Text(text)
            } else {
                Text("Meal name pending")
                    .redacted(reason: .placeholder)
                    .accessibilityLabel("Meal name pending")
            }
        } subtitle: {
            HStack(spacing: 6) {
                if isRunning && !needsConnection {
                    ProgressView()
                        .progressViewStyle(.circular).controlSize(.mini)
                        .tint(statusColor)
                        .frame(width: 12, height: 12)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: message != nil || needsConnection ? "exclamationmark.circle" : "clock")
                        .accessibilityHidden(true)
                }
                Text(status)
            }
            .foregroundStyle(statusColor)
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

struct PendingMealsSection: View {
    let store: MealStore
    private let queue = MealAnalysisQueue.shared
    @State private var error: String?
    @State private var pendingDeletion: PendingMealAnalysis?

    var body: some View {
        let imports = queue.pending.filter { $0.recalculation == nil }
        if !imports.isEmpty {
            Section("Pending Meals") {
                if let message = error ?? queue.status {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(imports) { meal in
                    HStack {
                        VStack(alignment: .leading) {
                            Label(meal.photo == nil ? "Description" : "Photo",
                                  systemImage: meal.photo == nil ? "text.alignleft" : "photo")
                            Text(meal.capturedAt.formatted(date: .abbreviated, time: .shortened))
                                .foregroundStyle(.secondary).font(.caption)
                            if let failure = meal.failure { Text(failure).font(.caption) }
                        }
                        Spacer()
                        if queue.running == meal.id {
                            ProgressView()
                        } else if ChatGPTAccount.shared.isConnected || meal.analyzedJSON != nil {
                            Button("Retry", systemImage: "arrow.clockwise") {
                                run { try queue.retry(meal, store: store) }
                            }
                            .buttonStyle(.borderless).labelStyle(.iconOnly)
                        }
                    }
                    .swipeActions {
                        if queue.running != meal.id {
                            Button("Remove", role: .destructive) { pendingDeletion = meal }
                        }
                    }
                }
            }
            .confirmationDialog("Remove this pending meal?", isPresented: Binding(
                get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
            ), presenting: pendingDeletion) { meal in
                Button("Remove", role: .destructive) { run { try queue.discard(meal) } }
            }
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
