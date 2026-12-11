import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
@preconcurrency import UserNotifications

enum AlertNotifications {
    static let cliNotifyName = Notification.Name("com.ticker.app.cli.notify")

    enum ActivationTarget: Sendable {
        case overview
        case metric(String)
        case updates(refreshIfIdle: Bool)
    }

    private final class PresentationDelegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            var options: UNNotificationPresentationOptions = [.banner, .list]
            if notification.request.content.sound != nil {
                options.insert(.sound)
            }
            completionHandler(options)
        }

        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                    withCompletionHandler completionHandler: @escaping () -> Void) {
            guard response.actionIdentifier != UNNotificationDismissActionIdentifier else {
                completionHandler()
                return
            }
            let info = response.notification.request.content.userInfo
            let target: ActivationTarget
            if let rawTarget = info["target"] as? String {
                switch rawTarget {
                case "updates.available": target = .updates(refreshIfIdle: true)
                case "updates.installed": target = .updates(refreshIfIdle: false)
                default: target = .overview
                }
            } else if let metric = info["metric"] as? String, !metric.isEmpty {
                target = .metric(metric)
            } else {
                target = .overview
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AlertNotifications.onActivate?(target)
                }
            }
            completionHandler()
        }
    }

    private static let presentationDelegate = PresentationDelegate()
    @MainActor static var onActivate: ((ActivationTarget) -> Void)?
    @MainActor private static var pending: [AlertEvent] = []
    @MainActor private static var checkingPermission = false
    @MainActor private static var runnerConfig: Config.Menu.Runner?

    @MainActor static func installDelegate() {
        UNUserNotificationCenter.current().delegate = presentationDelegate
    }

    @MainActor static func configure(runner: Config.Menu.Runner) {
        runnerConfig = runner
    }

    private static func playFallbackSoundIfNeeded(_ event: AlertEvent, systemSoundEnabled: Bool) {
        guard event.sound, !systemSoundEnabled else { return }
        DispatchQueue.main.async {
            NSSound.beep()
        }
    }

    static func post(_ event: AlertEvent) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                pending.append(event)
                drainPending()
            }
        }
    }

    private nonisolated static func requestAuth(
        center: UNUserNotificationCenter,
        completion: @escaping @Sendable (Bool, Bool, String?) -> Void
    ) {
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                if settings.soundSetting != .enabled {
                    center.requestAuthorization(options: [.alert, .sound]) { _, _ in
                        center.getNotificationSettings { refreshed in
                            completion(true, refreshed.soundSetting == .enabled, nil)
                        }
                    }
                } else {
                    completion(true, true, nil)
                }
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                    if let error {
                        completion(false, false, error.localizedDescription)
                    } else if granted {
                        center.getNotificationSettings { refreshed in
                            completion(true, refreshed.soundSetting == .enabled, nil)
                        }
                    } else {
                        completion(false, false, nil)
                    }
                }
            default:
                completion(false, false, nil)
            }
        }
    }

    private nonisolated static func submitRequest(
        _ event: AlertEvent,
        runner: Config.Menu.Runner,
        to center: UNUserNotificationCenter,
        soundEnabled: Bool,
        onPreparedTemp: (@Sendable (URL?) -> Void)? = nil,
        completion: @escaping @Sendable (Bool, String) -> Void
    ) {
        let (request, tempURL) = makeRequest(for: event, runner: runner)
        onPreparedTemp?(tempURL)
        center.add(request) { error in
            if let tempURL { try? FileManager.default.removeItem(at: tempURL) }
            if let error {
                completion(false, error.localizedDescription)
            } else {
                playFallbackSoundIfNeeded(event, systemSoundEnabled: soundEnabled)
                completion(true, "ok")
            }
        }
    }

    private final class SyncDelivery: @unchecked Sendable {
        let lock = NSLock()
        var result: (ok: Bool, message: String) = (false, "notification delivery timed out")
        var tempFile: URL?
    }

    /// Synchronous notification delivery for standalone CLI invocations when Ticker.app is not running.
    /// Uses completion-handler UNUserNotificationCenter API + semaphore to avoid MainActor deadlocks.
    @inline(never)
    @MainActor static func sendSynchronously(_ event: AlertEvent, timeout: TimeInterval = 3.0) -> (ok: Bool, message: String) {
        let center = UNUserNotificationCenter.current()
        center.delegate = presentationDelegate
        let runner = resolvedRunnerConfig()
        let deniedMsg = L("通知权限未开启，请在系统设置 → 通知中允许 Ticker。")

        let sync = SyncDelivery()
        let sem = DispatchSemaphore(value: 0)

        requestAuth(center: center) { authorized, soundEnabled, errMsg in
            guard authorized else {
                sync.lock.lock()
                sync.result = (false, errMsg ?? deniedMsg)
                sync.lock.unlock()
                sem.signal()
                return
            }
            submitRequest(event, runner: runner, to: center, soundEnabled: soundEnabled, onPreparedTemp: { url in
                sync.lock.lock()
                sync.tempFile = url
                sync.lock.unlock()
            }) { ok, msg in
                sync.lock.lock()
                sync.result = (ok, msg)
                sync.lock.unlock()
                sem.signal()
            }
        }

        if sem.wait(timeout: .now() + timeout) == .timedOut {
            sync.lock.lock()
            let orphan = sync.tempFile
            sync.lock.unlock()
            if let orphan { try? FileManager.default.removeItem(at: orphan) }
            return (false, "notification delivery timed out (launch Ticker.app first or check System Settings -> Notifications)")
        }
        sync.lock.lock()
        defer { sync.lock.unlock() }
        return sync.result
    }

    @inline(never)
    @MainActor static func sendNow(_ event: AlertEvent) async -> (ok: Bool, message: String) {
        let center = UNUserNotificationCenter.current()
        center.delegate = presentationDelegate
        let runner = resolvedRunnerConfig()
        let deniedMsg = L("通知权限未开启，请在系统设置 → 通知中允许 Ticker。")
        return await withCheckedContinuation { cont in
            requestAuth(center: center) { authorized, soundEnabled, errMsg in
                guard authorized else {
                    cont.resume(returning: (false, errMsg ?? deniedMsg))
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    submitRequest(event, runner: runner, to: center, soundEnabled: soundEnabled) { ok, msg in
                        cont.resume(returning: (ok, msg))
                    }
                }
            }
        }
    }

    @MainActor static func sendTestNotification() async -> (ok: Bool, message: String) {
        let event = AlertEvent(
            title: L("Ticker 测试通知"),
            body: L("系统告警通知已就绪，触发条件满足时将在此提醒。"),
            sound: true,
            action: "notification"
        )
        let res = await sendNow(event)
        if res.ok { return (true, L("已发送测试通知")) }
        if res.message.contains("通知权限") || res.message.contains("Notification") { return (false, res.message) }
        return (false, L("发送测试通知失败：%@", res.message))
    }

    @inline(never)
    @MainActor private static func drainPending() {
        guard !checkingPermission else { return }
        checkingPermission = true
        let center = UNUserNotificationCenter.current()
        center.delegate = presentationDelegate
        let runner = resolvedRunnerConfig()
        requestAuth(center: center) { authorized, soundEnabled, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let events = pending
                    pending.removeAll()
                    checkingPermission = false
                    guard authorized, !events.isEmpty else { return }
                    DispatchQueue.global(qos: .utility).async {
                        for event in events {
                            submitRequest(event, runner: runner, to: center, soundEnabled: soundEnabled) { ok, msg in
                                if !ok { NSLog("Ticker notification delivery failed: %@", msg) }
                            }
                        }
                    }
                }
            }
        }
    }

    @inline(never)
    private static func makeRequest(for event: AlertEvent, runner: Config.Menu.Runner) -> (UNNotificationRequest, URL?) {
        let content = UNMutableNotificationContent()
        content.title = event.title
        if !event.subtitle.isEmpty { content.subtitle = event.subtitle }
        content.body = event.body
        if event.sound { content.sound = .default }
        var userInfo: [String: String] = [:]
        if let metric = event.metric, !metric.isEmpty { userInfo["metric"] = metric }
        if let target = event.target, !target.isEmpty { userInfo["target"] = target }
        if !userInfo.isEmpty { content.userInfo = userInfo }
        var tempURL: URL?
        if event.attachIcon, let built = makeAttachment(for: event, runner: runner) {
            content.attachments = [built.attachment]
            tempURL = built.tempURL
        }
        return (UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil), tempURL)
    }

    // MARK: - Notification Pet / Runner Thumbnail Attachment

    @MainActor private static func resolvedRunnerConfig() -> Config.Menu.Runner {
        if let runnerConfig { return runnerConfig }
        let loaded: Config.Menu.Runner
        if let data = try? ConfigFile.contents(), let cfg = try? ConfigFile.decode(data) {
            loaded = cfg.menubar.runner
        } else {
            loaded = Config().menubar.runner
        }
        runnerConfig = loaded
        return loaded
    }

    @inline(never)
    private static func makeAttachment(for event: AlertEvent, runner: Config.Menu.Runner) -> (attachment: UNNotificationAttachment, tempURL: URL)? {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ticker-notify-\(UUID().uuidString).png")
        let wrote: Bool = autoreleasepool {
            guard let pngImage = renderNotificationThumbnail(
                iconSpec: event.icon,
                action: event.action,
                runner: runner
            ) else { return false }
            return writePNG(pngImage, to: tempURL)
        }
        guard wrote else { return nil }
        do {
            let att = try UNNotificationAttachment(identifier: "ticker.pet", url: tempURL, options: nil)
            return (att, tempURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            NSLog("Ticker notification attachment failed: %@", error.localizedDescription)
            return nil
        }
    }

    @inline(never)
    private static func renderNotificationThumbnail(
        iconSpec: String?,
        action: String?,
        runner: Config.Menu.Runner
    ) -> CGImage? {
        let size = 256
        let spec = iconSpec?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !spec.isEmpty {
            // 1. Explicit built-in vector style or unique prefix (cat / dog / bird / turbine)
            let lowSpec = spec.lowercased()
            if let style = RunnerStyle(rawValue: lowSpec), style != .custom {
                return renderBuiltinBadge(style: style, size: size)
            }
            // 2. Explicit local file or directory path
            let expanded = (spec as NSString).expandingTildeInPath
            let directURL = URL(fileURLWithPath: expanded)
            if FileManager.default.fileExists(atPath: directURL.path) {
                if let img = renderFromAssetURL(directURL, action: action, size: size) {
                    return img
                }
            }
            // 3. Match an imported asset / pet pack in runnersDirectory by name, id, or prefix
            if let matchedURL = findLibraryAsset(matching: spec) {
                if let img = renderFromAssetURL(matchedURL, action: action, size: size) {
                    return img
                }
            }
            // 4. Built-in vector style prefix fallback (e.g. "tur" -> "turbine")
            if let style = RunnerStyle.allCases.first(where: { $0 != .custom && $0.rawValue.hasPrefix(lowSpec) }) {
                return renderBuiltinBadge(style: style, size: size)
            }
        }

        // 4. Default to user's configured runner / pet pack
        if runner.style == RunnerStyle.custom.rawValue,
           let url = MenuBarRunner.resolveCustomURL(runner.customPath),
           FileManager.default.fileExists(atPath: url.path) {
            if let img = renderFromAssetURL(url, action: action, size: size) {
                return img
            }
        }

        // 5. Fallback to built-in vector style
        let fallbackStyle = RunnerStyle(rawValue: runner.style)
            .flatMap { $0 == .custom ? nil : $0 } ?? .cat
        return renderBuiltinBadge(style: fallbackStyle, size: size)
    }

    @inline(never)
    static func findLibraryAsset(matching query: String) -> URL? {
        let needle = query.lowercased()
        let items = MenuBarRunner.sortedRunnerURLs()
        guard !items.isEmpty else { return nil }

        // Single pass: exact match returns immediately; remember first prefix match as fallback
        // so each pet pack's manifest.json is read at most once.
        var prefixMatch: URL?
        for url in items {
            let name = url.lastPathComponent.lowercased()
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            if name == needle || stem == needle { return url }
            if prefixMatch == nil && (name.hasPrefix(needle + "-") || name.hasPrefix(needle)) {
                prefixMatch = url
            }
            if let manifest = PetPack.loadManifest(in: url) {
                let idLow = manifest.id.lowercased()
                let dispLow = manifest.displayName.lowercased()
                if idLow == needle || dispLow == needle {
                    return url
                }
                if prefixMatch == nil && (idLow.hasPrefix(needle) || dispLow.hasPrefix(needle)) {
                    prefixMatch = url
                }
            } else if prefixMatch == nil,
                      let display = MenuBarRunner.displayName(forStoredPath: url.lastPathComponent)?.lowercased(),
                      display.hasPrefix(needle) {
                prefixMatch = url
            }
        }
        return prefixMatch
    }

    private static func renderFromAssetURL(_ url: URL, action: String?, size: Int) -> CGImage? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }

        if isDir.boolValue {
            if PetPack.isPetPackDirectory(url),
               let decoded = PetPack.decodeNotificationImage(at: url, animation: action) {
                let mono = MenuBarRunner.detectMonochrome(decoded.image)
                return compositeImage(decoded.image, pixelArt: decoded.pixelArt, monochrome: mono, size: size)
            }
            // Nested pet pack directory or frame folder fallback
            if let sub = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            ))?.first(where: { PetPack.isPetPackDirectory($0) }),
               let decoded = PetPack.decodeNotificationImage(at: sub, animation: action) {
                let mono = MenuBarRunner.detectMonochrome(decoded.image)
                return compositeImage(decoded.image, pixelArt: decoded.pixelArt, monochrome: mono, size: size)
            }
            if let custom = MenuBarRunner.loadCustom(path: url.path, animation: action, thumbnailOnly: true),
               let frame = custom.frames.first {
                return compositeImage(frame, pixelArt: false, monochrome: custom.isMonochrome, size: size)
            }
            return nil
        }

        if url.pathExtension.lowercased() == "zip" {
            if let custom = MenuBarRunner.loadCustom(path: url.path, animation: action, thumbnailOnly: true),
               let frame = custom.frames.first {
                return compositeImage(frame, pixelArt: false, monochrome: custom.isMonochrome, size: size)
            }
            return nil
        }

        if let cg = MenuBarRunner.notificationFrame(at: url) {
            let mono = MenuBarRunner.detectMonochrome(cg)
            return compositeImage(cg, pixelArt: cg.width <= 64 && cg.height <= 64, monochrome: mono, size: size)
        }
        return nil
    }

    private static func compositeImage(_ source: CGImage, pixelArt: Bool, monochrome: Bool, size: Int) -> CGImage? {
        guard let ctx = MenuBarRunner.makeRGBContext(width: size, height: size) else { return nil }
        let s = CGFloat(size)
        let pad: CGFloat = monochrome ? s * 0.16 : s * 0.06
        let maxBox = s - pad * 2

        if monochrome {
            drawBadgeBackground(in: ctx, size: s)
        }

        let srcW = CGFloat(source.width)
        let srcH = CGFloat(source.height)
        guard srcW > 0, srcH > 0 else { return nil }
        var scale = min(maxBox / srcW, maxBox / srcH)
        if pixelArt, scale >= 1.0 {
            // Snap to integer scale so pixel-art pets stay razor-sharp in Notification Center.
            scale = floor(scale)
        }
        let drawW = (srcW * scale).rounded()
        let drawH = (srcH * scale).rounded()
        let drawRect = CGRect(x: ((s - drawW) * 0.5).rounded(), y: ((s - drawH) * 0.5).rounded(), width: drawW, height: drawH)

        ctx.interpolationQuality = pixelArt ? .none : .high
        if monochrome {
            ctx.saveGState()
            ctx.clip(to: drawRect, mask: source)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
            ctx.fill(drawRect)
            ctx.restoreGState()
        } else {
            ctx.draw(source, in: drawRect)
        }
        return ctx.makeImage()
    }

    private static func renderBuiltinBadge(style: RunnerStyle, size: Int) -> CGImage? {
        guard let ctx = MenuBarRunner.makeRGBContext(width: size, height: size) else { return nil }
        let s = CGFloat(size)
        drawBadgeBackground(in: ctx, size: s)

        let iconW = MenuBarRunner.width
        let iconH = MenuBarRunner.height
        let scale = (s * 0.68) / max(iconW, iconH)
        let originX = (s - iconW * scale) * 0.5
        let originY = (s - iconH * scale) * 0.5

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        ctx.saveGState()
        ctx.translateBy(x: originX, y: originY)
        ctx.scaleBy(x: scale, y: scale)
        MenuBarRunner.draw(style: style, frame: 0, in: ctx, origin: .zero, color: .white)
        ctx.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private static func drawBadgeBackground(in ctx: CGContext, size: CGFloat) {
        let cs = CGColorSpaceCreateDeviceRGB()
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let path = CGPath(roundedRect: rect, cornerWidth: size * 0.22, cornerHeight: size * 0.22, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let colors = [
            CGColor(colorSpace: cs, components: [0.16, 0.24, 0.38, 1.0])!,
            CGColor(colorSpace: cs, components: [0.24, 0.42, 0.68, 1.0])!
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: size, y: size), options: [])
        }
        ctx.restoreGState()
    }

    private static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }
}
