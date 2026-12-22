import SwiftUI

struct SetupView: View {
    private let onFinish: (() -> Void)?
    private let startAtSignIn: Bool

    init(startAtSignIn: Bool = false, onFinish: (() -> Void)? = nil) {
        self.startAtSignIn = startAtSignIn
        self.onFinish = onFinish
        _step = State(initialValue: startAtSignIn ? 0 : 1)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage("chatgpt.hasExplainedPlan") private var explainedPlan = false
    @State private var step: Int
    @State private var error: String?
    @State private var openedAutomation = false
    private let account = ChatGPTAccount.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                ForEach((startAtSignIn ? 0 : 1)..<3) { index in
                    Circle().fill(index == step ? Color.primary : Color.secondary.opacity(0.25))
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.vertical, 24)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(startAtSignIn ? step + 1 : step) of \(startAtSignIn ? 3 : 2)")

            GeometryReader { space in
                ScrollView {
                    VStack(spacing: 20) {
                        Image(systemName: ["bubble.left", "camera", "square.stack"][step])
                            .resizable().frame(width: 92, height: 92)
                            .clipShape(.rect(cornerRadius: 21, style: .continuous))
                            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                            .accessibilityHidden(true)
                            .padding(.bottom, 8)
                        Text(["Connect ChatGPT", "Use your iPhone camera", "Turn on automation"][step])
                            .font(.system(.title, design: .default, weight: .bold))
                        Group {
                            switch step {
                            case 0:
                                Text("ChatGPT estimates calories and nutrients from photos or descriptions. Each estimate counts toward your usage limits.")
                                if account.isConnected {
                                    Label("ChatGPT connected", systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(.primary)
                                }
                            case 1:
                                Text("Take a photo and close Camera. Your iPhone checks the photo on-device. Nom! sends it to ChatGPT only if your iPhone detects food or a drink.")
                            default:
                                Text("Turn on Calories Camera in Shortcuts.")
                                Image(systemName: "gearshape")
                                    .resizable().scaledToFit()
                                    .frame(maxWidth: 365)
                                    .clipShape(.rect(cornerRadius: 24, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 24).stroke(.secondary.opacity(0.16)))
                                    .accessibilityHidden(true)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, minHeight: space.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(step)
            }

            VStack(spacing: 10) {
                Button(action: proceed) {
                    Text(actionTitle).fontWeight(.semibold).primaryActionLabel().frame(maxWidth: .infinity)
                }
                .primaryActionStyle()
                .controlSize(.large)
                .disabled(step == 0 && account.isSigningIn)
                .accessibilityIdentifier(["connectChatGPT", "installShortcut", "openAutomations"][step])
                if step == 1 {
                    Button { step = 2 } label: {
                        Text("Already added").fontWeight(.semibold)
                            .foregroundStyle(.black).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.white)
                    .controlSize(.large)
                }
                if step > 0 {
                    Button(step == 2 && openedAutomation ? "Done" : "Maybe later") {
                        if let onFinish { onFinish() } else { dismiss() }
                    }
                    .foregroundStyle(.primary)
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("dismissShortcutSetup")
                }
            }
            .buttonStyle(.plain)
            .font(.body)
            .padding(.vertical, 12)
        }
        .padding(.horizontal, 24)
        .onAppear {
            if !startAtSignIn && !ProcessInfo.processInfo.arguments.contains("-ui-testing") {
                UserDefaults.standard.set(true, forKey: ShortcutInstallation.hasSeenSetupKey)
            }
        }
        .alert("Setup", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private var actionTitle: String {
        switch step {
        case 0:
            if account.isSigningIn { return "Connecting…" }
            return account.isConnected ? "Continue" : "Continue with ChatGPT"
        case 1: return "Add Shortcut"
        default: return "Open Automations"
        }
    }

    private func proceed() {
        switch step {
        case 0:
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-ui-testing") { step = 1; return }
            #endif
            if account.isConnected { step = 1; return }
            Task {
                do {
                    try await account.signIn()
                    if account.isConnected {
                        explainedPlan = true
                    } else {
                        error = "ChatGPT didn’t grant access to your plan."
                    }
                } catch { self.error = error.localizedDescription }
            }
        case 1:
            openURL(ShortcutInstallation.cameraURL) { accepted in
                if accepted { step = 2 }
                else { error = "Couldn’t open the shortcut. Please try again." }
            }
        default:
            openURL(URL(string: "shortcuts://automations")!) { accepted in
                if accepted { openedAutomation = true }
                else { error = "Open Shortcuts and choose Automation in the Library." }
            }
        }
    }
}
