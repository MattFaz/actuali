import SwiftUI

/// The pages pushed on the signed-out onboarding stack.
enum OnboardingStep: Hashable {
    case getStarted, server, customHeaders, clientCertificate
}

/// Shown in place of the tabs while no budget is open: first run, after
/// Disconnect, or once the open budget is removed. The tabs have nothing to
/// show without a budget, so this introduces the app and leads to a server
/// sign-in or the demo (#944).
struct OnboardingView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @State private var path: [OnboardingStep] = []

    var body: some View {
        Group {
            // Signed in, picking a budget is all that's left, so the list is
            // the root: Back to a password form that already worked would
            // only offer to sign in again.
            if budgetStore.isConnected {
                NavigationStack {
                    OnboardingBudgetsView()
                }
            } else {
                NavigationStack(path: $path) {
                    OnboardingIntroView { path.append(.getStarted) }
                        .navigationDestination(for: OnboardingStep.self) { step in
                            switch step {
                            case .getStarted:
                                OnboardingGetStartedView { path.append(.server) }
                            case .server:
                                OnboardingServerView()
                            case .customHeaders:
                                CustomHeadersEditor(headers: $budgetStore.customHeaders)
                            case .clientCertificate:
                                ClientCertificateSettingsView(budgetStore: budgetStore)
                            }
                        }
                }
            }
        }
        .onChange(of: budgetStore.isConnected) { _, _ in
            path.removeAll()
        }
        .animation(.default, value: budgetStore.isConnected)
    }
}

// MARK: - Introduction

private struct OnboardingIntroView: View {
    let onContinue: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 40) {
                VStack(spacing: 16) {
                    OnboardingAppIcon(size: 100)
                    Text("Welcome to Actuali")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("A native app for Actual Budget.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)

                VStack(alignment: .leading, spacing: 26) {
                    OnboardingFeatureRow(
                        symbol: "chart.pie.fill",
                        title: "Your budget at a glance",
                        text: "Categories, accounts and reports, built for touch."
                    )
                    OnboardingFeatureRow(
                        symbol: "arrow.triangle.2.circlepath",
                        title: "In sync with your server",
                        text: "Changes sync both ways with your Actual Budget server."
                    )
                    OnboardingFeatureRow(
                        symbol: "wifi.slash",
                        title: "Works offline",
                        text: "Add transactions anywhere. They sync when you're back online."
                    )
                    OnboardingFeatureRow(
                        symbol: "key.fill",
                        title: "No account needed",
                        text: "Just use your own Actual Server."
                    )
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 56)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        // Lays out its own edges, so it opts out of the root side margin.
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .onboardingBottomBar {
            Button(action: onContinue) {
                Text("Continue")
                    .frame(maxWidth: .infinity)
            }
            .onboardingProminentButton()
            .accessibilityIdentifier("onboarding.continue")
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
    }
}

private struct OnboardingFeatureRow: View {
    let symbol: String
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var iconWidth = 40.0

    var body: some View {
        // At accessibility sizes a scaled icon beside the text leaves the
        // text a sliver of the width, so the icon goes on top.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : iconWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Get started

private let installGuideURL = URL(string: "https://actualbudget.org/docs/install/")!

private struct OnboardingGetStartedView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    let onConnect: () -> Void

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    Image("ActualiMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 52, height: 52)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Get Started")
                        .font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Connect to your Actual Budget server, or try Actuali with sample data first.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            Section {
                Button(action: onConnect) {
                    OnboardingOptionRow(
                        symbol: "server.rack",
                        tile: .accentColor,
                        title: "Connect to Your Server",
                        text: "Enter the address and password you use for Actual Budget, or sign in with OpenID."
                    )
                }
                .accessibilityIdentifier("onboarding.connectServer")
            } footer: {
                // A Link in a footer is laid out like a button, centred and in
                // body text, so it is given the footer's look by hand.
                Link("New to Actual Budget? Learn how to set up a server.", destination: installGuideURL)
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("onboarding.installGuide")
            }

            Section {
                DisclosureGroup {
                    Button {
                        Task { await budgetStore.loadDemoData() }
                    } label: {
                        LabeledContent("Envelope budget", value: String(localized: "Give the money you have a job."))
                    }
                    .accessibilityIdentifier("onboarding.demo.envelope")
                    Button {
                        Task { await budgetStore.loadDemoData(tracking: true) }
                    } label: {
                        LabeledContent("Tracking budget", value: String(localized: "Compare spending with your plan."))
                    }
                    .accessibilityIdentifier("onboarding.demo.tracking")
                } label: {
                    OnboardingOptionRow(
                        symbol: "binoculars.fill",
                        tile: .gray,
                        title: "Try Demo",
                        text: "Look around with sample data before you connect.",
                        showsChevron: false
                    )
                    .accessibilityIdentifier("onboarding.tryDemo")
                }
                .disabled(budgetStore.isLoading)
            } footer: {
                Text("The demo runs entirely on this device. It never connects to a server or touches a real budget.")
            }
        }
        .readableWidth()
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct OnboardingOptionRow: View {
    let symbol: String
    let tile: Color
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    var showsChevron = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title3) private var tileSize = 40.0

    var body: some View {
        // Same as the feature rows: at accessibility sizes the tile goes on
        // top, and the chevron goes, so the text keeps the full width.
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 14))
        layout {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: tileSize, height: tileSize)
                .background(tile, in: .rect(cornerRadius: 10))
                .accessibilityHidden(true)
            // Color.primary, not .primary: a List tints a button's label, and
            // the hierarchical styles would take that tint.
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
            }
            .multilineTextAlignment(.leading)
            if !stacked, showsChevron {
                Spacer(minLength: 0)
                // A list tints a button's label; a disclosure chevron is grey.
                Image(systemName: "chevron.right")
                    .font(.footnote.bold())
                    .foregroundStyle(Color(.tertiaryLabel))
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .contentShape(.rect)
    }
}

// MARK: - Shared pieces

/// The app icon, drawn rather than loaded: an Icon Composer icon has no image
/// the app can show.
private struct OnboardingAppIcon: View {
    let size: CGFloat

    var body: some View {
        // ponytail: the gradient copies AppIcon.icon's fill by hand; update
        // both together if the icon changes.
        RoundedRectangle(cornerRadius: size * 0.225)
            .fill(LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.427, green: 0.218, blue: 0.962),
                    Color(.displayP3, red: 0.192, green: 0.086, blue: 0.678),
                ],
                startPoint: .top,
                endPoint: .bottom
            ))
            .overlay {
                Image("ActualiMark")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
                    .padding(size * 0.2)
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.18), radius: 10, y: 5)
            .accessibilityHidden(true)
    }
}

extension View {
    /// The full-width call to action at the foot of an onboarding page.
    @ViewBuilder
    func onboardingProminentButton() -> some View {
        // The light-mode accent in both modes: dark mode's lighter accent
        // leaves too little contrast behind the button's white label.
        let tint = Color(.sRGB, red: 0.529, green: 0.098, blue: 0.878)
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent).controlSize(.large).tint(tint)
        } else {
            buttonStyle(.borderedProminent).controlSize(.large).tint(tint)
        }
    }

    /// Pins the page's buttons above the home indicator, over the content.
    @ViewBuilder
    func onboardingBottomBar(@ViewBuilder _ content: () -> some View) -> some View {
        let bar = content()
            .frame(maxWidth: 500)
            .padding(.horizontal, 32)
            .padding(.bottom, 8)
        if #available(iOS 26, *) {
            safeAreaBar(edge: .bottom) { bar }
        } else {
            safeAreaInset(edge: .bottom) { bar.frame(maxWidth: .infinity).background(.bar) }
        }
    }
}
