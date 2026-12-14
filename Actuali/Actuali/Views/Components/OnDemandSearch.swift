import SwiftUI

/// The capsule search field used on iOS versions before the native minimized
/// toolbar search is available.
struct CapsuleSearchField: View {
    @Binding var text: String
    @FocusState.Binding var isFocused: Bool
    let prompt: LocalizedStringKey
    let accessibilityPrefix: String

    var body: some View {
        PickerSearchBar(text: $text, clearButtonIdentifier: "\(accessibilityPrefix).searchClear") {
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($isFocused)
                .accessibilityIdentifier("\(accessibilityPrefix).searchField")
                .onSubmit { isFocused = false }
                // The field is inserted only when search is presented.
                .task { isFocused = true }
        }
    }
}

/// Uses the system's minimized Liquid Glass search control on iOS 26+, with
/// `CapsuleSearchField` as a fallback on older supported OS versions.
struct OnDemandSearchModifier: ViewModifier {
    @Binding var text: String
    @Binding var isPresented: Bool
    @FocusState.Binding var isFocused: Bool
    let prompt: LocalizedStringKey
    let accessibilityPrefix: String
    /// False shows the whole field, which can be opened from code; the
    /// minimized control ignores that.
    var minimized = true

    /// iOS 27.0–27.2 break a minimized toolbar search inside a `TabView`: once
    /// opened it cannot be dismissed (developer.apple.com/forums/thread/845737).
    /// Fixed in 27.3, so those releases get the fallback.
    nonisolated static func usesNativeSearch(_ os: OperatingSystemVersion) -> Bool {
        let version = (os.majorVersion, os.minorVersion)
        return version >= (26, 0) && (version < (27, 0) || version >= (27, 3))
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), Self.usesNativeSearch(ProcessInfo.processInfo.operatingSystemVersion) {
            content
                .searchable(
                    text: $text,
                    isPresented: $isPresented,
                    placement: .toolbar,
                    prompt: Text(prompt)
                )
                .searchFocused($isFocused)
                .searchToolbarBehavior(minimized ? .minimize : .automatic)
                .onChange(of: isPresented) { _, presented in
                    guard !presented else { return }
                    isFocused = false
                    text = ""
                }
        } else {
            content
                .safeAreaInset(edge: .top, spacing: 0) {
                    if isPresented {
                        CapsuleSearchField(
                            text: $text,
                            isFocused: $isFocused,
                            prompt: prompt,
                            accessibilityPrefix: accessibilityPrefix
                        )
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            isPresented.toggle()
                            if !isPresented {
                                isFocused = false
                                text = ""
                            }
                        } label: {
                            Image(systemName: isPresented ? "xmark" : "magnifyingglass")
                        }
                        .accessibilityLabel(isPresented ? Text("Cancel Search") : Text(prompt))
                        .accessibilityIdentifier("\(accessibilityPrefix).search")
                    }
                }
        }
    }
}

extension View {
    func onDemandSearch(
        text: Binding<String>,
        isPresented: Binding<Bool>,
        isFocused: FocusState<Bool>.Binding,
        prompt: LocalizedStringKey,
        accessibilityPrefix: String,
        minimized: Bool = true
    ) -> some View {
        modifier(
            OnDemandSearchModifier(
                text: text,
                isPresented: isPresented,
                isFocused: isFocused,
                prompt: prompt,
                accessibilityPrefix: accessibilityPrefix,
                minimized: minimized
            )
        )
    }
}
