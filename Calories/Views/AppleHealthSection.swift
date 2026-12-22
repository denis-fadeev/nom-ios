import SwiftUI

struct AppleHealthRows: View {
    let store: MealStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var isRequestingAccess = false
    @State private var sendingHistory = false
    @State private var result: String?
    @State private var error: String?

    var body: some View {
        if let sync = store.healthSync, sync.isAvailable {
            let enabled = sync.isEnabled && sync.hasWriteAccess
            Toggle(isOn: Binding(get: { enabled }, set: { value in
                if value { enable(sync) } else { sync.pause() }
            })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sync with Apple Health")
                    Text("Log calories and nutrients")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .tint(.green)
            .disabled(isRequestingAccess || sendingHistory)
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active { sync.refreshAccess() }
            }
            .alert("Couldn’t Sync Meals", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }

            Button(action: sendHistory) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Send Past Meals to Apple Health")
                        Text(sendingHistory ? "Sending…" : result ?? "One-time sync")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if sendingHistory { ProgressView() }
                }
            }
            .disabled(!enabled || sync.isSyncing || isRequestingAccess || sendingHistory)
            .task(id: result) {
                guard result != nil else { return }
                do {
                    try await Task.sleep(for: .seconds(7))
                    result = nil
                } catch { return }
            }
            if enabled && sync.hasFailedWrites && !sync.isSyncing {
                Button("Retry Apple Health Sync") { Task { await store.syncHealth() } }
            }
        }
    }

    private func sendHistory() {
        guard !sendingHistory else { return }
        sendingHistory = true
        result = nil
        Task {
            defer { sendingHistory = false }
            do {
                switch try await store.syncPastMealsToHealth() {
                case .upToDate: result = "All meals are up to date"
                case .completed(let count):
                    result = count == 1 ? "Synced 1 meal" : "Synced \(count) meals"
                case .limitedAccess: result = "Some nutrients need write access in Apple Health."
                case .incomplete: result = "Sync incomplete. Try again."
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func enable(_ sync: AppleHealthSync) {
        isRequestingAccess = true
        Task {
            defer { isRequestingAccess = false }
            do {
                try await sync.enable()
                guard sync.hasWriteAccess else {
                    error = "Allow Nom! to write nutrition data in Apple Health, then try again."
                    return
                }
                await store.syncHealth()
            } catch { self.error = error.localizedDescription }
        }
    }
}
