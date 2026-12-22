import SwiftUI
import UIKit

enum MealThumbnailStyle {
    static func shape(side: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: side * 0.24)
    }
}

enum MealRowMetrics {
    static let inset: CGFloat = 16
    static let thumbnail: CGFloat = 62
    static let spacing: CGFloat = 12
    static let textInset = inset + thumbnail + spacing
}

/// Shared geometry keeps queued, failed and completed meals aligned in the diary.
struct MealRowLayout<Title: View, Subtitle: View>: View {
    @Environment(\.displayScale) private var displayScale
    let photo: Data?
    let capturedAt: Date?
    var needsReview = false
    var showsDisclosure = true
    var titleLines = 1
    var subtitleLines = 1
    @ViewBuilder var title: () -> Title
    @ViewBuilder var subtitle: () -> Subtitle

    var body: some View {
        let shape = MealThumbnailStyle.shape(side: MealRowMetrics.thumbnail)
        HStack(alignment: .center, spacing: MealRowMetrics.spacing) {
            MealPhoto(data: photo)
                .frame(width: MealRowMetrics.thumbnail, height: MealRowMetrics.thumbnail)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.black.opacity(0.2), lineWidth: 1 / displayScale) }
            VStack(alignment: .leading, spacing: 5) {
                title()
                    .font(.body.weight(.medium))
                    .lineLimit(titleLines).truncationMode(.tail)
                subtitle()
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(subtitleLines)
                if capturedAt != nil || needsReview {
                    HStack(spacing: 8) {
                        if let capturedAt { Text(capturedAt, style: .time) }
                        if needsReview { Text("Quick question").foregroundStyle(.red) }
                    }
                    .font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Keep the same text width while a pending meal is being analyzed.
            .padding(.trailing, MealRowMetrics.spacing + 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            if showsDisclosure {
                MealDisclosureIndicator()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, MealRowMetrics.inset).padding(.vertical, 12)
        .contentShape(.rect)
    }
}

// The diary uses a LazyVStack, so SwiftUI does not supply a List accessory.
private struct MealDisclosureIndicator: UIViewRepresentable {
    func makeUIView(context: Context) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundConfiguration = .clear()
        cell.backgroundColor = .clear
        cell.isUserInteractionEnabled = false
        // SwiftUI owns the row insets, including the trailing disclosure margin.
        cell.directionalLayoutMargins = .zero
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func updateUIView(_ cell: UITableViewCell, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITableViewCell, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
