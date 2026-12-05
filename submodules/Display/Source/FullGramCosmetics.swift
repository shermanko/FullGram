import CoreImage
import Foundation
import UIKit

// MARK: - Облачная синхронизация косметики по ID аккаунта (как в Discord)

public struct FullGramUserCosmetics: Codable, Equatable, Sendable {
    public var frameId: String?
    public var customFrameUrl: String?
    public var profileEffectId: String?
    public var nickColor: String?
    public var nickGlow: Bool

    public init(
        frameId: String? = nil,
        customFrameUrl: String? = nil,
        profileEffectId: String? = nil,
        nickColor: String? = nil,
        nickGlow: Bool = false
    ) {
        self.frameId = frameId
        self.customFrameUrl = customFrameUrl
        self.profileEffectId = profileEffectId
        self.nickColor = nickColor
        self.nickGlow = nickGlow
    }

    private enum CodingKeys: String, CodingKey {
        case frameId
        case customFrameUrl
        case profileEffectId
        case nickColor
        case nickGlow
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.frameId = try c.decodeIfPresent(String.self, forKey: .frameId)
        self.customFrameUrl = try c.decodeIfPresent(String.self, forKey: .customFrameUrl)
        self.profileEffectId = try c.decodeIfPresent(String.self, forKey: .profileEffectId)
        self.nickColor = try c.decodeIfPresent(String.self, forKey: .nickColor)
        self.nickGlow = try c.decodeIfPresent(Bool.self, forKey: .nickGlow) ?? false
    }

    public var isEmpty: Bool {
        return (self.frameId == nil || self.frameId?.isEmpty == true)
            && (self.customFrameUrl == nil || self.customFrameUrl?.isEmpty == true)
            && (self.profileEffectId == nil || self.profileEffectId?.isEmpty == true)
            && (self.nickColor == nil || self.nickColor?.isEmpty == true)
    }
}

private struct FullGramCosmeticsPayload: Codable {
    var version: Int?
    var users: [String: FullGramUserCosmetics]
}

public final class FullGramCloudCosmetics: @unchecked Sendable {
    public static let shared = FullGramCloudCosmetics()
    public static let didChangeNotification = Notification.Name("FullGram.CloudCosmeticsChanged")

    private static let cosmeticsURL = "https://fullgram.korsakovx.workers.dev/cosmetics.json"
    private static let updateEndpointURL = "https://fullgram.korsakovx.workers.dev/cosmetics"
    private static let localPrefix = "fullgram.cosmetics.user."
    private static let lastSyncKey = "fullgram.cosmetics.lastSync"

    private let lock = NSRecursiveLock()
    private var activeSelfPeerId: Int64?
    private var localCache: [Int64: FullGramUserCosmetics] = [:]
    private var remoteUsers: [Int64: FullGramUserCosmetics] = [:]
    private var isRefreshing = false
    private var pendingCompletions: [(Bool) -> Void] = []
    private var pushWorkItem: DispatchWorkItem?
    private var pushGeneration: Int = 0

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10.0
        cfg.timeoutIntervalForResource = 15.0
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: cfg)
    }()

    private init() {
        self.loadDiskCache()
    }

    private var cacheFileURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("fullgram_cosmetics.json")
    }

    public static func normalizedPeerId(_ raw: Int64) -> Int64 {
        let u = UInt64(bitPattern: raw)
        if raw > 0 && u >= (1 << 35) {
            let low = u & 0xffffffff
            let high = u >> 35
            return Int64(bitPattern: (high << 32) | low)
        }
        if raw == Int64.min {
            return Int64.max
        }
        return raw < 0 ? abs(raw) : raw
    }

    private func loadDiskCache() {
        guard let data = try? Data(contentsOf: self.cacheFileURL),
              let payload = try? JSONDecoder().decode(FullGramCosmeticsPayload.self, from: data) else {
            return
        }
        var mapped: [Int64: FullGramUserCosmetics] = [:]
        for (k, v) in payload.users {
            if let id = Int64(k), !v.isEmpty {
                mapped[Self.normalizedPeerId(id)] = v
            }
        }
        self.lock.lock()
        self.remoteUsers = mapped
        self.lock.unlock()
    }

    public func setActiveSelfPeerId(_ peerId: Int64) {
        let norm = Self.normalizedPeerId(peerId)
        self.lock.lock()
        self.activeSelfPeerId = norm
        self.lock.unlock()
    }

    public var currentSelfPeerId: Int64? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.activeSelfPeerId
    }

    public func localCosmetics(forPeerId peerId: Int64) -> FullGramUserCosmetics? {
        let norm = Self.normalizedPeerId(peerId)
        self.lock.lock()
        if let cached = self.localCache[norm] {
            self.lock.unlock()
            return cached.isEmpty ? nil : cached
        }
        self.lock.unlock()

        let keysToCheck: [String] = norm == peerId
            ? [Self.localPrefix + "\(norm)"]
            : [Self.localPrefix + "\(norm)", Self.localPrefix + "\(peerId)"]
        for key in keysToCheck {
            if let data = UserDefaults.standard.data(forKey: key),
               let decoded = try? JSONDecoder().decode(FullGramUserCosmetics.self, from: data) {
                self.lock.lock()
                self.localCache[norm] = decoded
                self.lock.unlock()
                return decoded.isEmpty ? nil : decoded
            }
        }

        // Fall back to remote entry if user logged into the same account on a fresh device
        self.lock.lock()
        let remote = self.remoteUsers[norm]
        self.lock.unlock()
        return remote
    }

    public func cosmetics(forPeerId peerId: Int64?, selfPeerId: Int64?) -> FullGramUserCosmetics? {
        guard let peerId, peerId != 0 else { return nil }
        let normPeer = Self.normalizedPeerId(peerId)
        let effectiveSelfId = selfPeerId.map { Self.normalizedPeerId($0) } ?? self.currentSelfPeerId
        if let effectiveSelfId, normPeer == effectiveSelfId {
            return self.localCosmetics(forPeerId: normPeer)
        }
        self.lock.lock()
        let remote = self.remoteUsers[normPeer]
        self.lock.unlock()
        return remote
    }

    public func setFrame(forPeerId peerId: Int64, frameId: String?, customFrameUrl: String? = nil) {
        let norm = Self.normalizedPeerId(peerId)
        self.setActiveSelfPeerId(norm)
        var entry = self.localCosmetics(forPeerId: norm) ?? FullGramUserCosmetics()
        let cleaned = frameId?.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.frameId = (cleaned?.isEmpty == false) ? cleaned : nil
        let cleanedUrl = customFrameUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.customFrameUrl = (cleanedUrl?.isEmpty == false) ? cleanedUrl : nil
        self.saveLocal(entry, forPeerId: norm)
        if Thread.isMainThread {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            NotificationCenter.default.post(name: FullGramAvatarFrames.didChangeNotification, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
                NotificationCenter.default.post(name: FullGramAvatarFrames.didChangeNotification, object: nil)
            }
        }
        self.pushToCloud(peerId: norm, entry: entry)
    }

    public func setProfileEffect(forPeerId peerId: Int64, effectId: String?) {
        let norm = Self.normalizedPeerId(peerId)
        self.setActiveSelfPeerId(norm)
        var entry = self.localCosmetics(forPeerId: norm) ?? FullGramUserCosmetics()
        let cleaned = effectId?.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.profileEffectId = (cleaned?.isEmpty == false) ? cleaned : nil
        self.saveLocal(entry, forPeerId: norm)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            NotificationCenter.default.post(name: FullGramProfileEffects.didChangeNotification, object: nil)
        }
        self.pushToCloud(peerId: norm, entry: entry)
    }

    public func setNickStyle(forPeerId peerId: Int64, colorHex: String?, glowEnabled: Bool) {
        let norm = Self.normalizedPeerId(peerId)
        self.setActiveSelfPeerId(norm)
        var entry = self.localCosmetics(forPeerId: norm) ?? FullGramUserCosmetics()
        let cleaned = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        entry.nickColor = (cleaned?.isEmpty == false) ? cleaned : nil
        entry.nickGlow = entry.nickColor != nil ? glowEnabled : false
        self.saveLocal(entry, forPeerId: norm)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            NotificationCenter.default.post(name: FullGramNicknameStyle.didChangeNotification, object: nil)
        }
        self.pushToCloud(peerId: norm, entry: entry)
    }

    private func saveLocal(_ entry: FullGramUserCosmetics, forPeerId peerId: Int64) {
        let norm = Self.normalizedPeerId(peerId)
        self.lock.lock()
        self.localCache[norm] = entry
        if entry.isEmpty {
            self.remoteUsers.removeValue(forKey: norm)
        } else {
            self.remoteUsers[norm] = entry
        }
        self.lock.unlock()

        if let data = try? JSONEncoder().encode(entry) {
            UserDefaults.standard.set(data, forKey: Self.localPrefix + "\(norm)")
        }
    }

    private func pushToCloud(peerId: Int64, entry: FullGramUserCosmetics) {
        let norm = Self.normalizedPeerId(peerId)
        self.lock.lock()
        self.pushWorkItem?.cancel()
        self.pushGeneration &+= 1
        let gen = self.pushGeneration
        let item = DispatchWorkItem { [weak self] in
            self?.performPushToCloud(peerId: norm, entry: entry, generation: gen)
        }
        self.pushWorkItem = item
        self.lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.65, execute: item)
    }

    private func performPushToCloud(peerId norm: Int64, entry: FullGramUserCosmetics, generation: Int, didRetry: Bool = false) {
        self.lock.lock()
        let isLatest = (self.pushGeneration == generation)
        self.lock.unlock()
        guard isLatest, let url = URL(string: Self.updateEndpointURL) else { return }

        let cloudFrameId = (entry.frameId == "custom_local") ? "" : (entry.frameId ?? "")
        let body: [String: Any] = [
            "peerId": String(norm),
            "frameId": cloudFrameId,
            "customFrameUrl": entry.customFrameUrl ?? "",
            "profileEffectId": entry.profileEffectId ?? "",
            "nickColor": entry.nickColor ?? "",
            "nickGlow": entry.nickGlow
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: body, options: []) else { return }

        FullGramAdmin.shared.ensureClientSession(peerId: norm, forceRefresh: didRetry) { [weak self] sessionResult in
            guard let self else { return }
            self.lock.lock()
            let stillLatest = (self.pushGeneration == generation)
            self.lock.unlock()
            guard stillLatest else { return }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15.0
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            let clientToken = (try? sessionResult.get())
            guard FullGramAdmin.shared.applyClientOrAdminAuthHeaders(to: &req, preferredClientToken: clientToken) else {
                return
            }
            req.httpBody = data
            Self.session.dataTask(with: req) { [weak self] _, response, _ in
                guard let self else { return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 401 && !didRetry {
                    FullGramAdmin.shared.clearClientSession()
                    self.performPushToCloud(peerId: norm, entry: entry, generation: generation, didRetry: true)
                    return
                }
                if (200 ..< 300).contains(status) {
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastSyncKey)
                }
            }.resume()
        }
    }

    public func uploadCustomFrame(
        peerId: Int64,
        data: Data,
        isGif: Bool = false,
        didRetry: Bool = false,
        completion: (@Sendable (Result<String, Error>) -> Void)? = nil
    ) {
        let norm = Self.normalizedPeerId(peerId)
        guard norm > 0, !data.isEmpty else {
            completion?(.failure(NSError(domain: "FullGramCloudCosmetics", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid frame data"])))
            return
        }
        var preparedData = data
        if !isGif, preparedData.count > 1_200_000, let uiImg = UIImage(data: preparedData) {
            let targetSize = CGSize(width: 320.0, height: 320.0)
            let renderer = UIGraphicsImageRenderer(size: targetSize)
            let resized = renderer.image { _ in
                uiImg.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            if let png = resized.pngData(), !png.isEmpty {
                preparedData = png
            }
        }
        let finalPayloadData = preparedData
        guard finalPayloadData.count <= 1_600 * 1024 else {
            DispatchQueue.main.async {
                completion?(.failure(NSError(domain: "FullGramCloudCosmetics", code: 413, userInfo: [NSLocalizedDescriptionKey: "Frame file exceeds 1.5 MB limit"])))
            }
            return
        }
        guard let uploadURL = URL(string: FullGramAdmin.workerBaseURL + "/cosmetics/upload-frame") else {
            completion?(.failure(NSError(domain: "FullGramCloudCosmetics", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid URL"])))
            return
        }

        FullGramAdmin.shared.ensureClientSession(peerId: norm, forceRefresh: didRetry) { [weak self] sessionResult in
            guard let self else { return }
            switch sessionResult {
            case let .failure(err):
                DispatchQueue.main.async { completion?(.failure(err)) }
            case let .success(token):
                let payload: [String: Any] = [
                    "peerId": String(norm),
                    "imageBase64": finalPayloadData.base64EncodedString(),
                    "ext": isGif ? "gif" : "png"
                ]
                guard let bodyData = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
                    DispatchQueue.main.async {
                        completion?(.failure(NSError(domain: "FullGramCloudCosmetics", code: 400, userInfo: [NSLocalizedDescriptionKey: "Encoding error"])))
                    }
                    return
                }
                var req = URLRequest(url: uploadURL)
                req.httpMethod = "POST"
                req.timeoutInterval = 25.0
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                _ = FullGramAdmin.shared.applyClientOrAdminAuthHeaders(to: &req, preferredClientToken: token)
                req.httpBody = bodyData

                Self.session.dataTask(with: req) { [weak self] respData, response, error in
                    guard let self else { return }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 401 && !didRetry {
                        FullGramAdmin.shared.clearClientSession()
                        self.uploadCustomFrame(peerId: norm, data: finalPayloadData, isGif: isGif, didRetry: true, completion: completion)
                        return
                    }
                    if let error {
                        DispatchQueue.main.async { completion?(.failure(error)) }
                        return
                    }
                    let json = respData.flatMap { try? JSONSerialization.jsonObject(with: $0, options: []) as? [String: Any] } ?? [:]
                    if (200 ..< 300).contains(status), let remoteUrl = json["url"] as? String, !remoteUrl.isEmpty {
                        self.setFrame(forPeerId: norm, frameId: "custom", customFrameUrl: remoteUrl)
                        DispatchQueue.main.async { completion?(.success(remoteUrl)) }
                    } else {
                        let msg = (json["error"] as? String) ?? "HTTP \(status)"
                        DispatchQueue.main.async {
                            completion?(.failure(NSError(domain: "FullGramCloudCosmetics", code: status, userInfo: [NSLocalizedDescriptionKey: msg])))
                        }
                    }
                }.resume()
            }
        }
    }

    public func refreshIfNeeded(maxAge: TimeInterval = 25.0) {
        let last = UserDefaults.standard.double(forKey: Self.lastSyncKey)
        if Date().timeIntervalSince1970 - last < maxAge {
            return
        }
        self.refreshNow(completion: nil)
    }

    public func refreshNow(completion: ((Bool) -> Void)? = nil) {
        guard let url = URL(string: Self.cosmeticsURL) else {
            completion?(false)
            return
        }
        self.lock.lock()
        if let completion {
            self.pendingCompletions.append(completion)
        }
        if self.isRefreshing {
            self.lock.unlock()
            return
        }
        self.isRefreshing = true
        self.lock.unlock()

        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        Self.session.dataTask(with: req) { [weak self] data, response, _ in
            guard let self else { return }
            let drainCompletions: (Bool) -> Void = { ok in
                self.lock.lock()
                self.isRefreshing = false
                let completions = self.pendingCompletions
                self.pendingCompletions.removeAll()
                self.lock.unlock()
                DispatchQueue.main.async {
                    if ok {
                        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
                        NotificationCenter.default.post(name: FullGramAvatarFrames.didChangeNotification, object: nil)
                        NotificationCenter.default.post(name: FullGramProfileEffects.didChangeNotification, object: nil)
                        NotificationCenter.default.post(name: FullGramNicknameStyle.didChangeNotification, object: nil)
                    }
                    for cb in completions { cb(ok) }
                }
            }
            guard let http = response as? HTTPURLResponse,
                  (200 ..< 300).contains(http.statusCode),
                  let data,
                  data.count <= 1_000_000,
                  let payload = try? JSONDecoder().decode(FullGramCosmeticsPayload.self, from: data) else {
                drainCompletions(false)
                return
            }

            try? data.write(to: self.cacheFileURL, options: .atomic)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastSyncKey)

            var mapped: [Int64: FullGramUserCosmetics] = [:]
            for (k, v) in payload.users {
                if let id = Int64(k), !v.isEmpty {
                    mapped[Self.normalizedPeerId(id)] = v
                }
            }
            self.lock.lock()
            self.remoteUsers = mapped
            self.lock.unlock()

            drainCompletions(true)
        }.resume()
    }
}

// MARK: - Кастомные стили ников (палитра цветов + неоновое свечение на профиль)

public struct FullGramNicknameColorOption: Equatable, Sendable {
    public let id: String
    public let title: String
    public let hex: String
}

public enum FullGramNicknameStyle {
    public static let didChangeNotification = Notification.Name("FullGram.NicknameStyleChanged")

    public static let palette: [FullGramNicknameColorOption] = [
        FullGramNicknameColorOption(id: "cyan", title: "Неоновый бирюзовый", hex: "#00F5D4"),
        FullGramNicknameColorOption(id: "pink", title: "Неоновый розовый", hex: "#FF2A85"),
        FullGramNicknameColorOption(id: "blue", title: "Электрик синий", hex: "#0A84FF"),
        FullGramNicknameColorOption(id: "purple", title: "Фиолетовый неон", hex: "#BF5AF2"),
        FullGramNicknameColorOption(id: "gold", title: "Золотой", hex: "#FFD60A"),
        FullGramNicknameColorOption(id: "orange", title: "Огненный оранжевый", hex: "#FF9500"),
        FullGramNicknameColorOption(id: "red", title: "Неоновый алый", hex: "#FF3B30"),
        FullGramNicknameColorOption(id: "green", title: "Матричный зелёный", hex: "#00FF66"),
        FullGramNicknameColorOption(id: "emerald", title: "Изумрудный", hex: "#30D158"),
        FullGramNicknameColorOption(id: "ice", title: "Ледяной голубой", hex: "#64D2FF"),
        FullGramNicknameColorOption(id: "lavender", title: "Лавандовый", hex: "#A78BFA"),
        FullGramNicknameColorOption(id: "sakura", title: "Сакура", hex: "#FF85B3"),
        FullGramNicknameColorOption(id: "lime", title: "Кислотный лайм", hex: "#A3E635"),
        FullGramNicknameColorOption(id: "indigo", title: "Индиго", hex: "#5E5CE6"),
        FullGramNicknameColorOption(id: "coral", title: "Коралловый", hex: "#FB7185"),
        FullGramNicknameColorOption(id: "silver", title: "Белый хром", hex: "#F8FAFC")
    ]

    public static func colorHex(forPeerId peerId: Int64?, selfPeerId: Int64?) -> String? {
        guard let cosmetics = FullGramCloudCosmetics.shared.cosmetics(forPeerId: peerId, selfPeerId: selfPeerId),
              let hex = cosmetics.nickColor,
              !hex.isEmpty else {
            return nil
        }
        return hex
    }

    public static func glowEnabled(forPeerId peerId: Int64?, selfPeerId: Int64?) -> Bool {
        guard let cosmetics = FullGramCloudCosmetics.shared.cosmetics(forPeerId: peerId, selfPeerId: selfPeerId) else {
            return false
        }
        return cosmetics.nickGlow
    }

    public static func style(forPeerId peerId: Int64?, selfPeerId: Int64?) -> (color: UIColor, glowEnabled: Bool)? {
        guard let hex = self.colorHex(forPeerId: peerId, selfPeerId: selfPeerId),
              let rgb = FullGramThemeColors.parse(hex) else {
            return nil
        }
        let glow = self.glowEnabled(forPeerId: peerId, selfPeerId: selfPeerId)
        return (UIColor(rgb: rgb), glow)
    }

    public static func setOwnStyle(peerId: Int64, colorHex: String?, glowEnabled: Bool) {
        FullGramCloudCosmetics.shared.setNickStyle(forPeerId: peerId, colorHex: colorHex, glowEnabled: glowEnabled)
    }

    public static func statusSummary(forPeerId peerId: Int64, selfPeerId: Int64?) -> String {
        guard let hex = self.colorHex(forPeerId: peerId, selfPeerId: selfPeerId) else {
            return "Стандартный"
        }
        let option = self.palette.first(where: { $0.hex.caseInsensitiveCompare(hex) == .orderedSame })?.title ?? hex
        let glow = self.glowEnabled(forPeerId: peerId, selfPeerId: selfPeerId)
        return glow ? "\(option) · Неон" : option
    }

    public static func styledAttributedString(
        _ text: String,
        baseFont: UIFont,
        baseColor: UIColor,
        peerId: Int64?,
        selfPeerId: Int64?
    ) -> NSAttributedString {
        guard !text.isEmpty, let style = self.style(forPeerId: peerId, selfPeerId: selfPeerId) else {
            return NSAttributedString(string: text, attributes: [.font: baseFont, .foregroundColor: baseColor])
        }
        var attrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: style.color
        ]
        if style.glowEnabled {
            let shadow = NSShadow()
            shadow.shadowColor = style.color.withAlphaComponent(0.90)
            shadow.shadowOffset = .zero
            shadow.shadowBlurRadius = 9.0
            attrs[.shadow] = shadow
        }
        return NSAttributedString(string: text, attributes: attrs)
    }

    public static func applyGlow(to layer: CALayer, style: (color: UIColor, glowEnabled: Bool)?, radius: CGFloat = 9.0) {
        if let style, style.glowEnabled {
            let color = style.color.cgColor
            if layer.shadowColor != color { layer.shadowColor = color }
            if layer.shadowRadius != radius { layer.shadowRadius = radius }
            if layer.shadowOpacity != 1.0 { layer.shadowOpacity = 1.0 }
            if layer.shadowOffset != .zero { layer.shadowOffset = .zero }
            if layer.masksToBounds { layer.masksToBounds = false }
        } else if layer.shadowOpacity != 0.0 {
            layer.shadowColor = nil
            layer.shadowRadius = 0.0
            layer.shadowOpacity = 0.0
        }
    }
}

// MARK: - Message deletion effects

public enum FullGramPaperTrashAnimator {
    @MainActor private static let ashContext = CIContext(options: [.cacheIntermediates: false])
    @MainActor
    public static func animateDelete(snapshots: [(view: UIView, frameInHost: CGRect)], in hostView: UIView, styleRaw: Int = 1, speed: Int = 1, strength: Int = 1, bottomInset: CGFloat = 0.0) {
        guard !snapshots.isEmpty, styleRaw != 0 else { return }

        let timing = [1.35, 1.0, 0.72][min(2, max(0, speed))]
        let intensity: CGFloat = [0.70, 1.0, 1.35][min(2, max(0, strength))]
        let effectiveBottomInset = max(hostView.safeAreaInsets.bottom, bottomInset)

        if styleRaw == 2 {
            self.animateFragments(snapshots: snapshots, in: hostView, explosive: false, timing: timing, intensity: intensity)
            return
        }
        if styleRaw == 3 {
            self.animateBlackHole(snapshots: snapshots, in: hostView, timing: timing, intensity: intensity, bottomInset: effectiveBottomInset)
            return
        }
        if styleRaw == 4 {
            self.animateFragments(snapshots: snapshots, in: hostView, explosive: true, timing: timing, intensity: intensity)
            return
        }

        let binSize = CGSize(width: 76.0, height: 86.0)
        let bin = FullGramTrashBinView(frame: CGRect(origin: .zero, size: binSize))
        let binY = max(binSize.height * 0.5 + 16.0, hostView.bounds.maxY - effectiveBottomInset - 56.0)
        bin.center = CGPoint(x: hostView.bounds.midX, y: binY)
        bin.isUserInteractionEnabled = false
        bin.alpha = 0.0
        bin.transform = CGAffineTransform(translationX: 0.0, y: 20.0)
        hostView.addSubview(bin)
        UIView.animate(withDuration: 0.16 * timing) {
            bin.alpha = 1.0
            bin.transform = .identity
        }
        bin.setLidOpen(true, delay: 0.04 * timing)

        for (index, item) in snapshots.enumerated() {
            let delay = Double(index) * 0.045 * timing
            let message = item.view
            message.frame = item.frameInHost
            hostView.addSubview(message)

            let origin = message.center
            let mouth = CGPoint(x: bin.center.x, y: bin.frame.minY + 28.0)
            let paper = FullGramCrumpledPaperBallView(frame: CGRect(x: 0.0, y: 0.0, width: 38.0, height: 38.0))
            paper.center = origin
            paper.alpha = 0.0
            hostView.addSubview(paper)

            UIView.animateKeyframes(withDuration: 0.56 * timing, delay: delay, options: [.calculationModeCubic], animations: {
                UIView.addKeyframe(withRelativeStartTime: 0.0, relativeDuration: 0.30) {
                    message.transform = CGAffineTransform(rotationAngle: -0.18).scaledBy(x: 0.23, y: 0.48)
                    message.alpha = 0.0
                    paper.alpha = 1.0
                }
                UIView.addKeyframe(withRelativeStartTime: 0.30, relativeDuration: 0.32) {
                    paper.center = CGPoint(x: (origin.x + mouth.x) * 0.5, y: min(origin.y, mouth.y) - 34.0 * intensity)
                    paper.transform = CGAffineTransform(rotationAngle: 0.7)
                }
                UIView.addKeyframe(withRelativeStartTime: 0.62, relativeDuration: 0.38) {
                    paper.center = mouth
                    paper.transform = CGAffineTransform(rotationAngle: 1.5).scaledBy(x: 0.35, y: 0.35)
                    paper.alpha = 0.0
                }
            }, completion: { _ in
                message.removeFromSuperview()
                paper.removeFromSuperview()
                bin.pulseImpact()
                if index == snapshots.count - 1 {
                    bin.setLidOpen(false, delay: 0.0)
                }
            })
        }
        let finish = (0.56 + Double(snapshots.count - 1) * 0.045) * timing
        UIView.animate(withDuration: 0.20 * timing, delay: finish + 0.10 * timing, options: [.curveEaseIn], animations: {
            bin.alpha = 0.0
            bin.transform = CGAffineTransform(translationX: 0.0, y: 18.0)
        }, completion: { _ in bin.removeFromSuperview() })
    }

    @MainActor
    private static func animateFragments(snapshots: [(view: UIView, frameInHost: CGRect)], in hostView: UIView, explosive: Bool, timing: Double, intensity: CGFloat) {
        if explosive {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }
        for (index, item) in snapshots.enumerated() {
            let frame = item.frameInHost
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let delay = Double(index) * 0.035 * timing
            guard let original = (item.view as? UIImageView)?.image?.cgImage else {
                item.view.frame = frame
                hostView.addSubview(item.view)
                UIView.animate(withDuration: 0.25 * timing, animations: {
                    item.view.alpha = 0.0
                }, completion: { _ in item.view.removeFromSuperview() })
                continue
            }
            var image = original
            if !explosive {
                let source = CIImage(cgImage: original)
                let ash = source.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.0])
                image = self.ashContext.createCGImage(ash, from: source.extent) ?? original
            }
            let tileSize: CGFloat = explosive ? 21.0 : 9.0
            let columns = min(20, max(1, Int(ceil(frame.width / tileSize))))
            let rows = min(9, max(1, Int(ceil(frame.height / tileSize))))
            let width = frame.width / CGFloat(columns)
            let height = frame.height / CGFloat(rows)
            for row in 0 ..< rows {
                for column in 0 ..< columns {
                    let fragment = UIView(frame: CGRect(x: frame.minX + CGFloat(column) * width, y: frame.minY + CGFloat(row) * height, width: width, height: height))
                    fragment.layer.contents = image
                    fragment.layer.contentsRect = CGRect(x: CGFloat(column) / CGFloat(columns), y: CGFloat(row) / CGFloat(rows), width: 1.0 / CGFloat(columns), height: 1.0 / CGFloat(rows))
                    hostView.addSubview(fragment)

                    let offset = CGPoint(x: fragment.center.x - center.x, y: fragment.center.y - center.y)
                    let angle = atan2(offset.y, offset.x) + CGFloat.random(in: -0.24 ... 0.24)
                    let distance = CGFloat.random(in: 58.0 ... 135.0)
                    let dx = explosive ? cos(angle) * distance * intensity : CGFloat.random(in: -20.0 ... 5.0) * intensity
                    let dy = explosive ? sin(angle) * distance * intensity + 24.0 : CGFloat.random(in: 16.0 ... 44.0) * intensity
                    let start = delay + (explosive ? 0.0 : Double(columns - column - 1) / Double(columns) * 0.24 * timing)
                    let duration = explosive ? 0.47 : 0.42
                    UIView.animateKeyframes(withDuration: duration * timing, delay: start, options: [.calculationModeCubic], animations: {
                        UIView.addKeyframe(withRelativeStartTime: 0.0, relativeDuration: 0.37) {
                            fragment.transform = CGAffineTransform(translationX: dx * 0.73, y: dy * 0.48)
                                .rotated(by: explosive ? angle * 0.20 : 0.10)
                                .scaledBy(x: explosive ? 0.84 : 0.54, y: explosive ? 0.84 : 0.54)
                            fragment.alpha = explosive ? 0.95 : 0.65
                        }
                        UIView.addKeyframe(withRelativeStartTime: 0.37, relativeDuration: 0.63) {
                            fragment.transform = CGAffineTransform(translationX: dx, y: dy)
                                .rotated(by: explosive ? angle * 0.63 : 0.22)
                                .scaledBy(x: 0.16, y: 0.16)
                            fragment.alpha = 0.0
                        }
                    }, completion: { _ in fragment.removeFromSuperview() })
                }
            }

            if explosive {
                let ring = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 44.0, height: 44.0))
                ring.center = center
                ring.layer.cornerRadius = 22.0
                ring.layer.borderWidth = 2.0
                ring.layer.borderColor = UIColor(rgb: 0xFFC187).cgColor
                ring.backgroundColor = UIColor(rgb: 0xFFF1D5).withAlphaComponent(0.35)
                ring.alpha = 0.0
                ring.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
                hostView.addSubview(ring)
                UIView.animateKeyframes(withDuration: 0.29 * timing, delay: delay, options: [], animations: {
                    UIView.addKeyframe(withRelativeStartTime: 0.0, relativeDuration: 0.16) {
                        ring.alpha = 1.0
                        ring.transform = .identity
                    }
                    UIView.addKeyframe(withRelativeStartTime: 0.16, relativeDuration: 0.84) {
                        ring.alpha = 0.0
                        ring.transform = CGAffineTransform(scaleX: 3.4, y: 3.4)
                    }
                }, completion: { _ in ring.removeFromSuperview() })
            }
        }
    }

    @MainActor
    private static func animateBlackHole(snapshots: [(view: UIView, frameInHost: CGRect)], in hostView: UIView, timing: Double, intensity: CGFloat, bottomInset: CGFloat) {
        guard let first = snapshots.first else { return }
        let frame = first.frameInHost
        let bounds = hostView.bounds
        let offset: CGFloat = frame.midX < bounds.midX ? 64.0 : -64.0
        let maxY = max(bounds.minY + 55.0, bounds.maxY - bottomInset - 55.0)
        let center = CGPoint(x: min(bounds.maxX - 44.0, max(bounds.minX + 44.0, frame.midX + offset)),
                             y: min(maxY, max(bounds.minY + 55.0, frame.midY + 22.0)))
        let vortex = UIView(frame: CGRect(x: 0.0, y: 0.0, width: 84.0 * intensity, height: 84.0 * intensity))
        vortex.center = center
        vortex.alpha = 0.0
        vortex.transform = CGAffineTransform(scaleX: 0.18, y: 0.18)
        hostView.addSubview(vortex)

        let halo = CAGradientLayer()
        halo.type = .radial
        halo.frame = vortex.bounds
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1.0, y: 1.0)
        halo.colors = [UIColor.black.cgColor, UIColor(rgb: 0x0E0A15).cgColor, UIColor(rgb: 0x9163DA).withAlphaComponent(0.83).cgColor, UIColor.clear.cgColor]
        halo.locations = [0.0, 0.25, 0.43, 0.70]
        vortex.layer.addSublayer(halo)

        UIView.animate(withDuration: 0.16 * timing) {
            vortex.alpha = 1.0
            vortex.transform = .identity
        }

        for (index, item) in snapshots.enumerated() {
            let message = item.view
            message.frame = item.frameInHost
            let dx = message.center.x - center.x
            let dy = message.center.y - center.y
            let bearing = atan2(dy, dx)
            let radius = hypot(dx, dy)
            hostView.addSubview(message)
            UIView.animateKeyframes(withDuration: 0.56 * timing, delay: Double(index) * 0.035 * timing, options: [.calculationModeCubic], animations: {
                UIView.addKeyframe(withRelativeStartTime: 0.0, relativeDuration: 0.30) {
                    let angle = bearing + 0.23
                    message.center = CGPoint(x: center.x + cos(angle) * radius * 0.86, y: center.y + sin(angle) * radius * 0.86)
                    message.transform = CGAffineTransform(rotationAngle: 0.12).scaledBy(x: 0.95, y: 0.88)
                }
                UIView.addKeyframe(withRelativeStartTime: 0.30, relativeDuration: 0.40) {
                    let angle = bearing + 0.89 * intensity
                    message.center = CGPoint(x: center.x + cos(angle) * radius * 0.37, y: center.y + sin(angle) * radius * 0.37)
                    message.transform = CGAffineTransform(rotationAngle: 0.66).scaledBy(x: 0.46, y: 0.32)
                }
                UIView.addKeyframe(withRelativeStartTime: 0.70, relativeDuration: 0.30) {
                    message.center = center
                    message.transform = CGAffineTransform(rotationAngle: 1.65).scaledBy(x: 0.025, y: 0.025)
                    message.alpha = 0.0
                }
            }, completion: { _ in message.removeFromSuperview() })
        }

        UIView.animate(withDuration: 0.21 * timing, delay: (0.56 + Double(snapshots.count - 1) * 0.035) * timing, options: [.curveEaseIn], animations: {
            vortex.alpha = 0.0
            vortex.transform = CGAffineTransform(scaleX: 0.08, y: 0.08)
        }, completion: { _ in vortex.removeFromSuperview() })
    }
}

private final class FullGramCrumpledPaperBallView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        self.backgroundColor = .clear
        self.isUserInteractionEnabled = false

        let s = min(frame.width, frame.height) / 56.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            return CGPoint(x: x * s, y: y * s)
        }

        // Outer irregular crumpled silhouette
        let outerPath = UIBezierPath()
        outerPath.move(to: pt(28, 3))
        outerPath.addLine(to: pt(41, 7))
        outerPath.addLine(to: pt(51, 17))
        outerPath.addLine(to: pt(53, 31))
        outerPath.addLine(to: pt(46, 44))
        outerPath.addLine(to: pt(34, 52))
        outerPath.addLine(to: pt(19, 51))
        outerPath.addLine(to: pt(8, 43))
        outerPath.addLine(to: pt(3, 29))
        outerPath.addLine(to: pt(8, 14))
        outerPath.addLine(to: pt(18, 6))
        outerPath.close()

        let baseLayer = CAShapeLayer()
        baseLayer.path = outerPath.cgPath
        baseLayer.fillColor = UIColor(rgb: 0xF5F6FA).cgColor
        baseLayer.strokeColor = UIColor(rgb: 0xB8C0CC).cgColor
        baseLayer.lineWidth = 1.5 * s
        baseLayer.lineJoin = .round
        baseLayer.shadowColor = UIColor.black.cgColor
        baseLayer.shadowOpacity = 0.32
        baseLayer.shadowRadius = 7.0 * s
        baseLayer.shadowOffset = CGSize(width: 0.0, height: 3.5 * s)
        self.layer.addSublayer(baseLayer)

        // Shaded origami facets for 3D crumpled paper depth
        func addFacet(_ points: [CGPoint], color: UIColor) {
            let p = UIBezierPath()
            guard let first = points.first else { return }
            p.move(to: first)
            for next in points.dropFirst() { p.addLine(to: next) }
            p.close()
            let layer = CAShapeLayer()
            layer.path = p.cgPath
            layer.fillColor = color.cgColor
            self.layer.addSublayer(layer)
        }

        // Bright top-left highlight facet
        addFacet([pt(28, 3), pt(41, 7), pt(31, 21), pt(18, 17), pt(18, 6)], color: UIColor(white: 1.0, alpha: 0.95))
        // Mid-tone right facet
        addFacet([pt(41, 7), pt(51, 17), pt(53, 31), pt(35, 30), pt(31, 21)], color: UIColor(rgb: 0xE6EAF2))
        // Deeper bottom-right shadow facet
        addFacet([pt(53, 31), pt(46, 44), pt(34, 52), pt(27, 37), pt(35, 30)], color: UIColor(rgb: 0xCFD6E2))
        // Lower-left shadow facet
        addFacet([pt(34, 52), pt(19, 51), pt(8, 43), pt(17, 32), pt(27, 37)], color: UIColor(rgb: 0xDCE1EB))
        // Left mid facet
        addFacet([pt(8, 43), pt(3, 29), pt(8, 14), pt(18, 17), pt(17, 32)], color: UIColor(rgb: 0xECEFF5))
        // Center crumpled pocket
        addFacet([pt(18, 17), pt(31, 21), pt(35, 30), pt(27, 37), pt(17, 32)], color: UIColor(rgb: 0xF9FAFC))

        // Crisp paper fold creases + tiny faux text scribbles
        let creases = CAShapeLayer()
        let cPath = UIBezierPath()
        cPath.move(to: pt(18, 6)); cPath.addLine(to: pt(18, 17)); cPath.addLine(to: pt(31, 21)); cPath.addLine(to: pt(41, 7))
        cPath.move(to: pt(8, 14)); cPath.addLine(to: pt(18, 17)); cPath.addLine(to: pt(17, 32)); cPath.addLine(to: pt(8, 43))
        cPath.move(to: pt(31, 21)); cPath.addLine(to: pt(35, 30)); cPath.addLine(to: pt(53, 31))
        cPath.move(to: pt(17, 32)); cPath.addLine(to: pt(27, 37)); cPath.addLine(to: pt(35, 30))
        cPath.move(to: pt(27, 37)); cPath.addLine(to: pt(34, 52))
        cPath.move(to: pt(18, 17)); cPath.addLine(to: pt(27, 37))
        creases.path = cPath.cgPath
        creases.fillColor = nil
        creases.strokeColor = UIColor(rgb: 0x9AA4B4, alpha: 0.85).cgColor
        creases.lineWidth = 1.25 * s
        creases.lineCap = .round
        creases.lineJoin = .round
        self.layer.addSublayer(creases)

        // Subtle ink lines hinting at deleted chat text on the paper
        let inkLines = CAShapeLayer()
        let iPath = UIBezierPath()
        iPath.move(to: pt(21, 23)); iPath.addLine(to: pt(29, 25))
        iPath.move(to: pt(20, 28)); iPath.addLine(to: pt(31, 30))
        inkLines.path = iPath.cgPath
        inkLines.strokeColor = UIColor(rgb: 0x6B778C, alpha: 0.45).cgColor
        inkLines.lineWidth = 1.4 * s
        inkLines.lineCap = .round
        self.layer.addSublayer(inkLines)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class FullGramTrashBinView: UIView {
    private let bin = UIView()
    private let lid = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false

        let width = frame.width
        self.bin.frame = CGRect(x: 15.0, y: 30.0, width: width - 30.0, height: 48.0)
        self.bin.layer.cornerRadius = 12.0
        self.bin.layer.borderWidth = 1.0
        self.bin.layer.borderColor = UIColor(white: 1.0, alpha: 0.22).cgColor
        self.bin.backgroundColor = UIColor(rgb: 0x2E3643)
        self.bin.layer.shadowColor = UIColor.black.cgColor
        self.bin.layer.shadowOffset = CGSize(width: 0.0, height: 5.0)
        self.bin.layer.shadowRadius = 9.0
        self.bin.layer.shadowOpacity = 0.28
        self.addSubview(self.bin)

        for offset in [-9.0, 0.0, 9.0] as [CGFloat] {
            let rib = UIView(frame: CGRect(x: self.bin.bounds.midX + offset - 1.0, y: 13.0, width: 2.0, height: 23.0))
            rib.backgroundColor = UIColor(white: 1.0, alpha: 0.26)
            rib.layer.cornerRadius = 1.0
            self.bin.addSubview(rib)
        }

        self.lid.bounds = CGRect(x: 0.0, y: 0.0, width: width - 23.0, height: 8.0)
        self.lid.layer.anchorPoint = CGPoint(x: 0.13, y: 0.5)
        self.lid.layer.position = CGPoint(x: 18.0, y: 29.0)
        self.lid.layer.cornerRadius = 4.0
        self.lid.backgroundColor = UIColor(rgb: 0x69788A)
        self.addSubview(self.lid)

        let handle = UIView(frame: CGRect(x: self.lid.bounds.midX - 7.0, y: -5.0, width: 14.0, height: 6.0))
        handle.layer.cornerRadius = 3.0
        handle.backgroundColor = self.lid.backgroundColor
        self.lid.addSubview(handle)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setLidOpen(_ open: Bool, delay: TimeInterval) {
        UIView.animate(withDuration: 0.18, delay: delay, options: [.beginFromCurrentState, .curveEaseInOut]) {
            self.lid.transform = open ? CGAffineTransform(rotationAngle: -0.92) : .identity
        }
    }

    func pulseImpact() {
        UIView.animateKeyframes(withDuration: 0.18, delay: 0.0, options: [.beginFromCurrentState], animations: {
            UIView.addKeyframe(withRelativeStartTime: 0.0, relativeDuration: 0.35) {
                self.bin.transform = CGAffineTransform(translationX: 0.0, y: 2.0).scaledBy(x: 1.04, y: 0.93)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.35, relativeDuration: 0.65) {
                self.bin.transform = .identity
            }
        })
    }
}
