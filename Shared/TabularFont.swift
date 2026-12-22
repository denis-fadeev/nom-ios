import CoreText
import SwiftUI
import UIKit

extension Font {
    static func tabularSystem(size: CGFloat, weight: UIFont.Weight,
                              design: UIFontDescriptor.SystemDesign = .default) -> Font {
        let systemFont = UIFont.systemFont(ofSize: size, weight: weight)
        let descriptor = systemFont.fontDescriptor.withDesign(design) ?? systemFont.fontDescriptor
        let font = UIFont(descriptor: descriptor, size: size) as CTFont
        // SF Pro's cv12 gives the tabular one a base without changing its advance.
        let features = CTFontDescriptorCreateWithAttributes([
            kCTFontFeatureSettingsAttribute as String: ["tnum", "cv12"]
        ] as CFDictionary)
        return Font(CTFontCreateCopyWithAttributes(font, 0, nil, features))
    }
}
