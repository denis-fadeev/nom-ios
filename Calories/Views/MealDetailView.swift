import SwiftUI
import UIKit

struct MealDetailView: View {
    let meal: Meal
    let store: MealStore
    let onRepeat: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showingEditor = false
    @State private var showingRecalculation = false
    @State private var confirmingDelete = false
    @State private var didRepeat = false
    @State private var error: String?
    private let queue = MealAnalysisQueue.shared
    private let cardCornerRadius: CGFloat = 26

    private var recalculation: PendingMealAnalysis? { queue.recalculation(for: meal) }
    private var actionLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(spacing: 12) {
                    detailCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(Int(meal.calories.rounded())) kcal")
                                .calorieDisplayStyle()
                                .lineLimit(1).minimumScaleFactor(0.6)
                            if dynamicTypeSize.isAccessibilitySize {
                                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 18) {
                                    GridRow {
                                        nutrient("Protein", grams: meal.protein)
                                        nutrient("Fat", grams: meal.fat)
                                    }
                                    GridRow {
                                        nutrient("Carbs", grams: meal.carbs)
                                        nutrient("Fiber", grams: meal.fiber)
                                    }
                                }
                            } else {
                                HStack(alignment: .top, spacing: 14) {
                                    nutrient("Protein", grams: meal.protein)
                                    nutrient("Fat", grams: meal.fat)
                                    nutrient("Carbs", grams: meal.carbs)
                                    nutrient("Fiber", grams: meal.fiber)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 12)
                        Divider().padding(.horizontal, 16)
                        Text(meal.capturedAt, format: .dateTime.day().month(.wide).hour().minute())
                            .nutritionMetricFont().foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                        if let recalculation {
                            Divider().padding(.horizontal, 16)
                            MealRecalculationDetails(job: recalculation, store: store)
                                .padding(16)
                        }
                    }

                    GlassEffectContainer(spacing: 8) {
                        actionLayout {
                            Button {
                                guard !didRepeat else { return }
                                perform {
                                    try store.repeatMeal(meal)
                                    didRepeat = true
                                    onRepeat()
                                }
                            } label: {
                                actionLabel("Repeat", systemImage: "arrow.clockwise.circle.fill")
                            }
                            .disabled(didRepeat)
                            .accessibilityHint("Adds a copy of this meal with the current date and time.")
                            .accessibilityIdentifier("repeatMeal")

                            Button { showingEditor = true } label: {
                                actionLabel("Edit", systemImage: "pencil.circle.fill")
                            }
                            .accessibilityIdentifier("editMeal")

                            Button { showingRecalculation = true } label: {
                                actionLabel("Recalc", systemImage: "text.bubble.fill")
                            }
                            .accessibilityLabel("Recalculate meal")
                            .accessibilityIdentifier("recalculateMeal")

                            Button {
                                confirmingDelete = true
                            } label: {
                                actionLabel("Delete", systemImage: "trash.fill")
                            }
                            .accessibilityIdentifier("deleteMeal")
                            .confirmationDialog("Delete this meal?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                                Button("Delete", role: .destructive) { perform { try store.delete(meal); dismiss() } }
                                    .accessibilityIdentifier("confirmDeleteMeal")
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(recalculation != nil)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }

                if let data = meal.photoData, let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .clipShape(.rect(cornerRadius: cardCornerRadius))
                        .accessibilityLabel("Meal photo")
                }

                if recalculation == nil, let clarification = meal.clarification {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeading("Optional Question")
                        detailCard {
                            Text(clarification.question).font(.headline).padding(16)
                            ForEach(clarification.options, id: \.label) { option in
                                Divider().padding(.leading, 16)
                                Button {
                                    perform { try store.resolve(meal, option: option) }
                                } label: {
                                    HStack {
                                        Text(option.label).foregroundStyle(.tint)
                                        Spacer()
                                        Text("\(Int(option.calories)) kcal").foregroundStyle(.secondary)
                                    }
                                    .padding(16).contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                            }
                            Divider().padding(.leading, 16)
                            Button {
                                perform { try store.resolve(meal, option: nil) }
                            } label: {
                                Text("Keep This Estimate")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16).contentShape(.rect)
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        Text("The meal is already logged. Answer only if you want to refine it.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    sectionHeading("Estimate")
                    detailCard {
                        Text(estimateSummary).padding(16)
                        if !meal.components.isEmpty {
                            Divider().padding(.leading, 16)
                            Text(meal.components.joined(separator: " · ")).foregroundStyle(.secondary).padding(16)
                        }
                        if let comment = meal.lastRecalculationComment {
                            Divider().padding(.leading, 16)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Last correction").font(.subheadline).foregroundStyle(.secondary)
                                Text(comment)
                            }
                            .padding(16)
                        }
                        Divider().padding(.leading, 16)
                        LabeledContent("Original range", value: "\(Int(meal.calorieMin))–\(Int(meal.calorieMax)) kcal")
                            .padding(16)
                        Divider().padding(.leading, 16)
                        LabeledContent("Confidence", value: confidence).padding(16)
                        if meal.isEdited {
                            Divider().padding(.leading, 16)
                            Label("Edited by you", systemImage: "pencil").foregroundStyle(.secondary).padding(16)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(meal.name).navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingEditor) { MealEditorView(meal: meal, store: store) }
        .sheet(isPresented: $showingRecalculation) { RecalculateMealView(meal: meal, store: store) }
        .alert("Couldn't Save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }
    private var estimateSummary: AttributedString {
        var summary = AttributedString(meal.summary)
        for source in meal.analysisSources {
            var link = AttributedString(source.title)
            link.link = source.url
            summary += AttributedString("\n") + link
        }
        return summary
    }

    private func actionLabel(_ title: String, systemImage: String) -> some View {
        let label = VStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.title2.weight(.bold))
                .accessibilityHidden(true)
            Text(title).nutritionMetricFont()
        }
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                label.frame(maxWidth: .infinity).padding(.vertical, 12)
            } else {
                label.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .aspectRatio(1, contentMode: .fit)
            }
        }
        .contentShape(.rect(cornerRadius: cardCornerRadius))
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: cardCornerRadius))
    }

    private func nutrient(_ title: String, grams: Double?) -> some View {
        let amount = grams.map(NutritionDisplay.wholeGrams)
        return VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(amount.map { "\($0) g" } ?? "—")
        }
        .nutritionMetricFont()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(amount.map { "\($0) grams" } ?? "Unknown")
        .accessibilityIdentifier("meal\(title)")
    }

    private func detailCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: cardCornerRadius))
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).nutritionSectionHeading().foregroundStyle(.secondary)
            .textCase(.uppercase).padding(.horizontal, 16)
    }

    private var confidence: String {
        switch meal.confidence { case "high": "High"; case "low": "Low"; default: "Medium" }
    }
    private func perform(_ operation: () throws -> Void) {
        do { try operation() } catch { self.error = error.localizedDescription }
    }
}

struct MealEditorView: View {
    let meal: Meal
    let store: MealStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var capturedAt: Date
    @State private var fields: NutritionFields
    @State private var fiber: String
    @State private var error: String?

    init(meal: Meal, store: MealStore) {
        self.meal = meal
        self.store = store
        _name = State(initialValue: meal.name)
        _capturedAt = State(initialValue: meal.capturedAt)
        _fields = State(initialValue: NutritionFields(meal.nutrition))
        _fiber = State(initialValue: meal.fiber.map(NutritionInput.text) ?? "")
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    DatePicker("Time", selection: $capturedAt, in: ...Date.now)
                }
                NutritionFieldsView(fields: $fields)
                Section {
                    HStack {
                        Text("Fiber")
                        Spacer()
                        TextField("Unknown", text: $fiber)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .frame(maxWidth: 120).accessibilityIdentifier("fiberField")
                        Text("g").foregroundStyle(.secondary)
                    }
                } footer: { Text("Leave blank if the amount is unknown.") }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("Edit Meal").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        do {
                            try store.edit(meal, name: name, nutrition: fields.value(), fiber: fiberValue(), capturedAt: capturedAt)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    } label: {
                        Text("Save").primaryActionLabel()
                    }
                    .primaryActionStyle()
                    .accessibilityIdentifier("saveMeal")
                }
            }
        }
    }

    private func fiberValue() throws -> Double? {
        guard !fiber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let value = NutritionInput.number(fiber) else {
            throw MealImportError.invalid("Enter fiber in grams or leave the field blank.")
        }
        return value
    }
}

struct NutritionFields {
    var calories: String
    var protein: String
    var fat: String
    var carbs: String
    init(_ value: Nutrition) {
        calories = NutritionInput.text(value.calories)
        protein = NutritionInput.text(value.protein)
        fat = NutritionInput.text(value.fat)
        carbs = NutritionInput.text(value.carbs)
    }
    func value() throws -> Nutrition {
        guard let calories = NutritionInput.number(calories), let protein = NutritionInput.number(protein),
              let fat = NutritionInput.number(fat), let carbs = NutritionInput.number(carbs) else {
            throw MealImportError.invalid("Enter a number in each of the four fields.")
        }
        return try Nutrition(calories: calories, protein: protein, fat: fat, carbs: carbs).validated()
    }
}

struct NutritionFieldsView: View {
    @Binding var fields: NutritionFields
    var body: some View {
        Section {
            NutritionFieldRows(fields: $fields)
        }
    }
}

struct NutritionFieldRows: View {
    @Binding var fields: NutritionFields
    var body: some View {
        Group {
            numberField("Calories", unit: "kcal", text: $fields.calories, id: "caloriesField")
            numberField("Protein", unit: "g", text: $fields.protein, id: "proteinField")
            numberField("Fat", unit: "g", text: $fields.fat, id: "fatField")
            numberField("Carbs", unit: "g", text: $fields.carbs, id: "carbsField")
        }
    }
    private func numberField(_ label: String, unit: String, text: Binding<String>, id: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label, text: text).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .frame(maxWidth: 120).accessibilityIdentifier(id)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}
