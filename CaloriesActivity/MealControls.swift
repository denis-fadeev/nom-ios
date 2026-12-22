import SwiftUI
import WidgetKit

struct MealCameraControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "Nom.Meal.camera") {
            ControlWidgetButton(action: OpenMealInputIntent(.camera)) {
                Label("Take Photo", systemImage: "camera.fill")
            }
        }
        .displayName("Take Photo")
    }
}

struct MealLibraryControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "Nom.Meal.library") {
            ControlWidgetButton(action: OpenMealInputIntent(.library)) {
                Label("Choose Photo", systemImage: "photo.fill")
            }
        }
        .displayName("Choose Photo")
    }
}

struct MealDictationControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "Nom.Meal.dictation") {
            ControlWidgetButton(action: OpenMealInputIntent(.dictation)) {
                Label("Dictate Meal", systemImage: "mic.fill")
            }
        }
        .displayName("Dictate Meal")
    }
}

struct MealTextControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "Nom.Meal.text") {
            ControlWidgetButton(action: OpenMealInputIntent(.text)) {
                Label("Describe Meal", systemImage: "text.bubble.fill")
            }
        }
        .displayName("Describe Meal")
    }
}
