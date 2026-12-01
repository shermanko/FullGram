import Foundation

public struct FullGramBackupPayload: Codable {
    public let version: Int
    public let exportedAt: TimeInterval
    public let boolDefaults: [String: Bool]
    public let intDefaults: [String: Int]
    public let doubleDefaults: [String: Double]
    public let stringDefaults: [String: String]
    public let stringArrayDefaults: [String: [String]]
    public let floatArrayDefaults: [String: [Float]]
    public let plugins: [FullGramPluginDescriptor]
}

public struct FullGramBackupInspection {
    public let settingsCount: Int
    public let pluginsCount: Int
    public let hasAntiScamWhitelist: Bool
    public let whitelistDomains: [String]
}

public enum FullGramBackup {
    public static let didRestoreNotification = Notification.Name("FullGram.BackupRestored")

    private static let trackedPrefixes = ["fullgram."]
    private static let excludedPrivacyKeys: Set<String> = [
        "fullgram.privacy.faceIdEnabled",
        "fullgram.privacy.lockedChats",
        "fullgram.extras.privateMode",
        "fullgram.extras.privateModeHidePreviews",
        "fullgram.extras.privateModeHideUsername",
        "fullgram.extras.hidePhoneNumber",
        "fullgram.plugins.catalogURL",
        "fullgram.plugins.systemEnabled",
        "fullgram.plugins.backgroundEnabled",
        "fullgram.plugins.cachedProfile",
        "fullgram.plugins.originalNickname",
        // A crafted backup must not redirect AI/badge traffic to a foreign server,
        // disable Anti-Scam protections, inject prompts/regexes/font paths, or forge economy state.
        "fullgram.ai.endpoint",
        "fullgram.ai.customPrompt",
        "fullgram.ai.provider",
        "fullgram.ai.model",
        "fullgram.ai.allowReadChat",
        "fullgram.ai.allowChatList",
        "fullgram.ai.allowDraft",
        "fullgram.ai.allowConfirmSend",
        "fullgram.ai.enabled",
        "fullgram.autoResponder.mode",
        "fullgram.autoResponder.customText",
        "fullgram.autoResponder.cooldownSec",
        "fullgram.autoResponder.groupsMention",
        "fullgram.autoResponder.enabledSince",
        "fullgram.autoResponder.sentCount",
        "fullgram.badges.url",
        "fullgram.appearance.customFonts",
        "fullgram.appearance.slowMotion",
        "fullgram.antiscam.enabled",
        "fullgram.antiscam.checkLinks",
        "fullgram.antiscam.warnShorteners",
        "fullgram.antiscam.protectDangerFiles",
        "fullgram.antiscam.markScamMessages",
        "fullgram.antiscam.antiOffer",
        "fullgram.antiscam.antiOtc",
        "fullgram.antiscam.ruleTemplates",
        "fullgram.antiscam.ruleBanByTemplates",
        "fullgram.antiscam.ruleBanByLinks",
        "fullgram.antiscam.ruleBanNewAccounts",
        "fullgram.antiscam.ruleNewAccountMinId",
        "fullgram.antiscam.ruleNewAccountNoAvatar",
        "fullgram.antiscam.ruleBanMassJoins",
        "fullgram.antiscam.ruleMassJoinLimit",
        "fullgram.antiscam.ruleMassJoinWindow",
        "fullgram.antiscam.ruleAutoBanInAdminGroups",
        "fullgram.economy.state.v1",
        "fullgram.economy.lastSync"
    ]
    private static let maxBackupBytes = 8 * 1024 * 1024
    private static let maxImportedPlugins = 200
    private static let maxPluginCodeBytes = 256 * 1024
    private static let backupVersion = 1

    private static func isPortableKey(_ key: String) -> Bool {
        return Self.trackedPrefixes.contains(where: { key.hasPrefix($0) })
            && !Self.excludedPrivacyKeys.contains(key)
            && !key.hasPrefix("fullgram.appearance.fontPS.")
            && !key.hasPrefix("fullgram.flags.")
            && !key.hasPrefix("fullgram.watchdog.")
            && !key.hasPrefix("fullgram.plugin.store.")
    }

    private static func decodeBackup(_ data: Data) throws -> FullGramBackupPayload {
        let payload = try JSONDecoder().decode(FullGramBackupPayload.self, from: data)
        guard payload.version == Self.backupVersion else {
            throw NSError(domain: "FullGramBackup", code: 2, userInfo: [NSLocalizedDescriptionKey: "Неподдерживаемая версия резервной копии"])
        }
        return payload
    }

    private static func readBackupData(url: URL) throws -> Data {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > Self.maxBackupBytes {
            throw NSError(domain: "FullGramBackup", code: 1, userInfo: [NSLocalizedDescriptionKey: "Backup file is too large"])
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maxBackupBytes + 1) ?? Data()
        if data.count > Self.maxBackupBytes {
            throw NSError(domain: "FullGramBackup", code: 1, userInfo: [NSLocalizedDescriptionKey: "Backup file is too large"])
        }
        return data
    }
    private static let antiScamWhitelistKey = "fullgram.antiscam.whitelist"

    public static func exportToTemporaryFile() -> URL? {
        let dict = UserDefaults.standard.dictionaryRepresentation()
        var bools: [String: Bool] = [:]
        var ints: [String: Int] = [:]
        var doubles: [String: Double] = [:]
        var strings: [String: String] = [:]
        var stringArrays: [String: [String]] = [:]
        var floatArrays: [String: [Float]] = [:]

        for (key, value) in dict {
            guard Self.isPortableKey(key) else { continue }
            if let n = value as? NSNumber {
                if CFGetTypeID(n) == CFBooleanGetTypeID() {
                    bools[key] = n.boolValue
                } else {
                    let d = n.doubleValue
                    guard d.isFinite else { continue }
                    if d == d.rounded() && abs(d) < Double(Int.max / 2) {
                        ints[key] = n.intValue
                    } else {
                        doubles[key] = d
                    }
                }
            } else if let s = value as? String {
                strings[key] = s
            } else if let arr = value as? [String] {
                stringArrays[key] = arr
            } else if let numArr = value as? [NSNumber] {
                let floats = numArr.map { $0.floatValue }.filter { $0.isFinite }
                if floats.count == numArr.count {
                    floatArrays[key] = floats
                }
            }
        }

        let payload = FullGramBackupPayload(
            version: Self.backupVersion,
            exportedAt: Date().timeIntervalSince1970,
            boolDefaults: bools,
            intDefaults: ints,
            doubleDefaults: doubles,
            stringDefaults: strings,
            stringArrayDefaults: stringArrays,
            floatArrayDefaults: floatArrays,
            plugins: FullGramPluginManager.shared.allPlugins().filter { !$0.isBuiltIn }
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard payload.plugins.count <= Self.maxImportedPlugins,
              payload.plugins.allSatisfy({ $0.code.utf8.count <= Self.maxPluginCodeBytes }),
              let data = try? encoder.encode(payload),
              data.count <= Self.maxBackupBytes else { return nil }

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd_HH-mm"
        let filename = "FullGram-Backup-\(df.string(from: Date()))-\(UUID().uuidString).fullgram"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    public static func inspectFile(url: URL) throws -> FullGramBackupInspection {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let data = try Self.readBackupData(url: url)
        let payload = try Self.decodeBackup(data)
        let domains = payload.stringArrayDefaults[Self.antiScamWhitelistKey] ?? []
        let totalSettings = payload.boolDefaults.count
            + payload.intDefaults.count
            + payload.doubleDefaults.count
            + payload.stringDefaults.count
            + payload.stringArrayDefaults.count
            + payload.floatArrayDefaults.count
        return FullGramBackupInspection(
            settingsCount: totalSettings,
            pluginsCount: payload.plugins.count,
            hasAntiScamWhitelist: !domains.isEmpty,
            whitelistDomains: domains
        )
    }

    public static func importFromFile(url: URL, allowAntiScamWhitelist: Bool = false) throws -> (settingsCount: Int, pluginsCount: Int) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let data = try Self.readBackupData(url: url)
        let payload = try Self.decodeBackup(data)

        var count = 0
        let defaults = UserDefaults.standard
        let isAllowedKey: (String) -> Bool = { key in
            Self.isPortableKey(key)
                && (key != Self.antiScamWhitelistKey || allowAntiScamWhitelist)
        }
        for (k, v) in payload.boolDefaults where isAllowedKey(k) {
            defaults.set(v, forKey: k)
            count += 1
        }
        for (k, v) in payload.intDefaults where isAllowedKey(k) {
            defaults.set(v, forKey: k)
            count += 1
        }
        for (k, v) in payload.doubleDefaults where isAllowedKey(k) {
            defaults.set(v, forKey: k)
            count += 1
        }
        for (k, v) in payload.stringDefaults where isAllowedKey(k) {
            defaults.set(v, forKey: k)
            count += 1
        }
        for (k, v) in payload.stringArrayDefaults {
            if !isAllowedKey(k) { continue }
            if k == Self.antiScamWhitelistKey && !allowAntiScamWhitelist { continue }
            defaults.set(v, forKey: k)
            count += 1
        }
        for (k, v) in payload.floatArrayDefaults where isAllowedKey(k) {
            defaults.set(v.map { NSNumber(value: $0) }, forKey: k)
            count += 1
        }

        FullGramThemeColors.invalidateCache()
        FullGramAntiScam.shared.invalidateCache()
        FullGramMixer.invalidateCache()
        FullGramNoiseReductionMode.invalidateCache()
        FullGramVoiceMode.invalidateCache()
        FullGramBleepSound.invalidateCache()
        FullGramAvatarFrames.invalidateCache()
        FullGramAIStore.invalidateCache()
        FullGramBadges.invalidateCache()

        var importedPlugins = 0
        for plugin in payload.plugins.lazy.filter({ !$0.isBuiltIn }).prefix(Self.maxImportedPlugins) where plugin.code.utf8.count <= Self.maxPluginCodeBytes {
            // Imported code is never auto-run: the user must enable each plugin explicitly.
            FullGramPluginManager.shared.savePlugin(
                id: UUID().uuidString,
                name: plugin.name,
                language: plugin.language,
                code: plugin.code,
                enabled: false,
                backgroundEnabled: false
            )
            importedPlugins += 1
        }

        let notify = {
            NotificationCenter.default.post(name: FullGramThemeColors.didChangeNotification, object: nil)
            NotificationCenter.default.post(name: FullGramMixer.didChangeNotification, object: nil)
            NotificationCenter.default.post(name: FullGramAntiScam.didChangeNotification, object: nil)
            NotificationCenter.default.post(name: FullGramPluginNotifications.pluginsDidChange, object: nil)
            NotificationCenter.default.post(name: Self.didRestoreNotification, object: nil)
        }
        if Thread.isMainThread {
            notify()
        } else {
            DispatchQueue.main.async(execute: notify)
        }

        return (count, importedPlugins)
    }
}
