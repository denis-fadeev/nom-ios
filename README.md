# Nom! for iPhone

A SwiftUI meal diary with SwiftData storage, Live Activities and optional nutrition export to Apple Health. This source snapshot is based on version 1.0 (253).

## Build

1. Install Xcode with the iOS 26 SDK or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
2. Run `xcodegen generate` from the repository root and open `Calories.xcodeproj`.
3. Select the Calories scheme and an iPhone simulator. Run with ⌘R or test with ⌘U.

For a device, choose unique bundle identifiers for the app and extension in project.yml, regenerate, and select your own signing team with HealthKit support. Use a unique callback scheme throughout the project.

The public copy uses example identifiers and system symbols. Original artwork, signing files and the camera shortcut are omitted. The shortcut setup link opens Shortcuts only. Replace the branding, service links and privacy information before distributing a fork.

The ChatGPT integration requires separate access under [OpenAI’s terms for the integration](https://developers.openai.com/siwc/quickstart). Publishing this code does not establish eligibility or grant service access.

## License

[Noncommercial source-available license](LICENSE). Distributed forks must be free and publish their complete source under the same terms. No sales, ads, subscriptions or other monetization.
