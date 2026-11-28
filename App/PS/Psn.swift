import Foundation
import SwiftUI
import WebKit

/**
 * The PSN account ID, which registering with a PS5 needs (as the Android app's Psn): the user signs
 * in on Sony's own page (Remote Play's sign-in, as chiaki-ng does it), which sends back a code; the
 * code gives a token, and the token's details give the account's number (8 bytes, little-endian,
 * in base64). The app keeps only the account ID: no password, and the token is dropped. The
 * sign-in's addresses and requests are the shared core's (as the desktop's and the Android app's).
 */
enum Psn {
    static var loginUrl: String { psnLoginUrl() }

    /** Is this where Sony's page sends back to (never loaded: the code is taken from it)? */
    static func isRedirect(_ address: String) -> Bool { psnIsRedirect(address: address) }

    /** The sign-in code in the address Sony's page ended on, or nil. */
    static func code(in address: String) -> String? { psnCodeIn(address: address) }

    /** The account ID (base64) for the code Sony's page redirected with. */
    static func accountId(code: String) async throws -> String {
        do {
            return try await offThread { try psnAccount(code: code) }.accountId
        } catch let e as CoreError {
            throw CoreFailure(e.reason)
        }
    }

    /** The account's number (decimal) as Remote Play's account ID: 8 bytes little-endian, base64. */
    static func accountIdOf(_ userId: String) -> String? { psnAccountIdOf(userId: userId) }
}

/**
 * Sony's sign-in page, in the app: when it sends back to the redirect address with ?code=, the
 * code is taken (never loaded) and turned into the account ID. [done] gets it, or an error.
 */
struct PsnLoginView: UIViewRepresentable {
    let done: (Result<String, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        if let u = URL(string: Psn.loginUrl) { web.load(URLRequest(url: u)) }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let done: (Result<String, Error>) -> Void
        private var finished = false

        init(_ d: @escaping (Result<String, Error>) -> Void) { done = d }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url?.absoluteString, Psn.isRedirect(url) else {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            caught(url)
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            if let url = webView.url?.absoluteString, Psn.isRedirect(url) {
                webView.stopLoading()
                caught(url)
            }
        }

        private func caught(_ url: String) {
            if finished { return }
            finished = true
            guard let code = Psn.code(in: url) else {
                done(.failure(CoreFailure(psnRefusalIn(address: url))))
                return
            }
            Task { @MainActor in
                do {
                    done(.success(try await Psn.accountId(code: code)))
                } catch {
                    done(.failure(error))
                }
            }
        }
    }
}
