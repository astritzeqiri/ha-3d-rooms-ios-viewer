import SwiftUI
import WebKit

/// One saved view, full screen, with nothing else. A swipe in from the left
/// edge opens the view list.
struct RoomScreen: View {
    let view: ViewRef
    @Environment(AppModel.self) private var model
    @Environment(AppLock.self) private var appLock
    @State private var pageReady = false
    /// The live room is on screen; until then its last picture stands in.
    @State private var roomShown = false
    @State private var snapshot: UIImage?
    /// The page's icons already work while the room loads: the picture is
    /// behind the page, which lets it show through.
    @State private var live = false
    /// How far the live room is, 0 to 1.
    @State private var progress = 0.0
    @State private var page: PageLoad?
    @State private var failure: String?
    @State private var showHint = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let page {
                // Ready behind the page from the start: nothing may flash when it takes over.
                if let snapshot, live || !roomShown { RoomPicture(image: snapshot) }
                RoomWebView(page: page, locked: appLock.locked, onReady: { pageReady = true },
                            onProgress: { value in advance(to: value) },
                            onShown: { succeeded in showRoom(succeeded) },
                            onLive: { if snapshot != nil, !roomShown { withAnimation(.easeOut(duration: 0.15)) { live = true } } },
                            onRestart: { wholePage in standIn(wholePage: wholePage) }) { message in
                    failure = message
                }
                .ignoresSafeArea()
                if let snapshot, !roomShown, failure == nil {
                    // Once the icons are live the page shows its own bar, below its messages.
                    if !live {
                        // Nothing in the picture can be tapped, nor the page behind it.
                        RoomPicture(image: snapshot).contentShape(Rectangle()).transition(.opacity)
                        UpdatingRoom(progress: progress).transition(.opacity)
                    }
                }
                // A thin strip on the left edge owns the switch swipe; the 3D
                // view keeps every other touch.
                HStack(spacing: 0) {
                    Color.clear
                        .frame(width: 14)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 12, coordinateSpace: .global)
                                .onEnded { drag in
                                    if drag.translation.width > 50, abs(drag.translation.height) < drag.translation.width {
                                        model.showPicker = true
                                    }
                                })
                    Spacer(minLength: 0)
                }
                .ignoresSafeArea()
            }
            if appLock.enabled && (!pageReady || model.connectionURL != page?.origin) && failure == nil && (snapshot == nil || roomShown) {
                LockScreen(appLock: appLock, openingRoom: true)
            }
            if let failure {
                ContentUnavailableView {
                    Label("Can't open \(view.title)", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try again") { attempt += 1 }.buttonStyle(.borderedProminent)
                    Button("Choose another view") { model.showPicker = true }
                }
                .background(Theme.background.ignoresSafeArea())
            }
            if showHint && (!appLock.enabled || pageReady) {
                SwipeHint().transition(.opacity)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task(id: [view.id, String(attempt), model.connectionURL?.absoluteString, model.roomDetail.rawValue]) { await load() }
        .task { await hintOnce() }
        // Unreadable while the phone was locked, or not looked for yet.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if snapshot == nil, !roomShown, page != nil { snapshot = RoomSnapshot.load(view.id) }
        }
    }

    private func load() async {
        guard let server = model.connectionURL, let next = RoomWeb.page(for: view, model: model, attempt: attempt) else { return }
        if let page, page.url == next.url, page.attempt == attempt, failure == nil { return }
        pageReady = false
        failure = nil
        roomShown = false
        live = false
        progress = 0
        snapshot = RoomSnapshot.load(view.id)
        page = next
        do {
            // Meanwhile, find out whether Home Assistant still accepts the login.
            _ = try await model.freshTokens()
            await model.refreshHomeName()
        } catch let error as HAError {
            // Signed out: the root shows the sign-in screen.
            if case .signedOut = error { return }
            guard !Task.isCancelled, server == model.connectionURL else { return }
            failure = error.localizedDescription
        } catch {
            // No connection: the page reports that itself.
        }
    }

    /// Only ever forward within one load.
    private func advance(to value: Double) {
        guard value > progress else { return }
        withAnimation(.easeOut(duration: 0.3)) { progress = min(value, 1) }
    }

    /// The page shows the live room (or says why it cannot): drop the picture.
    private func showRoom(_ succeeded: Bool) {
        withAnimation(.easeOut(duration: 0.25)) { roomShown = true }
        if !succeeded {
            live = false
            snapshot = nil
        }
        guard live else { return }
        // Behind the page until its live room has faded in.
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            if roomShown { live = false }
        }
    }

    /// The room loads again (iOS dropped the page or its graphics while the
    /// app was away, or the room changed): show its picture until it is back.
    private func standIn(wholePage: Bool) {
        failure = nil
        if wholePage { pageReady = false }
        roomShown = false
        live = false
        progress = 0
        snapshot = RoomSnapshot.load(view.id)
    }

    /// The first few launches remind the user how to switch views.
    private func hintOnce() async {
        let shown = UserDefaults.standard.integer(forKey: "switchHintShown")
        guard shown < 3 else { return }
        UserDefaults.standard.set(shown + 1, forKey: "switchHintShown")
        try? await Task.sleep(for: .seconds(1.5))
        withAnimation { showHint = true }
        try? await Task.sleep(for: .seconds(3.5))
        withAnimation { showHint = false }
    }
}

private struct SwipeHint: View {
    var body: some View {
        // Below the middle, clear of the page's own "Preparing the 3D view…" label.
        HStack {
            Label("Swipe from the edge to switch views", systemImage: "chevron.compact.right")
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.leading, 12)
            Spacer()
        }
        .offset(y: 90)
        .allowsHitTesting(false)
    }
}

/// The room as it last looked, shown at once while the live one gets ready.
private struct RoomPicture: View {
    let image: UIImage

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// Devices may have changed since the picture, so it says that it is updating.
private struct UpdatingRoom: View {
    let progress: Double

    var body: some View {
        VStack(spacing: 8) {
            Text("Updating your room…")
                .font(.footnote.weight(.medium))
            ProgressView(value: progress)
                .frame(width: 200)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.bottom, 76)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Updating your room")
        .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
    }
}

/// What a tap in the page feels like. iOS plays nothing on devices without
/// it, or with System Haptics turned off.
@MainActor private enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let notice = UINotificationFeedbackGenerator()

    static func play(_ kind: String) {
        switch kind {
        case "light": light.impactOccurred(); light.prepare()
        case "medium": medium.impactOccurred()
        case "failure": notice.notificationOccurred(.error)
        default: break
        }
    }
}

/// Pictures of the rooms, one per view and screen size. They stay on this
/// device, encrypted while it is locked, outside backups, and go at sign-out.
/// Not in Caches: iOS empties that when it needs space.
@MainActor
enum RoomSnapshot {
    private static let folder: URL = {
        let folder = URL.applicationSupportDirectory.appending(path: "RoomPictures", directoryHint: .isDirectory)
        let files = FileManager.default
        try? files.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        // Builds 11 to 14 kept them in Caches.
        let old = URL.cachesDirectory.appending(path: "RoomPictures", directoryHint: .isDirectory)
        if !files.fileExists(atPath: folder.path) { try? files.moveItem(at: old, to: folder) }
        return folder
    }()

    private static func file(_ viewID: String, _ size: CGSize) -> URL? {
        guard viewID.wholeMatch(of: /[a-z0-9][a-z0-9_-]{0,79}/) != nil else { return nil }
        return folder.appending(path: "\(viewID)-\(Int(size.width))x\(Int(size.height)).jpg")
    }

    static func exists(_ viewID: String) -> Bool {
        file(viewID, UIScreen.main.bounds.size).map { FileManager.default.isReadableFile(atPath: $0.path) } ?? false
    }

    static func load(_ viewID: String) -> UIImage? {
        file(viewID, UIScreen.main.bounds.size).flatMap { try? Data(contentsOf: $0) }.flatMap(UIImage.init(data:))
    }

    static func save(_ image: UIImage, for viewID: String) async {
        // Only a full-screen picture fits where it will be shown.
        guard image.size == UIScreen.main.bounds.size, let file = file(viewID, image.size) else { return }
        // At the screen's full resolution, off the main thread: the room may be moving.
        let data = await Task.detached(priority: .utility) {
            image.isBlank ? nil : image.jpegData(compressionQuality: 0.92)
        }.value
        guard let data else { return }
        var folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
    }

    static func removeAll() { try? FileManager.default.removeItem(at: folder) }
}

private extension UIImage {
    /// One flat colour: WebKit had nothing drawn to take a picture of.
    nonisolated var isBlank: Bool {
        let side = 24
        guard let cgImage, let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return true }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return true }
        let pixels = UnsafeRawBufferPointer(start: data, count: side * side)
        guard let darkest = pixels.min(), let lightest = pixels.max() else { return true }
        return lightest - darkest < 8
    }
}

struct PageLoad: Equatable {
    let url: URL
    let script: String
    let origin: URL
    let attempt: Int
}

/// Opens the room before its screen exists. WebKit takes a while to launch and
/// the page to load; both can overlap the app's own launch.
@MainActor
enum RoomWeb {
    private static var early: RoomWebView.Coordinator?
    private static var earlyPage: PageLoad?

    /// Called once at launch. Does nothing when no room is about to open.
    static func warmUp() {
        let model = AppModel.shared
        guard early == nil, model.isSignedIn, let view = model.defaultView else { return }
        let coordinator = RoomWebView.Coordinator()
        coordinator.web.frame = UIScreen.main.bounds
        if let page = page(for: view, model: model, attempt: 0) {
            coordinator.open(page)
            earlyPage = page
        } else {
            // Which address to use is not known yet (home Wi-Fi). An empty page
            // is enough to start WebKit's processes.
            coordinator.web.loadHTMLString("", baseURL: nil)
        }
        early = coordinator
    }

    fileprivate static func takeCoordinator() -> RoomWebView.Coordinator {
        defer { early = nil }
        return early ?? RoomWebView.Coordinator()
    }

    /// The page to show, signed in with the saved login: it renews an expired
    /// access token itself, so the room does not wait for this app to do it.
    static func page(for view: ViewRef, model: AppModel, attempt: Int) -> PageLoad? {
        guard let server = model.connectionURL, let loginOrigin = model.server, let tokens = model.tokens else { return nil }
        let url = HomeAssistant.viewURL(server, viewID: view.id, quality: model.roomDetail.quality)
        if let started = earlyPage {
            earlyPage = nil
            if started.url == url, started.attempt == attempt { return started }
        }
        return PageLoad(url: url,
                        script: HomeAssistant.tokenScript(tokens, origin: server, loginOrigin: loginOrigin),
                        origin: server, attempt: attempt)
    }

    #if targetEnvironment(simulator)
    /// The simulator's WebKit crashes its graphics process while uploading ETC2
    /// textures (it reads past the end of the data), and the room then loads
    /// twice. Hiding the format makes the page pick another; this never ships
    /// to a device.
    static let simulatorTextureFix = """
    (() => {
      const get = WebGL2RenderingContext.prototype.getExtension;
      WebGL2RenderingContext.prototype.getExtension = function (name) {
        return /compressed_texture_etc1?$/i.test(name) ? null : get.call(this, name);
      };
    })();
    """
    #endif
}

private struct RoomWebView: UIViewRepresentable {
    let page: PageLoad
    let locked: Bool
    let onReady: () -> Void
    let onProgress: (Double) -> Void
    let onShown: (Bool) -> Void
    /// The page's icons work over the picture, before the room is drawn.
    let onLive: () -> Void
    /// The room loads again; true when the whole page does.
    let onRestart: (Bool) -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator { RoomWeb.takeCoordinator() }

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ container: UIView, context: Context) {
        let web = context.coordinator.web
        if locked {
            // Prepare the document offscreen. A detached web view also keeps
            // its controls out of the accessibility tree until authentication.
            web.removeFromSuperview()
            web.frame = container.bounds
        } else if web.superview == nil {
            web.frame = container.bounds
            container.addSubview(web)
            context.coordinator.catchUpPicture()
        }
        context.coordinator.attach(self)
        if context.coordinator.loaded != page { context.coordinator.open(page) }
    }

    /// Keeps double-tap and pinch from zooming the page (WebKit honours
    /// `user-scalable=no` in an app's web view); the room's own pinch is unaffected.
    static let noPageZoom = """
    (() => {
      let meta = document.querySelector('meta[name="viewport"]');
      if (!meta) { meta = document.createElement('meta'); meta.name = 'viewport'; document.head.append(meta); }
      const keep = (meta.content || 'width=device-width, initial-scale=1')
        .split(',').map(s => s.trim())
        .filter(s => s && !/^(maximum-scale|minimum-scale|user-scalable)=/.test(s));
      meta.content = [...keep, 'minimum-scale=1', 'maximum-scale=1', 'user-scalable=no'].join(', ');
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate, WKScriptMessageHandler {
        /// No page zoom: nothing in the web view's scroll view can be zoomed.
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { nil }
        let web: WKWebView
        private(set) var loaded: PageLoad?
        private var parent: RoomWebView?
        /// What happened before the screen existed, for it to catch up on.
        private var missed: [(RoomWebView) -> Void] = []
        private var picture: Task<Void, Never>?
        /// When the waiting picture is taken; nil while none waits.
        private var pictureDue: ContinuousClock.Instant?
        /// WebKit is taking one. That is never cut short: the next one follows.
        private var takingPicture = false
        /// Asked for behind the Face ID prompt: taken once the room is in front.
        private var pictureMissed = false
        /// The page has the screen: the live room, or its error.
        private var settled = false
        /// iOS dropped the page while the app was in the background.
        private var restartsInFront = false
        private var pageLoading: NSKeyValueObservation?
        /// The share of the loading bar that is the page itself; the room is the rest.
        private static let pageShare = 0.2

        override init() {
            let configuration = WKWebViewConfiguration()
            // Persistent, so room models stay cached between launches.
            configuration.websiteDataStore = .default()
            configuration.allowsInlineMediaPlayback = true
            configuration.mediaTypesRequiringUserActionForPlayback = []
            web = WKWebView(frame: .zero, configuration: configuration)
            super.init()
            configuration.userContentController.add(WeakMessageHandler(self), name: "room")
            web.navigationDelegate = self
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(returning), name: UIApplication.willEnterForegroundNotification, object: nil)
            // The news can also arrive between these two: then the second acts on it.
            center.addObserver(self, selector: #selector(returning), name: UIApplication.didBecomeActiveNotification, object: nil)
            center.addObserver(self, selector: #selector(leaving), name: UIApplication.didEnterBackgroundNotification, object: nil)
            // New-tab requests (the dialog's settings gear and ⋮ menu) need a UI
            // delegate; without one WebKit silently drops them.
            web.uiDelegate = self
            web.isOpaque = false
            // See-through: the screen's own background, or the picture, is behind it.
            web.backgroundColor = .clear
            web.scrollView.backgroundColor = .clear
            // The page lays itself out around the notch (viewport-fit=cover).
            web.scrollView.contentInsetAdjustmentBehavior = .never
            web.scrollView.isScrollEnabled = false
            web.scrollView.bounces = false
            // The page itself never zooms (a pinch or double tap enlarged the
            // whole page, buttons and all). Pinches still reach the 3D room.
            web.scrollView.delegate = self
            web.scrollView.minimumZoomScale = 1
            web.scrollView.maximumZoomScale = 1
            web.scrollView.pinchGestureRecognizer?.isEnabled = false
            web.allowsBackForwardNavigationGestures = false
            #if DEBUG
            web.isInspectable = true
            #endif
            web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            pageLoading = web.observe(\.estimatedProgress) { [weak self] _, _ in
                // WebKit changes it on the main thread.
                MainActor.assumeIsolated {
                    guard let self, self.loaded != nil else { return }
                    let value = self.web.estimatedProgress * Self.pageShare
                    self.tell { $0.onProgress(value) }
                }
            }
        }

        func attach(_ view: RoomWebView) {
            parent = view
            let events = missed
            missed = []
            guard !events.isEmpty else { return }
            // Not during the view update that calls this: they change its state.
            Task { @MainActor in for event in events { event(view) } }
        }

        private func tell(_ event: @escaping (RoomWebView) -> Void) {
            if let parent { event(parent) } else { missed.append(event) }
        }

        func open(_ page: PageLoad) {
            loaded = page
            missed = []
            settled = false
            restartsInFront = false
            forgetPicture()
            addScripts(for: page)
            web.load(URLRequest(url: page.url))
        }

        private func addScripts(for page: PageLoad) {
            let scripts = web.configuration.userContentController
            scripts.removeAllUserScripts()
            scripts.addUserScript(WKUserScript(source: page.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            scripts.addUserScript(WKUserScript(source: RoomWebView.noPageZoom, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            #if targetEnvironment(simulator)
            scripts.addUserScript(WKUserScript(source: RoomWeb.simulatorTextureFix, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            #endif
            if RoomSnapshot.exists(page.url.lastPathComponent) {
                scripts.addUserScript(WKUserScript(source: "window.threeDRoomsPicture = true", injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
        }

        /// The page reports its progress, then "shown" once the live room is drawn, or "failed"
        /// when it shows an error instead.
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            if let value = (message.body as? [String: Any])?["progress"] as? Double {
                tell { $0.onProgress(Self.pageShare + value * (1 - Self.pageShare)) }
            }
            let news = message.body as? [String: Any]
            if let kind = news?["haptic"] as? String { Haptics.play(kind) }
            // Loading again after it was shown. The first load is not news.
            if news?["loading"] as? Bool == true, settled {
                settled = false
                forgetPicture()
                tell { $0.onRestart(false) }
            }
            if news?["live"] as? Bool == true { tell { $0.onLive() } }
            // Shadows arrive after the room: the picture should have them.
            if news?["complete"] as? Bool == true { keepPicture(after: .milliseconds(400)) }
            // A light, a shade or the time of day changed, and all is still
            // again. The page knows what is open, so take it now.
            if news?["picture"] as? Bool == true { keepPicture(after: .zero) }
            guard let state = message.body as? String else { return }
            settled = true
            tell { $0.onShown(state == "shown") }
            // At once: a short visit should leave a picture too.
            if state == "shown" { keepPicture(after: .milliseconds(500)) }
        }

        /// Saves how the room looks when it opens, for the next time. Of several
        /// requests the earliest counts; its picture shows the latest state anyway.
        private func keepPicture(after delay: Duration) {
            let due = min(.now + delay, pictureDue ?? .now + delay)
            pictureDue = due
            if !takingPicture { waitForPicture(until: due) }
        }

        private func forgetPicture() {
            picture?.cancel()
            pictureDue = nil
            pictureMissed = false
            // A page that is gone may never answer.
            takingPicture = false
        }

        private func waitForPicture(until due: ContinuousClock.Instant) {
            picture?.cancel()
            picture = Task { [weak self] in
                try? await Task.sleep(until: due, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                await self.takePicture()
            }
        }

        private func takePicture() async {
            pictureDue = nil
            guard let page = loaded, settled, web.url?.lastPathComponent == page.url.lastPathComponent else { return }
            // Face ID keeps the app inactive, also while its tick is on screen.
            guard web.window != nil, UIApplication.shared.applicationState == .active else {
                pictureMissed = true
                return
            }
            takingPicture = true
            let image = await pageImage()
            takingPicture = false
            if let image, loaded == page, settled { await RoomSnapshot.save(image, for: page.url.lastPathComponent) }
            if let pictureDue { waitForPicture(until: pictureDue) }
        }

        /// Nil when the page went away meanwhile: WebKit may then report
        /// neither a picture nor an error, which its `async` form cannot express.
        private func pageImage() async -> UIImage? {
            await withCheckedContinuation { done in
                web.takeSnapshot(with: nil) { image, _ in done.resume(returning: image) }
            }
        }

        /// The room is in front again: take the picture that had to wait.
        fileprivate func catchUpPicture() {
            guard pictureMissed, web.window != nil, UIApplication.shared.applicationState == .active else { return }
            pictureMissed = false
            keepPicture(after: .milliseconds(300))
        }

        /// By the time the app returns, something may be open over the room:
        /// the page then asks for its next picture itself.
        @objc private func leaving() { pictureMissed = false }

        @objc private func returning() {
            // The app counts as active only after this notification.
            Task { @MainActor [weak self] in self?.catchUpPicture() }
            guard restartsInFront else { return }
            restartsInFront = false
            restart()
        }

        private func restart() {
            settled = false
            forgetPicture()
            tell { $0.onRestart(true) }
            // There may be a picture by now.
            if let loaded { addScripts(for: loaded) }
            web.reload()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, ["http", "https"].contains(url.scheme ?? "") else {
                decisionHandler(.allow)
                return
            }
            // A new tab, or a link away from Home Assistant, leaves the app;
            // the room page itself stays here.
            if action.targetFrame == nil || (action.targetFrame?.isMainFrame == true && !isHomeAssistant(url)) {
                openOutside(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        /// `window.open` from the page (the dialog's settings gear and ⋮ menu
        /// items open Home Assistant "in a new tab"). There are no tabs here.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, ["http", "https"].contains(url.scheme ?? "") {
                openOutside(url)
            }
            return nil
        }

        private func isHomeAssistant(_ url: URL) -> Bool {
            url.host() == loaded?.origin.host() && url.port == loaded?.origin.port
        }

        /// Home Assistant pages (entity settings, device info, related, …)
        /// open in the Home Assistant Companion app at the same path; without
        /// it, or for any other site, in Safari.
        private func openOutside(_ url: URL) {
            guard let parent, !parent.locked else { return }
            guard isHomeAssistant(url), let companion = Self.companionURL(for: url, home: AppModel.shared.homeName) else {
                UIApplication.shared.open(url)
                return
            }
            UIApplication.shared.open(companion) { opened in
                if !opened { UIApplication.shared.open(url) }
            }
        }

        /// `homeassistant://navigate/<path>?<query>`: the Companion app opens
        /// that page, signed in with its own account. With several servers it
        /// asks which one, unless `server` names it.
        static func companionURL(for url: URL, home: String?) -> URL? {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            var path = parts.percentEncodedPath
            if path.hasPrefix("/") { path.removeFirst() }
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            let server = home?.addingPercentEncoding(withAllowedCharacters: allowed).map { "server=\($0)" }
            let query = [parts.percentEncodedQuery, server].compactMap { $0 }.joined(separator: "&")
            return URL(string: "homeassistant://navigate/\(path)\(query.isEmpty ? "" : "?\(query)")")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Not the empty page that warmed WebKit up.
            guard let url = webView.url, isHomeAssistant(url) else { return }
            tell { $0.onReady() }
            // An older integration never reports the room: do not wait for it.
            webView.evaluateJavaScript("document.body.dataset.roomSignal") { value, _ in
                if value as? String == nil { self.tell { $0.onShown(true) } }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            tell { $0.onFailure(error.localizedDescription) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            let address = loaded?.origin.absoluteString ?? "its address"
            tell { $0.onFailure("Could not reach Home Assistant at \(address). \(error.localizedDescription)") }
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
                let message = (http.statusCode == 404
                    ? "This Home Assistant has no 3D Rooms view page. Update the 3D Rooms integration."
                    : "Home Assistant answered \(http.statusCode). Is 3D Rooms set up?")
                tell { $0.onFailure(message) }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        // iOS ends a background page that uses too much memory: start it again,
        // once the app is in front (in the background it would only be ended again).
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if UIApplication.shared.applicationState == .background {
                restartsInFront = true
            } else {
                restart()
            }
        }
    }
}

/// The web view keeps its message handlers alive, and the coordinator keeps the
/// web view: without this step in between, neither would ever be freed.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
