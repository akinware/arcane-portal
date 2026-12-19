import AppKit
import GamePortKit
import NXLibraryCore
import SwiftUI
import WebKit

/// Shared Selene overlay dialog for Epic Games and GOG sign-in.
/// Embeds a macOS WebKit authentication session that captures the OAuth callback automatically,
/// with an "Open in Browser" + full-redirect-URL paste fallback if the storefront blocks embedded sign-in.
struct GamePortStoreAuthDialog: View {
    @Environment(\.seleneCanvas) private var canvas
    let kind: StorefrontKind
    let gamepad: Notification.Name
    let onCancel: () -> Void
    let onConnect: (String) -> Void

    @State private var fallbackInput = ""
    @State private var showManualFallback = false
    @State private var isLoadingWebPage = true
    @State private var webErrorMessage: String?
    @FocusState private var fieldFocused: Bool

    private var storeKind: GamePortStoreAuthParser.Store {
        kind == .epic ? .epic : .gog
    }

    private var loginURL: URL {
        kind == .epic ? EpicStorefront.loginURL : GOGStorefront.loginURL
    }

    private var extractedFallbackCode: String? {
        GamePortStoreAuthParser.extractCode(from: fallbackInput, store: storeKind)
    }

    var body: some View {
        ZStack {
            SeleneTheme.scrim45.ignoresSafeArea().contentShape(Rectangle())
                .onTapGesture(perform: cancel)

            VStack(alignment: .leading, spacing: canvas.u(16)) {
                HStack(alignment: .center, spacing: canvas.u(12)) {
                    VStack(alignment: .leading, spacing: canvas.u(4)) {
                        Text(L10n.text(kind == .epic ? "Sign In to Epic Games" : "Sign In to GOG"))
                            .seleneFont(24, .semibold)
                            .foregroundColor(SeleneTheme.ink)
                        Text(L10n.text("Sign in below. Arcane Portal will connect your account automatically when finished."))
                            .seleneFont(14)
                            .foregroundColor(SeleneTheme.ink75)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    SelenePillButton(
                        title: "Open in Browser",
                        minWidth: 150,
                        height: 38,
                        horizontalPadding: 16,
                        focused: false
                    ) {
                        SoundEffectService.shared.play(.click)
                        NSWorkspace.shared.open(loginURL)
                        showManualFallback = true
                        fieldFocused = true
                    }
                }

                ZStack {
                    StorefrontAuthWebView(
                        url: loginURL,
                        store: storeKind,
                        onLoadingChange: { loading in
                            isLoadingWebPage = loading
                        },
                        onCapturedCode: { code in
                            SoundEffectService.shared.play(.click)
                            onConnect(code)
                        },
                        onLoadError: { message in
                            webErrorMessage = message
                            showManualFallback = true
                        }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous))

                    if isLoadingWebPage {
                        VStack(spacing: canvas.u(10)) {
                            ProgressView()
                            Text(L10n.text("Loading sign-in page…"))
                                .seleneFont(14, .medium)
                                .foregroundColor(SeleneTheme.ink75)
                        }
                        .padding(canvas.u(18))
                        .background(
                            RoundedRectangle(cornerRadius: canvas.u(12), style: .continuous)
                                .fill(SeleneTheme.glassSolid)
                        )
                    }
                }
                .frame(height: canvas.u(420))
                .overlay(
                    RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                        .strokeBorder(SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
                )

                if let webErrorMessage {
                    Text(webErrorMessage)
                        .seleneFont(13)
                        .foregroundColor(SeleneTheme.untested)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: canvas.u(10)) {
                    Button {
                        withAnimation(SeleneTheme.quick) {
                            showManualFallback.toggle()
                        }
                        if showManualFallback {
                            fieldFocused = true
                        }
                    } label: {
                        HStack(spacing: canvas.u(6)) {
                            SeleneDecorativeIcon(showManualFallback ? "chevron.down" : "chevron.right")
                                .seleneFont(12, .semibold)
                            Text(L10n.text("Signed in using your browser? Paste the redirect URL"))
                                .seleneFont(14, .medium)
                        }
                        .foregroundColor(SeleneTheme.ink75)
                    }
                    .buttonStyle(.plain)

                    if showManualFallback {
                        HStack(spacing: canvas.u(10)) {
                            TextField(
                                L10n.text(kind == .epic
                                    ? "Paste the full redirect URL or response from your browser"
                                    : "Paste the full redirect URL from your browser"),
                                text: $fallbackInput
                            )
                            .textFieldStyle(.plain)
                            .seleneFont(15, .regular, design: .monospaced)
                            .foregroundColor(SeleneTheme.ink)
                            .focused($fieldFocused)
                            .onSubmit(connectFallback)
                            .onExitCommand(perform: cancel)
                            .padding(.horizontal, canvas.u(14))
                            .padding(.vertical, canvas.u(10))
                            .background(
                                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                    .fill(SeleneTheme.glassLight)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                    .strokeBorder(fieldFocused ? SeleneTheme.focus.opacity(0.6) : SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
                            )

                            SelenePillButton(
                                title: "Connect",
                                minWidth: 112,
                                height: 40,
                                horizontalPadding: 18,
                                focused: false,
                                enabled: extractedFallbackCode != nil
                            ) {
                                connectFallback()
                            }
                        }
                    }
                }

                HStack {
                    Spacer()
                    SelenePillButton(title: "Cancel", minWidth: 130, height: 44, horizontalPadding: 22, focused: false) {
                        cancel()
                    }
                }
            }
            .padding(.horizontal, canvas.u(32))
            .padding(.vertical, canvas.u(26))
            .frame(width: canvas.u(760))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(28), style: .continuous)
                    .fill(SeleneTheme.glassCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: canvas.u(28), style: .continuous)
                    .strokeBorder(SeleneTheme.ink.opacity(0.16), lineWidth: max(1, canvas.u(1)))
            )
            .clipShape(RoundedRectangle(cornerRadius: canvas.u(28), style: .continuous))
            .shadow(color: .black.opacity(0.55), radius: canvas.u(30))
            .environment(\.seleneMinimumFont, 12)
        }
        .onExitCommand(perform: cancel)
        .onReceive(NotificationCenter.default.publisher(for: gamepad)) { note in
            guard let action = note.object as? GamepadAction else { return }
            if action == .cancel {
                cancel()
            }
        }
    }

    private func cancel() {
        SoundEffectService.shared.play(.back)
        onCancel()
    }

    private func connectFallback() {
        guard let code = extractedFallbackCode else {
            SoundEffectService.shared.play(.error)
            return
        }
        SoundEffectService.shared.play(.click)
        onConnect(code)
    }
}

/// Embedded macOS `WKWebView` that loads an Epic Games or GOG sign-in page and captures the OAuth callback automatically.
private struct StorefrontAuthWebView: NSViewRepresentable {
    let url: URL
    let store: GamePortStoreAuthParser.Store
    let onLoadingChange: (Bool) -> Void
    let onCapturedCode: (String) -> Void
    let onLoadError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            store: store,
            onLoadingChange: onLoadingChange,
            onCapturedCode: onCapturedCode,
            onLoadError: onLoadError
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let store: GamePortStoreAuthParser.Store
        let onLoadingChange: (Bool) -> Void
        let onCapturedCode: (String) -> Void
        let onLoadError: (String) -> Void
        private var didCaptureCode = false

        init(
            store: GamePortStoreAuthParser.Store,
            onLoadingChange: @escaping (Bool) -> Void,
            onCapturedCode: @escaping (String) -> Void,
            onLoadError: @escaping (String) -> Void
        ) {
            self.store = store
            self.onLoadingChange = onLoadingChange
            self.onCapturedCode = onCapturedCode
            self.onLoadError = onLoadError
        }

        private func deliverIfCaptured(_ code: String?) -> Bool {
            guard !didCaptureCode, let code, !code.isEmpty else { return false }
            didCaptureCode = true
            DispatchQueue.main.async { [onLoadingChange, onCapturedCode] in
                onLoadingChange(false)
                onCapturedCode(code)
            }
            return true
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if let targetURL = navigationAction.request.url,
               deliverIfCaptured(GamePortStoreAuthParser.extractCode(from: targetURL, store: store)) {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async { [onLoadingChange] in
                onLoadingChange(true)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async { [onLoadingChange] in
                onLoadingChange(false)
            }
            if let currentURL = webView.url,
               deliverIfCaptured(GamePortStoreAuthParser.extractCode(from: currentURL, store: store)) {
                return
            }
            // Epic's redirect endpoint renders JSON containing `authorizationCode` in the page body.
            if store == .epic, let host = webView.url?.host?.lowercased(), host.contains("epicgames.com") {
                webView.evaluateJavaScript("document.body ? document.body.innerText : ''") { [weak self] result, _ in
                    guard let self, let bodyText = result as? String else { return }
                    _ = self.deliverIfCaptured(GamePortStoreAuthParser.extractCode(from: bodyText, store: .epic))
                }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleError(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleError(error)
        }

        private func handleError(_ error: Error) {
            let nsError = error as NSError
            // Ignore benign cancellation / frame-interrupted errors triggered when we capture the redirect.
            if didCaptureCode || nsError.code == NSURLErrorCancelled || nsError.code == 102 {
                return
            }
            DispatchQueue.main.async { [onLoadingChange, onLoadError] in
                onLoadingChange(false)
                onLoadError(L10n.text("Could not complete embedded sign-in. Click Open in Browser, sign in there, and paste the full redirect URL below."))
            }
        }
    }
}

/// Selene glass overlay for adding any Windows Steam game by search query, App ID, or Store URL.
struct WindowsAddSteamOverlay: View {
    @Environment(\.seleneCanvas) private var canvas
    @Binding var searchText: String
    let isSearching: Bool
    let results: [SteamStore.SearchResult]
    let gamepad: Notification.Name
    let onSearch: () -> Void
    let onAdd: (SteamStore.SearchResult) -> Void
    let onClose: () -> Void

    @State private var focusedIndex = 0
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ZStack {
            SeleneTheme.scrim45.ignoresSafeArea().contentShape(Rectangle())
                .onTapGesture(perform: close)

            VStack(alignment: .leading, spacing: canvas.u(18)) {
                Text(L10n.text("Add Any Steam Windows Game"))
                    .seleneFont(26, .semibold)
                    .foregroundColor(SeleneTheme.ink)

                HStack(spacing: canvas.u(12)) {
                    TextField(L10n.text("Search Steam Store or paste App ID / URL…"), text: $searchText)
                        .textFieldStyle(.plain)
                        .seleneFont(16)
                        .foregroundColor(SeleneTheme.ink)
                        .focused($fieldFocused)
                        .onSubmit(onSearch)
                        .onExitCommand(perform: close)
                        .padding(.horizontal, canvas.u(14))
                        .padding(.vertical, canvas.u(11))
                        .background(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                .fill(SeleneTheme.glassLight)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                                .strokeBorder(fieldFocused ? SeleneTheme.focus.opacity(0.6) : SeleneTheme.ink15, lineWidth: max(1, canvas.u(1)))
                        )

                    SelenePillButton(
                        title: "Search",
                        minWidth: 120,
                        height: 44,
                        horizontalPadding: 20,
                        focused: false,
                        enabled: !isSearching && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        SoundEffectService.shared.play(.click)
                        onSearch()
                    }
                }

                if isSearching {
                    HStack(spacing: canvas.u(10)) {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Searching Steam…"))
                            .seleneFont(14, .medium)
                            .foregroundColor(SeleneTheme.ink75)
                    }
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: canvas.u(8)) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                                resultRow(item, focused: !fieldFocused && focusedIndex == index)
                                    .id(item.id)
                            }
                        }
                    }
                    .frame(height: canvas.u(280))
                    .onChange(of: focusedIndex) { _, idx in
                        guard results.indices.contains(idx) else { return }
                        withAnimation(SeleneTheme.quick) {
                            proxy.scrollTo(results[idx].id, anchor: .center)
                        }
                    }
                }

                HStack {
                    Spacer()
                    SelenePillButton(title: "Close", minWidth: 140, height: 46, horizontalPadding: 24, focused: false) {
                        close()
                    }
                }
            }
            .padding(.horizontal, canvas.u(36))
            .padding(.vertical, canvas.u(30))
            .frame(width: canvas.u(680))
            .background(
                RoundedRectangle(cornerRadius: canvas.u(28), style: .continuous)
                    .fill(SeleneTheme.glassCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: canvas.u(28), style: .continuous)
                    .strokeBorder(SeleneTheme.ink.opacity(0.16), lineWidth: max(1, canvas.u(1)))
            )
            .clipShape(RoundedRectangle(cornerRadius: canvas.u(28), style: .continuous))
            .shadow(color: .black.opacity(0.55), radius: canvas.u(30))
            .environment(\.seleneMinimumFont, 12)
        }
        .onAppear {
            focusedIndex = 0
            fieldFocused = true
        }
        .onChange(of: results.count) { _, count in
            if count > 0 {
                focusedIndex = min(focusedIndex, count - 1)
            } else {
                focusedIndex = 0
            }
        }
        .onExitCommand(perform: close)
        .onReceive(NotificationCenter.default.publisher(for: gamepad)) { note in
            guard let action = note.object as? GamepadAction else { return }
            handleGamepad(action)
        }
    }

    private func resultRow(_ item: SteamStore.SearchResult, focused: Bool) -> some View {
        HStack(spacing: canvas.u(12)) {
            VStack(alignment: .leading, spacing: canvas.u(2)) {
                Text(item.name)
                    .seleneFont(16, .semibold)
                    .foregroundColor(SeleneTheme.ink)
                    .lineLimit(1)
                Text(L10n.format("Steam App ID: %lld", [Int64(item.id)]))
                    .seleneFont(13)
                    .foregroundColor(SeleneTheme.ink60)
            }
            Spacer()
            SelenePillButton(title: "Add", minWidth: 96, height: 38, horizontalPadding: 18, focused: focused) {
                SoundEffectService.shared.play(.click)
                onAdd(item)
            }
        }
        .padding(.horizontal, canvas.u(14))
        .padding(.vertical, canvas.u(10))
        .background(
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                .fill(focused ? SeleneTheme.glass : SeleneTheme.glassLight)
        )
        .overlay(
            RoundedRectangle(cornerRadius: canvas.u(SeleneTheme.contentRadius), style: .continuous)
                .strokeBorder(focused ? SeleneTheme.focus : SeleneTheme.ink15, lineWidth: max(1, canvas.u(focused ? 1.5 : 1)))
        )
    }

    private func close() {
        SoundEffectService.shared.play(.back)
        onClose()
    }

    private func handleGamepad(_ action: GamepadAction) {
        switch action {
        case .navigateDown:
            guard !results.isEmpty else { return }
            if fieldFocused {
                fieldFocused = false
                focusedIndex = 0
            } else {
                focusedIndex = min(focusedIndex + 1, results.count - 1)
            }
            SoundEffectService.shared.play(.focus)
        case .navigateUp:
            guard !results.isEmpty else { return }
            if !fieldFocused {
                if focusedIndex > 0 {
                    focusedIndex -= 1
                } else {
                    fieldFocused = true
                }
                SoundEffectService.shared.play(.focus)
            }
        case .confirm:
            if fieldFocused {
                SoundEffectService.shared.play(.click)
                onSearch()
            } else if results.indices.contains(focusedIndex) {
                SoundEffectService.shared.play(.click)
                onAdd(results[focusedIndex])
            }
        case .cancel:
            close()
        default:
            break
        }
    }
}
