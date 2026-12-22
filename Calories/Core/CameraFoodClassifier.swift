import Foundation
import Vision

enum CameraFoodClassifier {
    // Generic containers such as bottles, cups and plates never qualify on their own.
    private static let minimumConfidence: VNConfidence = 0.25

    static func containsFoodOrDrink(_ imageData: Data) throws -> Bool {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(data: imageData)
        try handler.perform([request])
        let observations = request.results ?? []
        if observations.contains(where: {
            ($0.identifier == "food" || $0.identifier == "drink") && $0.confidence >= minimumConfidence
        }) { return true }

        let topLabel = observations.max { $0.confidence < $1.confidence }?.identifier
        guard topLabel == "container" || observations.contains(where: {
            $0.identifier == "bottle" && $0.confidence >= 0.10
        }) else { return false }

        return try recognizeWaterLabel(with: handler)
    }

    private static func recognizeWaterLabel(with handler: VNImageRequestHandler) throws -> Bool {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US", "ru-RU"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.01
        try handler.perform([request])
        let lines = (request.results ?? []).compactMap { observation -> String? in
            guard let candidate = observation.topCandidates(1).first,
                  candidate.confidence >= 0.40 else { return nil }
            return candidate.string
        }
        return isWaterLabel(lines)
    }

    static func isWaterLabel(_ lines: [String]) -> Bool {
        let words = lines.joined(separator: " ").lowercased().split { !$0.isLetter }
        // OCR can read the Latin logo as Cyrillic КОВІ on a bilingual label.
        if words.contains(where: { $0.wholeMatch(of: #/[kк][oо][bвб][iіи]/#) != nil }) { return true }
        let text = " " + words.joined(separator: " ") + " "
        return ["минеральная вода", "питьевая вода", "mineral water", "drinking water",
                "sparkling water", "spring water", "purified water"].contains { text.contains(" \($0) ") }
    }
}
