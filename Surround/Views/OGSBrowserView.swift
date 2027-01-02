//
//  OGSBrowserView.swift
//  Surround
//
//  Created by Anh Khoa Hong on 10/8/20.
//

import SwiftUI
import UIKit
import WebKit
import Alamofire
import Combine

struct OGSBrowserView: View {
    @State var title: String?
    @State var isLoading: Bool = true
    @State var isLoggingIn: Bool = false
    @State var webView: WKWebView?
    var initialURL: URL
    @State var url: URL?
    var showsURLBar = false
    /// For the sign-in and register pages, which are pushed: they close once
    /// the app is signed in, there or elsewhere. The Web version is a tab's
    /// first page, where `dismiss` can close an iPad's window.
    var closesOnSignIn = false
    @State var showsUnsupportedGoogleLogin = false
    @State var hasError = false

    private var resolvedTitle: String {
        let trimmedTitle = title?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ) ?? ""
        return trimmedTitle.isEmpty
            ? String(localized: "Web version")
            : trimmedTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsURLBar {
                Text((url ?? initialURL)?.absoluteString ?? "")
                    .foregroundColor(Color(.secondaryLabel))
                    .frame(maxWidth: .infinity)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(.systemGray3).cornerRadius(5))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 5)
            }
            OGSBrowserWebView(isLoading: $isLoading, isLoggingIn: $isLoggingIn, title: $title, webView: $webView, initialURL: initialURL, url: $url, showsUnsupportedGoogleLogin: $showsUnsupportedGoogleLogin, closesOnSignIn: closesOnSignIn)
                .opacity(isLoggingIn ? 0 : 1)
        }
//        .navigationBarTitleDisplayMode(.inline)   // Using a different mode than other root views leads to a strange crash on iPad, related to switching sidebar away from NavigationLink
        .navigationBarItems(
            trailing: isLoading || isLoggingIn ?
                AnyView(ProgressView()) :
                AnyView(Button(action: { webView?.reload() }) {
                    Image(systemName: "arrow.clockwise")
                }))
        .navigationTitle(resolvedTitle)
        .appNavigationDestination(isPresented: $showsUnsupportedGoogleLogin) {
            UnsupportedGoogleLoginView()
        }
    }
}

struct UnsupportedGoogleLoginView: View {
    @Environment(\.openURL) private var openURL

    private let accountSettingsURL = URL(string: "\(OGSService.ogsRoot)/settings/account")!

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Signing in to Surround with Google is currently not supported. To use this OGS account in Surround, please open OGS Account Settings on the web (\(accountSettingsURL.absoluteString)) and either add a password or link another sign-in method. Then return to Surround and sign in with that method instead.")
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: { openURL(accountSettingsURL) }) {
                Label("Open OGS Account Settings", systemImage: "safari")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Google Account")
    }
}

struct OGSBrowserWebView: UIViewRepresentable {
    typealias UIViewType = WKWebView
    @EnvironmentObject var ogs: OGSService
    @EnvironmentObject var nav: NavigationService
    @Environment(\.dismiss) var dismiss
    @Environment(\.owningTabRoot) var owningTabRoot

    @Binding var isLoading: Bool
    @Binding var isLoggingIn: Bool
    @Binding var title: String?
    @Binding var webView: WKWebView?
    var initialURL: URL
    @Binding var url: URL?
    @Binding var showsUnsupportedGoogleLogin: Bool
    let closesOnSignIn: Bool

    func makeCoordinator() -> Coordinator {
        return Coordinator(self)
    }
    
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.nonPersistent()

        context.coordinator.account = ogs.requestAccount
        if owningTabRoot == .browser || owningTabRoot == .forums {
            context.coordinator.isTabsPage = true
            nav.webPageSession = nil
        }
        if ogs.isLoggedIn {
            let script = WKUserScript(
                source: """
var attemptCount = 0;
var check = () => {
    var user = localStorage.getItem('ogs.config.user');
    window.webkit.messageHandlers.ogsLoginHandler.postMessage('checking');
    if (user != null && !JSON.parse(user).anonymous) {
        window.webkit.messageHandlers.ogsLoginHandler.postMessage('done');
        location.reload();
    } else if (attemptCount < 7) {
        attemptCount += 1;
        setTimeout(check, 1000);
    }
}
if (localStorage.getItem('ogs.config.user')==null) {
    setTimeout(check, 1000);
}
""",
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
            configuration.userContentController.addUserScript(script)
            configuration.userContentController.add(context.coordinator, name: "ogsLoginHandler")
            DispatchQueue.main.async {
                isLoggingIn = true
            }
        }

        // Not by `onChange` in `OGSBrowserView`: it pushes a page itself, and
        // its body would run each time the app's data changes (`PushedPage`).
        if closesOnSignIn, !ogs.isLoggedIn {
            context.coordinator.signInCancellable = ogs.$isLoggedIn
                .first { $0 }
                .sink { [dismiss] _ in dismiss() }
        }

        let webView = WKWebView(frame: CGRect.zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
                
//        if webView.responds(to: Selector(("setInspectable:"))) {
//            webView.perform(Selector(("setInspectable:")), with: true)
//        }

        context.coordinator.loadingObservation = webView.observe(\.isLoading, options: [.new], changeHandler: { _, change in
            if let newValue = change.newValue {
                if isLoading != newValue {
                    DispatchQueue.main.async {
                        isLoading = newValue
                    }
                }
            }
        })
        context.coordinator.titleObservation = webView.observe(\.title, options: [.new], changeHandler: { _, change in
            if let newTitle = change.newValue {
                if newTitle != title {
                    DispatchQueue.main.async {
                        title = newTitle
                    }
                }
            }
        })
        context.coordinator.urlObservation = webView.observe(\.url, options: [.new], changeHandler: { _, change in
            if let newURL = change.newValue {
                if newURL != url {
                    DispatchQueue.main.async {
                        url = newURL
                    }
                }
            }
        })

        var request = URLRequest(url: initialURL)
        
        if ogs.ogsUIConfig != nil {
            if let cookies = Session.default.sessionConfiguration.httpCookieStorage?.cookies {
                context.coordinator.cookiesToSet = cookies
                for cookie in cookies {
                    webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
                }
            }
        } else {
            if ogs.isOGSDomain(url: initialURL) && initialURL.pathComponents.last! == "overview" {
                request.url = URL(string: OGSService.ogsRoot)
            }
        }
        context.coordinator.initialRequest = request
                        
        if context.coordinator.cookiesToSet.count == 0 {
            context.coordinator.initialRequestLoaded = true
            webView.load(request)
        }
        DispatchQueue.main.async {
            self.webView = webView
            loadInitialRequestIfReadyAndNeeded(request: request, coordinator: context.coordinator)
        }
        return webView
    }
    
    func loadInitialRequestIfReadyAndNeeded(request: URLRequest, coordinator: Coordinator) {
        if coordinator.initialRequestLoaded {
            return
        }
        webView?.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            var matchCount = 0
            for cookie in cookies {
                for cookieToSet in coordinator.cookiesToSet {
                    if cookie.name == cookieToSet.name && cookie.value == cookieToSet.value {
                        matchCount += 1
                    }
                }
            }
            if matchCount == coordinator.cookiesToSet.count {
                coordinator.initialRequestLoaded = true
                webView?.load(request)
            } else {
                DispatchQueue.main.asyncAfter(deadline: DispatchTime.now().advanced(by: .seconds(1))) {
                    loadInitialRequestIfReadyAndNeeded(request: request, coordinator: coordinator)
                }
            }
        }
    }
    
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    
    /// The page goes for good, as the tab's does with its account. A signed-in
    /// page's web view holds the coordinator as its script's handler, and the
    /// coordinator holds the web view, which would stay signed in unseen.
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        // Nothing waits any longer for its cookies, or for a sign-in. One that
        // the page has begun goes on, as the person may go back at once.
        coordinator.initialRequestLoaded = true
        coordinator.signInCancellable = nil
        coordinator.isTabsPage = false
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: OGSBrowserWebView
        var loginCancellable: AnyCancellable?
        var signInCancellable: AnyCancellable?
        var loadingObservation: NSKeyValueObservation?
        var titleObservation: NSKeyValueObservation?
        var urlObservation: NSKeyValueObservation?
        var cookiesToSet: [HTTPCookie] = []
        /// The app's account as the page was made. The page signs the app in
        /// only while nobody has signed in or out since, itself included: its
        /// session outlasts the app's sign-out.
        var account: OGSService.RequestAccount?
        /// Whether this is the page that a tab shows first, and has not gone
        /// (`NavigationService.webPage`).
        var isTabsPage = false
        var initialRequest: URLRequest?
        var initialRequestLoaded = false
        var loginAttemptCount = 0
        
        init(_ parent: OGSBrowserWebView) {
            self.parent = parent
        }
        
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if let message = message.body as? String {
                print("Web view message: " + message)
                if message == "checking" {
                    loginAttemptCount += 1
                }
                if loginAttemptCount > 7 || message == "done" {
                    DispatchQueue.main.async {
                        self.parent.isLoggingIn = false
                    }
                }
            }
        }
        
        func loginUsingWebviewCredentialsIfNecessary(_ webView: WKWebView) {
            let ogs = parent.ogs, nav = parent.nav
            guard !ogs.isLoggedIn, let account, account == ogs.requestAccount else {
                return
            }

            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                guard let session = cookies.first(where: {
                    ogs.isOGSDomain(cookie: $0) && $0.name == "sessionid"
                }) else { return }
                if self.isTabsPage { nav.webPageSession = session.value }
                self.loginCancellable = ogs.thirdPartyLogin(cookies: cookies, onPageMadeFor: account)
                    .sink(receiveCompletion: { completion in
                        // This has kept the coordinator, and so the sign-in,
                        // if the page has gone meanwhile.
                        self.loginCancellable = nil
                        if case .failure(let error) = completion {
                            print(error)
                        }
                    }, receiveValue: { _ in })
            }
        }
        
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            let ogs = parent.ogs
            if let url = webView.url {
                if ogs.isOGSDomain(url: url) {
                    loginUsingWebviewCredentialsIfNecessary(webView)
                }
            }
        }
        
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = navigationAction.request.url
            print("---- url: " + (url?.absoluteString ?? ""))
            if let url = url, url.host == "accounts.google.com" {
                decisionHandler(.cancel)
                parent.showsUnsupportedGoogleLogin = true
            } else if let url = url, url.absoluteString.hasPrefix("\(OGSService.ogsRoot)/login-error"),
                      let initialRequest {
                // A sign-in with another service failed: back to the first page.
                decisionHandler(.cancel)
                webView.load(initialRequest)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}

#if DEBUG
#Preview("Google sign-in — Unsupported guidance") {
    NavigationStack {
        UnsupportedGoogleLoginView()
    }
    .environment(\.openURL, OpenURLAction { _ in .discarded })
}
#endif
