import SafariServices
import SwiftUI

struct SettingsView: View {
    let store: MealStore
    @AppStorage("latestCaloriesBuild") private var latestBuild = 0
    @AppStorage("seenCaloriesBuild") private var seenBuild = 0
    @Environment(\.dismiss) private var dismiss
    @State private var fields = NutritionFields(Nutrition())
    @State private var fiber = NutritionInput.text(DailyTargets.defaultFiber)
    @State private var loaded = false
    @State private var error: String?
    @State private var showingSetup = false
    @State private var showingUpdate = false

    var body: some View {
        NavigationStack {
            Form {
                if latestBuild > AppRelease.installed {
                    Section {
                        Button { showingUpdate = true } label: {
                            HStack {
                                Label {
                                    Text("Update App")
                                } icon: {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .foregroundStyle(.red)
                                }
                                Spacer()
                                Image(systemName: "chevron.forward")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                    }
                }
                Section {
                    NutritionFieldRows(fields: $fields)
                    HStack {
                        Text("Fiber")
                        Spacer()
                        TextField("Fiber", text: $fiber).keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing).frame(maxWidth: 120)
                            .accessibilityIdentifier("fiberTargetField")
                        Text("g").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Your Daily Targets").font(.headline).foregroundStyle(.primary).textCase(nil)
                } footer: {
                    Text("Set the goals that work for you. You can change them anytime. Each day starts at 4:00 AM.")
                }
                Section {
                    ChatGPTPlanRow()
                    AppleHealthRows(store: store)
                    Button { showingSetup = true } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Log Meals with iPhone Camera")
                            Text("Set up automatic meal logging")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("setupAutomation")
                } footer: {
                    Text("Nom! sends meal photos and descriptions to ChatGPT for analysis. Each estimate counts toward your plan’s usage limits. Your diary is stored on this iPhone.")
                }
                PendingMealsSection(store: store)
                if let error { Section { Text(error).foregroundStyle(.red) } }
                Link("Privacy Policy", destination: URL(string: "https://nom.fadeev.fun/privacy")!)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .tint(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            .fullScreenCover(isPresented: $showingSetup) { SetupView() }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        do {
                            guard let value = NutritionInput.number(fiber) else {
                                throw MealImportError.invalid("Enter your fiber target in grams.")
                            }
                            try store.updateTargets(fields.value(), fiber: value)
                            dismiss()
                        }
                        catch { self.error = error.localizedDescription }
                    } label: {
                        Text("Save").primaryActionLabel()
                    }
                    .primaryActionStyle()
                    .disabled(!loaded)
                    .accessibilityIdentifier("saveTargets")
                }
            }
            .task {
                do {
                    let goals = try store.targets()
                    fields = NutritionFields(goals.nutrition)
                    fiber = NutritionInput.text(goals.fiber)
                    loaded = true
                }
                catch { self.error = error.localizedDescription }
            }
        }
        .onChange(of: latestBuild, initial: true) { _, build in
            if build > max(AppRelease.installed, seenBuild) {
                seenBuild = build
            }
        }
        .sheet(isPresented: $showingUpdate) {
            UpdateBrowser()
                .ignoresSafeArea()
        }
    }
}

private struct UpdateBrowser: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: AppRelease.site.appending(path: "update"))
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
