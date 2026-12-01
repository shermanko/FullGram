import Foundation
import UIKit
@preconcurrency import Display
import AsyncDisplayKit
@preconcurrency import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import ItemListPeerItem
@preconcurrency import AccountContext
import AnimationCache
import MultiAnimationRenderer
import EntityKeyboard
import EmojiStatusSelectionComponent
import UndoUI

private final class FullGramBadgeDeskPresenterBox: @unchecked Sendable {
    weak var controller: ItemListController?
    var presentNative: ((UIViewController) -> Void)?
    var presentController: ((ViewController) -> Void)?
    var push: ((ViewController) -> Void)?
}

// MARK: - Owner Gate & Profile Row Helpers

func fullGramCanOpenAdmin(context: AccountContext) -> Bool {
    guard FullGramFeatureFlags.isEnabled(.adminPanel) else {
        return false
    }
    guard context.account.peerId.namespace == Namespaces.Peer.CloudUser else {
        return false
    }
    return FullGramAdmin.isOwnerUserId(context.account.peerId.id._internalGetInt64Value())
}

func fullGramSelfSponsorTier(context: AccountContext) -> FullGramSponsorTier {
    guard FullGramFeatureFlags.isEnabled(.adminPanel) else {
        return .none
    }
    guard context.account.peerId.namespace == Namespaces.Peer.CloudUser else {
        return .none
    }
    return FullGramSponsors.shared.tier(forPeerId: context.account.peerId.id._internalGetInt64Value())
}

func fullGramIsSelfSponsor(context: AccountContext) -> Bool {
    return fullGramSelfSponsorTier(context: context) != .none
}

func fullGramIsSelfSponsorPlus(context: AccountContext) -> Bool {
    return fullGramSelfSponsorTier(context: context) == .sponsorPlus
}

private let cachedFullGramBadgeMenuIcon: UIImage? = {
    let size = CGSize(width: 29.0, height: 29.0)
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.image { _ in
        let rect = CGRect(origin: .zero, size: size)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 7.0)
        UIColor(rgb: 0x5E5CE6).setFill()
        path.fill()

        if let symbol = UIImage(systemName: "moon.fill")?.withTintColor(.white, renderingMode: .alwaysOriginal) {
            let iconSize = CGSize(width: 17.0, height: 17.0)
            let iconRect = CGRect(
                x: (size.width - iconSize.width) / 2.0,
                y: (size.height - iconSize.height) / 2.0,
                width: iconSize.width,
                height: iconSize.height
            )
            symbol.draw(in: iconRect)
        }
    }
}()

func fullGramBadgeMenuIcon() -> UIImage? {
    return cachedFullGramBadgeMenuIcon
}

func fullGramBadgeRowStatusLabel(peerId: Int64, username: String?, russian: Bool) -> String {
    guard let (_, role) = FullGramBadges.shared.rawAssignment(forPeerId: peerId, username: username) else {
        return russian ? "Нет" : "None"
    }
    if role.customEmojiId != nil {
        return russian ? "Эмодзи" : "Emoji"
    }
    let short = (role.shortLabel ?? role.label).trimmingCharacters(in: .whitespacesAndNewlines)
    return short.isEmpty ? (russian ? "Выдан" : "Active") : short
}

// MARK: - Badge Desk Controller (matches Telegram native Badge editor)

private struct FullGramBadgeDraft: Equatable {
    var enabled: Bool
    var roleId: String
    var customEmojiId: Int64?
    var emoji: String
    var label: String
    var shortLabel: String
    var color: String
}

private struct FullGramBadgeDeskState: Equatable {
    var original: FullGramBadgeDraft
    var draft: FullGramBadgeDraft
    var saving: Bool
}

private enum FullGramBadgeDeskSection: Int32 {
    case preview
    case sponsor
    case badge
    case nft
    case admin
}

private final class FullGramBadgeDeskArguments {
    let context: AccountContext
    let selectSponsorTier: () -> Void
    let toggleEnabled: (Bool) -> Void
    let pickEmoji: () -> Void
    let resetEmoji: () -> Void
    let pickRole: () -> Void
    let editLabel: () -> Void
    let editShortLabel: () -> Void
    let openNFTCatalog: () -> Void
    let grantNFTById: () -> Void
    let grantEconomyById: () -> Void
    let openWalletFragment: () -> Void
    let revokeNFT: (FullGramGrantedNFT) -> Void
    let editToken: () -> Void

    init(
        context: AccountContext,
        selectSponsorTier: @escaping () -> Void,
        toggleEnabled: @escaping (Bool) -> Void,
        pickEmoji: @escaping () -> Void,
        resetEmoji: @escaping () -> Void,
        pickRole: @escaping () -> Void,
        editLabel: @escaping () -> Void,
        editShortLabel: @escaping () -> Void,
        openNFTCatalog: @escaping () -> Void,
        grantNFTById: @escaping () -> Void,
        grantEconomyById: @escaping () -> Void,
        openWalletFragment: @escaping () -> Void,
        revokeNFT: @escaping (FullGramGrantedNFT) -> Void,
        editToken: @escaping () -> Void
    ) {
        self.context = context
        self.selectSponsorTier = selectSponsorTier
        self.toggleEnabled = toggleEnabled
        self.pickEmoji = pickEmoji
        self.resetEmoji = resetEmoji
        self.pickRole = pickRole
        self.editLabel = editLabel
        self.editShortLabel = editShortLabel
        self.openNFTCatalog = openNFTCatalog
        self.grantNFTById = grantNFTById
        self.grantEconomyById = grantEconomyById
        self.openWalletFragment = openWalletFragment
        self.revokeNFT = revokeNFT
        self.editToken = editToken
    }
}

private enum FullGramBadgeDeskEntry: ItemListNodeEntry {
    case previewHeader(String)
    case previewPeer(EnginePeer, FullGramBadgeDraft, Bool)
    case sponsorHeader(String)
    case sponsorTier(String, String)
    case sponsorFooter(String)
    case badgeHeader(String)
    case badgeSwitch(String, Bool)
    case badgeEmoji(String, String)
    case badgeEmojiReset(String)
    case badgeRole(String, String)
    case badgeLabel(String, String)
    case badgeShortLabel(String, String)
    case badgeFooter(String)
    case nftHeader(String)
    case nftGrantAction(String)
    case nftGrantByIdAction(String)
    case nftGrantEconomyAction(String)
    case walletFragmentLink(String, String)
    case nftGrantedItem(Int32, FullGramGrantedNFT, String, String)
    case nftFooter(String)
    case adminHeader(String)
    case adminToken(String, String)

    var section: ItemListSectionId {
        switch self {
        case .previewHeader, .previewPeer:
            return FullGramBadgeDeskSection.preview.rawValue
        case .sponsorHeader, .sponsorTier, .sponsorFooter:
            return FullGramBadgeDeskSection.sponsor.rawValue
        case .badgeHeader, .badgeSwitch, .badgeEmoji, .badgeEmojiReset, .badgeRole, .badgeLabel, .badgeShortLabel, .badgeFooter:
            return FullGramBadgeDeskSection.badge.rawValue
        case .nftHeader, .nftGrantAction, .nftGrantByIdAction, .nftGrantEconomyAction, .walletFragmentLink, .nftGrantedItem, .nftFooter:
            return FullGramBadgeDeskSection.nft.rawValue
        case .adminHeader, .adminToken:
            return FullGramBadgeDeskSection.admin.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        case .previewHeader: return 0
        case .previewPeer: return 1
        case .sponsorHeader: return 5
        case .sponsorTier: return 6
        case .sponsorFooter: return 7
        case .badgeHeader: return 10
        case .badgeSwitch: return 11
        case .badgeEmoji: return 12
        case .badgeEmojiReset: return 13
        case .badgeRole: return 14
        case .badgeLabel: return 15
        case .badgeShortLabel: return 16
        case .badgeFooter: return 17
        case .nftHeader: return 20
        case .nftGrantAction: return 21
        case .nftGrantByIdAction: return 22
        case .nftGrantEconomyAction: return 23
        case .walletFragmentLink: return 24
        case let .nftGrantedItem(idx, _, _, _): return 10_000 + idx
        case .nftFooter: return 90_000
        case .adminHeader: return 90_001
        case .adminToken: return 90_002
        }
    }

    static func < (lhs: FullGramBadgeDeskEntry, rhs: FullGramBadgeDeskEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let args = arguments as! FullGramBadgeDeskArguments
        switch self {
        case let .previewHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .previewPeer(peer, draft, ru):
            var previewPeer = peer
            if draft.enabled, let emojiId = draft.customEmojiId {
                let status = PeerEmojiStatus(content: .emoji(fileId: emojiId), expirationDate: nil)
                if case let .user(user) = peer {
                    previewPeer = .user(user.withUpdatedEmojiStatus(status))
                } else if case let .channel(channel) = peer {
                    previewPeer = .channel(channel.withUpdatedEmojiStatus(status))
                }
            }
            let subtitle: String
            if !draft.enabled {
                subtitle = ru ? "Без бейджа FullGram" : "No FullGram badge"
            } else if draft.customEmojiId != nil {
                subtitle = "\(draft.label)"
            } else {
                subtitle = "\(draft.emoji) \(draft.shortLabel) • \(draft.label)"
            }
            return ItemListPeerItem(
                presentationData: presentationData,
                systemStyle: .glass,
                dateTimeFormat: presentationData.dateTimeFormat,
                nameDisplayOrder: presentationData.nameDisplayOrder,
                context: .account(args.context),
                peer: previewPeer,
                height: .generic,
                aliasHandling: .standard,
                nameColor: .primary,
                presence: nil,
                text: .text(subtitle, .secondary),
                label: .none,
                editing: ItemListPeerItemEditing(editable: false, editing: false, revealed: false),
                revealOptions: nil,
                switchValue: nil,
                enabled: true,
                selectable: false,
                sectionId: self.section,
                action: nil,
                setPeerIdWithRevealedOptions: { _, _ in },
                removePeer: { _ in }
            )
        case let .badgeHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .sponsorHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .sponsorTier(title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: args.selectSponsorTier)
        case let .sponsorFooter(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .badgeSwitch(title, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: value, sectionId: self.section, style: .blocks, updated: args.toggleEnabled)
        case let .badgeEmoji(title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: args.pickEmoji)
        case let .badgeEmojiReset(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: args.resetEmoji)
        case let .badgeRole(title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: args.pickRole)
        case let .badgeLabel(title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: args.editLabel)
        case let .badgeShortLabel(title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: args.editShortLabel)
        case let .badgeFooter(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .nftHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .nftGrantAction(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.openNFTCatalog)
        case let .nftGrantByIdAction(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.grantNFTById)
        case let .nftGrantEconomyAction(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.grantEconomyById)
        case let .walletFragmentLink(title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: args.openWalletFragment)
        case let .nftGrantedItem(_, item, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: {
                args.revokeNFT(item)
            })
        case let .nftFooter(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .adminHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .adminToken(title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: args.editToken)
        }
    }
}

private func fullGramRoleDisplayName(_ roleId: String, russian: Bool) -> String {
    switch roleId {
    case "creator": return russian ? "Создатель FullGram" : "FullGram Creator"
    case "official": return russian ? "Официальный ресурс" : "Official"
    case "sponsor_plus": return russian ? "Спонсор+" : "Sponsor+"
    case "sponsor": return russian ? "Спонсор" : "Sponsor"
    case "premium": return "FullGram+"
    case "dev": return russian ? "Разработчик" : "Developer"
    default: return russian ? "Свой" : "Custom"
    }
}

func fullGramBadgeDeskController(
    context: AccountContext,
    peer: EnginePeer,
    peerId: Int64,
    username: String?,
    isSponsorSelfMode: Bool = false
) -> ViewController {
    let isAdminUser = fullGramCanOpenAdmin(context: context)
    let cleanTargetId = FullGramCloudCosmetics.normalizedPeerId(peerId)
    let selfCleanId = FullGramCloudCosmetics.normalizedPeerId(context.account.peerId.id._internalGetInt64Value())
    let selfTier = fullGramSelfSponsorTier(context: context)
    let sponsorSelfAllowed = isSponsorSelfMode && !isAdminUser && selfTier != .none && cleanTargetId == selfCleanId
    let sponsorPlusOther = isSponsorSelfMode && !isAdminUser && selfTier == .sponsorPlus && cleanTargetId != selfCleanId
    let useSponsorMode = sponsorSelfAllowed || sponsorPlusOther
    guard isAdminUser || useSponsorMode else {
        return fullGramPluginsController(context: context)
    }
    let existing = FullGramBadges.shared.rawAssignment(forPeerId: peerId, username: username)
    let defaultRoleKey: String = useSponsorMode ? (selfTier == .sponsorPlus ? "sponsor_plus" : "sponsor") : "premium"
    let defaultRole = FullGramBadges.builtInRoles[defaultRoleKey]
        ?? FullGramBadges.builtInRoles["premium"]
        ?? FullGramBadgeRole(label: "FullGram+", shortLabel: "FG+", emoji: "💎", color: "#AF52DE")
    let baseRoleId: String
    if let existingId = existing?.roleId, FullGramBadges.builtInRoles[existingId] != nil {
        baseRoleId = existingId
    } else if existing != nil {
        baseRoleId = "custom"
    } else {
        baseRoleId = defaultRoleKey
    }

    let initialDraft = FullGramBadgeDraft(
        enabled: existing != nil,
        roleId: baseRoleId,
        customEmojiId: existing?.role.customEmojiId.flatMap { Int64($0) },
        emoji: existing?.role.emoji ?? defaultRole.emoji,
        label: existing?.role.label ?? defaultRole.label,
        shortLabel: existing?.role.shortLabel ?? defaultRole.shortLabel ?? "FG+",
        color: existing?.role.color ?? defaultRole.color
    )
    let initialState = FullGramBadgeDeskState(original: initialDraft, draft: initialDraft, saving: false)
    let statePromise = ValuePromise(initialState, ignoreRepeated: true)
    let stateValue = Atomic(value: initialState)
    let updateState: ((inout FullGramBadgeDeskState) -> Void) -> Void = { f in
        statePromise.set(stateValue.modify { current in
            var updated = current
            f(&updated)
            return updated
        })
    }

    let presenter = FullGramBadgeDeskPresenterBox()
    let nftTick = ValuePromise<Int>(0, ignoreRepeated: false)
    let nftCounter = Atomic<Int>(value: 0)

    let promptAdminToken: ((() -> Void)?) -> Void = { onSaved in
        let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
        let alert = UIAlertController(
            title: ru ? "Авторизация администратора" : "Admin authentication",
            message: ru
                ? "Вставьте подписанный токен из команды /auth в боте (fg1.…) или Telegram initData. Хранится только в iOS Keychain, права проверяются сервером."
                : "Paste your signed token from /auth in the admin bot (fg1.…) or Telegram initData. Stored only in iOS Keychain; verified server-side.",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "fg1.… / initData"
            tf.isSecureTextEntry = true
            tf.autocorrectionType = .no
            tf.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: ru ? "Сохранить" : "Save", style: .default, handler: { [weak alert] _ in
            let token = alert?.textFields?.first?.text ?? ""
            FullGramAdmin.shared.setToken(token)
            nftTick.set(nftCounter.modify { $0 + 1 })
            onSaved?()
        }))
        if FullGramAdmin.shared.hasToken {
            alert.addAction(UIAlertAction(title: ru ? "Очистить токен" : "Clear token", style: .destructive, handler: { _ in
                FullGramAdmin.shared.clearToken()
                nftTick.set(nftCounter.modify { $0 + 1 })
            }))
        }
        alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
        presenter.presentNative?(alert)
    }

    let commitSave: () -> Void = {
        let currentState = stateValue.with { $0 }
        guard !currentState.saving else { return }
        let draft = currentState.draft
        let performRequest = {
            updateState { $0.saving = true }
            let handleResult: @Sendable (Result<Void, Error>) -> Void = { result in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        updateState { state in
                            state.saving = false
                            if case .success = result {
                                state.original = draft
                            }
                        }
                        let pData = context.sharedContext.currentPresentationData.with { $0 }
                        let ru = pData.strings.baseLanguageCode.hasPrefix("ru")
                        switch result {
                        case .success:
                            let banner = UndoOverlayController(
                                presentationData: pData,
                                content: .succeed(
                                    text: draft.enabled
                                        ? (ru ? "Бейдж обновлён" : "Badge updated")
                                        : (ru ? "Бейдж снят" : "Badge removed"),
                                    timeout: 4.0,
                                    customUndoText: nil
                                ),
                                elevatedLayout: false,
                                action: { _ in return false }
                            )
                            presenter.presentController?(banner)
                        case let .failure(error):
                            let alert = UIAlertController(
                                title: ru ? "Ошибка сохранения" : "Save failed",
                                message: error.localizedDescription,
                                preferredStyle: .alert
                            )
                            alert.addAction(UIAlertAction(title: "OK", style: .default))
                            presenter.presentNative?(alert)
                        }
                    }
                }
            }
            if useSponsorMode {
                FullGramAdmin.shared.updateSponsorBadge(
                    actorPeerId: selfCleanId,
                    targetPeerId: cleanTargetId,
                    enabled: draft.enabled,
                    roleId: draft.roleId,
                    customEmojiId: draft.customEmojiId,
                    emoji: draft.emoji,
                    label: draft.label,
                    shortLabel: draft.shortLabel,
                    color: draft.color,
                    completion: handleResult
                )
            } else {
                FullGramAdmin.shared.updateBadge(
                    peerId: peerId,
                    username: username,
                    enabled: draft.enabled,
                    roleId: draft.roleId,
                    customEmojiId: draft.customEmojiId,
                    emoji: draft.emoji,
                    label: draft.label,
                    shortLabel: draft.shortLabel,
                    color: draft.color,
                    completion: handleResult
                )
            }
        }

        if useSponsorMode || FullGramAdmin.shared.hasToken {
            performRequest()
        } else {
            promptAdminToken {
                if FullGramAdmin.shared.hasToken {
                    performRequest()
                }
            }
        }
    }

    let nftObserver = NotificationCenter.default.addObserver(
        forName: FullGramGrantedNFTStore.didChangeNotification,
        object: nil,
        queue: .main
    ) { _ in
        nftTick.set(nftCounter.modify { $0 + 1 })
    }
    let sponsorsObserver = NotificationCenter.default.addObserver(
        forName: FullGramSponsors.didChangeNotification,
        object: nil,
        queue: .main
    ) { _ in
        nftTick.set(nftCounter.modify { $0 + 1 })
    }
    FullGramGrantedNFTStore.shared.refreshIfNeeded(maxAge: 10.0)
    FullGramSponsors.shared.refreshIfNeeded(maxAge: 15.0)

    let args = FullGramBadgeDeskArguments(
        context: context,
        selectSponsorTier: {
            let pData = context.sharedContext.currentPresentationData.with { $0 }
            let ru = pData.strings.baseLanguageCode.hasPrefix("ru")
            let applyTier: (FullGramSponsorTier) -> Void = { chosenTier in
                let performSponsorChange = {
                    let enabled = chosenTier != .none
                    FullGramAdmin.shared.setSponsor(peerId: cleanTargetId, username: username, enabled: enabled, tier: chosenTier) { res in
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                nftTick.set(nftCounter.modify { $0 + 1 })
                                let currentPData = context.sharedContext.currentPresentationData.with { $0 }
                                let currentRu = currentPData.strings.baseLanguageCode.hasPrefix("ru")
                                switch res {
                                case .success:
                                    let statusMsg: String
                                    switch chosenTier {
                                    case .none:
                                        statusMsg = currentRu ? "Статус спонсора снят" : "Sponsor status removed"
                                    case .sponsor:
                                        statusMsg = currentRu ? "Пользователь назначен Спонсором FullGram" : "Sponsor status granted"
                                    case .sponsorPlus:
                                        statusMsg = currentRu ? "Пользователь назначен Спонсором+ FullGram" : "Sponsor+ status granted"
                                    }
                                    let banner = UndoOverlayController(
                                        presentationData: currentPData,
                                        content: .succeed(text: statusMsg, timeout: 3.5, customUndoText: nil),
                                        elevatedLayout: false,
                                        action: { _ in return false }
                                    )
                                    presenter.presentController?(banner)
                                case let .failure(err):
                                    let alert = UIAlertController(title: currentRu ? "Ошибка" : "Error", message: err.localizedDescription, preferredStyle: .alert)
                                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                                    presenter.presentNative?(alert)
                                }
                            }
                        }
                    }
                }
                if !FullGramAdmin.shared.hasToken {
                    promptAdminToken {
                        if FullGramAdmin.shared.hasToken {
                            performSponsorChange()
                        }
                    }
                } else {
                    performSponsorChange()
                }
            }

            let sheet = UIAlertController(
                title: ru ? "Роль спонсора FullGram" : "FullGram Sponsor Tier",
                message: ru ? "Выберите уровень прав для пользователя:" : "Select permission tier for this user:",
                preferredStyle: .actionSheet
            )
            sheet.addAction(UIAlertAction(title: ru ? "Нет (обычный пользователь)" : "None", style: .destructive, handler: { _ in
                applyTier(.none)
            }))
            sheet.addAction(UIAlertAction(title: ru ? "💎 Спонсор (свой бейдж и свои NFT)" : "💎 Sponsor (self badge & NFTs)", style: .default, handler: { _ in
                applyTier(.sponsor)
            }))
            sheet.addAction(UIAlertAction(title: ru ? "💠 Спонсор+ (свой бейдж и NFT любым людям)" : "💠 Sponsor+ (self badge & grant NFT to anyone)", style: .default, handler: { _ in
                applyTier(.sponsorPlus)
            }))
            sheet.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(sheet)
        },
        toggleEnabled: { value in
            updateState { $0.draft.enabled = value }
        },
        pickEmoji: {
            guard let controller = presenter.controller else { return }
            let currentId = stateValue.with { $0.draft.customEmojiId }
            var selectedItems = Set<AnyHashable>()
            if let currentId {
                selectedItems.insert(EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: currentId))
            }
            let emojiController = EmojiStatusSelectionController(
                context: context,
                mode: .customStatusSelection(completion: { file, _ in
                    updateState { state in
                        state.draft.customEmojiId = file?.fileId.id
                    }
                }),
                sourceView: controller.view,
                emojiContent: EmojiPagerContentComponent.emojiInputData(
                    context: context,
                    animationCache: context.animationCache,
                    animationRenderer: context.animationRenderer,
                    isStandalone: false,
                    subject: .status,
                    hasTrending: true,
                    topReactionItems: [],
                    areUnicodeEmojiEnabled: false,
                    areCustomEmojiEnabled: true,
                    chatPeerId: context.account.peerId,
                    selectedItems: selectedItems,
                    topStatusTitle: nil,
                    forceHasPremium: true
                ),
                currentSelection: currentId,
                destinationItemView: { [weak controller] in
                    return controller?.view
                }
            )
            emojiController.pushController = { c in
                presenter.push?(c)
            }
            presenter.presentController?(emojiController)
        },
        resetEmoji: {
            updateState { $0.draft.customEmojiId = nil }
        },
        pickRole: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let sheet = UIAlertController(title: ru ? "Выберите роль" : "Select role", message: nil, preferredStyle: .actionSheet)
            let order: [String]
            if useSponsorMode {
                order = selfTier == .sponsorPlus ? ["sponsor_plus", "sponsor", "premium"] : ["sponsor", "premium"]
            } else {
                order = ["sponsor_plus", "sponsor", "premium", "dev", "official", "creator"]
            }
            for key in order {
                if let role = FullGramBadges.builtInRoles[key] {
                    sheet.addAction(UIAlertAction(title: "\(role.emoji) \(fullGramRoleDisplayName(key, russian: ru))", style: .default, handler: { _ in
                        updateState { state in
                            state.draft.roleId = key
                            state.draft.emoji = role.emoji
                            state.draft.label = role.label
                            state.draft.shortLabel = role.shortLabel ?? role.label
                            state.draft.color = role.color
                        }
                    }))
                }
            }
            sheet.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(sheet)
        },
        editLabel: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let currentText = stateValue.with { $0.draft.label }
            let alert = UIAlertController(title: ru ? "Текст бейджа" : "Badge text", message: nil, preferredStyle: .alert)
            alert.addTextField { tf in
                tf.text = currentText
                tf.placeholder = "FullGram+"
            }
            alert.addAction(UIAlertAction(title: ru ? "Сохранить" : "Save", style: .default, handler: { [weak alert] _ in
                let val = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !val.isEmpty else { return }
                if useSponsorMode {
                    let lower = val.lowercased()
                    let forbidden = ["dev", "разраб", "creator", "создател", "official", "официальн", "admin", "админ", "owner", "владел", "moderator", "модер", "staff", "fullgram"]
                    if forbidden.contains(where: { lower.contains($0) }) {
                        let err = UIAlertController(
                            title: ru ? "Недопустимый текст" : "Restricted text",
                            message: ru ? "Спонсор не может устанавливать официальные или разработческие подписи." : "Sponsors cannot use official or developer badge text.",
                            preferredStyle: .alert
                        )
                        err.addAction(UIAlertAction(title: "OK", style: .default))
                        presenter.presentNative?(err)
                        return
                    }
                }
                updateState { $0.draft.label = val }
            }))
            alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(alert)
        },
        editShortLabel: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let currentShort = stateValue.with { $0.draft.shortLabel }
            let alert = UIAlertController(title: ru ? "Короткая метка" : "Short tag", message: ru ? "Показывается, если не выбран кастомный эмодзи." : "Shown when no custom emoji is chosen.", preferredStyle: .alert)
            alert.addTextField { tf in
                tf.text = currentShort
                tf.placeholder = "FG+"
            }
            alert.addAction(UIAlertAction(title: ru ? "Сохранить" : "Save", style: .default, handler: { [weak alert] _ in
                let val = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !val.isEmpty else { return }
                if useSponsorMode {
                    let lower = val.lowercased()
                    let forbidden = ["dev", "разраб", "creator", "создател", "official", "официальн", "admin", "админ", "owner", "владел", "moderator", "модер", "staff", "fullgram"]
                    if forbidden.contains(where: { lower.contains($0) }) {
                        let err = UIAlertController(
                            title: ru ? "Недопустимая метка" : "Restricted tag",
                            message: ru ? "Спонсор не может устанавливать официальные или разработческие метки." : "Sponsors cannot use official or developer tags.",
                            preferredStyle: .alert
                        )
                        err.addAction(UIAlertAction(title: "OK", style: .default))
                        presenter.presentNative?(err)
                        return
                    }
                }
                updateState { $0.draft.shortLabel = val }
            }))
            alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(alert)
        },
        openNFTCatalog: {
            let cleanId = peer.id.id._internalGetInt64Value()
            presenter.push?(fullGramNFTCatalogController(
                context: context,
                targetPeerId: cleanId,
                targetDisplayName: peer.compactDisplayTitle,
                targetEnginePeerId: peer.id,
                isSponsorSelfMode: useSponsorMode
            ))
        },
        grantNFTById: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let alert = UIAlertController(
                title: ru ? "Выдать NFT пользователю" : "Grant NFT to user",
                message: ru ? "Введите Telegram User ID получателя:" : "Enter recipient Telegram User ID:",
                preferredStyle: .alert
            )
            alert.addTextField { tf in
                tf.placeholder = "123456789"
                tf.keyboardType = .numberPad
            }
            alert.addAction(UIAlertAction(title: ru ? "Выбрать NFT →" : "Choose NFT →", style: .default, handler: { [weak alert] _ in
                let raw = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let uid = Int64(raw), uid > 0 else { return }
                presenter.push?(fullGramNFTCatalogController(
                    context: context,
                    targetPeerId: uid,
                    targetDisplayName: "ID \(uid)",
                    targetEnginePeerId: nil,
                    isSponsorSelfMode: useSponsorMode
                ))
            }))
            alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(alert)
        },
        grantEconomyById: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let alert = UIAlertController(
                title: ru ? "Выдать Gram / ★ / @ / +888" : "Grant Gram / ★ / @ / +888",
                message: ru ? "Введите Telegram User ID получателя (или оставьте свой ID):" : "Enter recipient Telegram User ID (or keep your own ID):",
                preferredStyle: .alert
            )
            let myId = context.account.peerId.id._internalGetInt64Value()
            alert.addTextField { tf in
                tf.text = String(myId)
                tf.placeholder = String(myId)
                tf.keyboardType = .numberPad
            }
            alert.addAction(UIAlertAction(title: ru ? "Далее →" : "Next →", style: .default, handler: { [weak alert] _ in
                let raw = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let uid = Int64(raw), uid > 0 else { return }
                fullGramPresentGrantEconomyMenu(context: context, targetPeerId: uid, targetDisplayName: "ID \(uid)", presentNative: presenter.presentNative)
            }))
            alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(alert)
        },
        openWalletFragment: {
            presenter.push?(fullGramEconomyHubController(context: context))
        },
        revokeNFT: { item in
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let alert = UIAlertController(
                title: "\(item.title) #\(item.number)",
                message: ru
                    ? "Модель: \(item.modelName)\nФон: \(item.backdropName)\nУзор: \(item.patternName)\n\nУдалить этот NFT из профиля?"
                    : "Model: \(item.modelName)\nBackdrop: \(item.backdropName)\nPattern: \(item.patternName)\n\nRemove this NFT from profile?",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: ru ? "Удалить NFT" : "Remove NFT", style: .destructive, handler: { _ in
                let cleanId = peer.id.id._internalGetInt64Value()
                if item.id.hasPrefix("eco_") {
                    FullGramGrantedNFTStore.shared.removeLocal(peerId: cleanId, entryId: item.id)
                    return
                }
                let finishRevoke: @Sendable (Result<Void, Error>) -> Void = { res in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            switch res {
                            case .success:
                                FullGramGrantedNFTStore.shared.removeLocal(peerId: cleanId, entryId: item.id)
                                FullGramGrantedNFTStore.shared.refreshNow { _ in }
                            case let .failure(err):
                                let errAlert = UIAlertController(title: ru ? "Ошибка" : "Error", message: err.localizedDescription, preferredStyle: .alert)
                                errAlert.addAction(UIAlertAction(title: "OK", style: .default))
                                presenter.presentNative?(errAlert)
                            }
                        }
                    }
                }
                if useSponsorMode {
                    FullGramAdmin.shared.revokeSponsorNFT(actorPeerId: selfCleanId, targetPeerId: cleanId, entryId: item.id, completion: finishRevoke)
                } else {
                    FullGramAdmin.shared.revokeNFT(peerId: cleanId, entryId: item.id, completion: finishRevoke)
                }
            }))
            alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(alert)
        },
        editToken: {
            promptAdminToken(nil)
        }
    )

    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, statePromise.get(), nftTick.get())
    |> map { presentationData, state, _ -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let ru = presentationData.strings.baseLanguageCode.hasPrefix("ru")
        let changed = state.draft != state.original
        let rightButton: ItemListNavigationButton?
        if state.saving {
            rightButton = ItemListNavigationButton(content: .none, style: .activity, enabled: false, action: {})
        } else {
            rightButton = ItemListNavigationButton(content: .text(presentationData.strings.Common_Done), style: .bold, enabled: changed, action: commitSave)
        }

        var entries: [FullGramBadgeDeskEntry] = []
        entries.append(.previewHeader(ru ? "ПРЕДПРОСМОТР" : "PREVIEW"))
        entries.append(.previewPeer(peer, state.draft, ru))

        if isAdminUser, case .user = peer {
            let currentTier = FullGramSponsors.shared.tier(forPeerId: cleanTargetId)
            let tierLabel: String
            switch currentTier {
            case .none: tierLabel = ru ? "Нет" : "None"
            case .sponsor: tierLabel = ru ? "Спонсор" : "Sponsor"
            case .sponsorPlus: tierLabel = ru ? "Спонсор+" : "Sponsor+"
            }
            entries.append(.sponsorHeader(ru ? "СПОНСОР FULLGRAM" : "FULLGRAM SPONSOR"))
            entries.append(.sponsorTier(ru ? "Статус спонсора" : "Sponsor tier", tierLabel))
            entries.append(.sponsorFooter(ru ? "«Спонсор» редактирует свой бейдж и свои NFT. «Спонсор+» дополнительно может выдавать и снимать NFT в профилях любых пользователей без токена владельца." : "'Sponsor' manages their own badge and NFTs. 'Sponsor+' can also grant/remove NFTs on other users' profiles without an owner token."))
        }

        entries.append(.badgeHeader(ru ? "БЕЙДЖ FULLGRAM" : "FULLGRAM BADGE"))
        entries.append(.badgeSwitch(ru ? "Бейдж" : "Badge", state.draft.enabled))

        if state.draft.enabled {
            let emojiStatus = state.draft.customEmojiId != nil ? (ru ? "Выбран" : "Chosen") : (ru ? "По умолчанию" : "Default")
            entries.append(.badgeEmoji(ru ? "Эмодзи" : "Emoji", emojiStatus))
            if state.draft.customEmojiId != nil {
                entries.append(.badgeEmojiReset(ru ? "Сбросить эмодзи" : "Reset emoji"))
            }
            entries.append(.badgeRole(ru ? "Роль" : "Role", fullGramRoleDisplayName(state.draft.roleId, russian: ru)))
            entries.append(.badgeLabel(ru ? "Текст бейджа" : "Badge text", state.draft.label))
            entries.append(.badgeShortLabel(ru ? "Короткая метка" : "Short tag", state.draft.shortLabel))
            entries.append(.badgeFooter(ru ? "Без эмодзи: стандартный значок роли" : "No emoji: the developer mark"))
        }

        let grantedNfts = FullGramGrantedNFTStore.shared.gifts(forPeerId: peerId)
        entries.append(.nftHeader(ru ? "NFT-ПОДАРКИ В ПРОФИЛЬ" : "PROFILE NFT GIFTS"))
        entries.append(.nftGrantAction(ru ? "Выдать NFT (выбор модели, фона, узора и #)…" : "Grant NFT (model, backdrop, pattern & #)…"))
        if sponsorSelfAllowed && selfTier == .sponsorPlus {
            entries.append(.nftGrantByIdAction(ru ? "Выдать NFT другому пользователю по ID…" : "Grant NFT to another user by ID…"))
        }
        if useSponsorMode && selfTier == .sponsorPlus {
            entries.append(.nftGrantEconomyAction(ru ? "Выдать Gram / ★ / @username / +888…" : "Grant Gram / ★ / @username / +888…"))
        }
        if cleanTargetId == selfCleanId || !useSponsorMode {
            let ecoStatus = "\(FullGramEconomy.shared.starsBalance) ★"
            entries.append(.walletFragmentLink(ru ? "Кошелёк и Fragment" : "Wallet & Fragment", ecoStatus))
        }
        for (idx, nft) in grantedNfts.enumerated() {
            let detail = nft.modelName.isEmpty ? "#\(nft.number)" : nft.modelName
            let decoratedTitle = FullGramGrantedNFT.decoratedTitle(nft.title)
            entries.append(.nftGrantedItem(Int32(idx), nft, "\(decoratedTitle) #\(nft.number)", detail))
        }
        entries.append(.nftFooter(ru ? "Выданные NFT отображаются у всех пользователей FullGram прямо в профиле (существующие NFT Telegram сохраняются)." : "Granted NFTs are visible to all FullGram users directly on the profile without affecting Telegram NFTs."))

        if !useSponsorMode {
            entries.append(.adminHeader(ru ? "СЕРВЕР FULLGRAM" : "FULLGRAM SERVER"))
            entries.append(.adminToken(ru ? "Токен администратора" : "Admin token", FullGramAdmin.shared.hasToken ? (ru ? "Сохранён" : "Saved") : (ru ? "Не задан" : "Not set")))
        }

        let titleText: String = ru ? "Панель" : "Panel"

        let data = ItemListPresentationData(presentationData)
        let controllerState = ItemListControllerState(
            presentationData: data,
            title: .text(titleText),
            leftNavigationButton: nil,
            rightNavigationButton: rightButton,
            backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back),
            animateChanges: false
        )
        let listState = ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, args))
    }
    |> afterDisposed {
        NotificationCenter.default.removeObserver(nftObserver)
        NotificationCenter.default.removeObserver(sponsorsObserver)
    }

    let controller = ItemListController(context: context, state: signal)
    presenter.controller = controller
    presenter.presentNative = { [weak controller] vc in
        if let pop = vc.popoverPresentationController, let view = controller?.view {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1.0, height: 1.0)
        }
        controller?.present(vc, animated: true)
    }
    presenter.presentController = { [weak controller] c in controller?.present(c, in: .window(.root)) }
    presenter.push = { [weak controller] c in controller?.push(c) }
    return controller
}

// MARK: - FullGram Owner Admin Panel (Settings -> FullGram -> Admin Panel)

private final class FullGramAdminPanelArguments {
    let configureToken: () -> Void
    let verifyServerAuth: () -> Void
    let grantBadgeById: () -> Void
    let manageSponsorById: () -> Void
    let grantNFTById: () -> Void
    let grantEconomyById: () -> Void
    let openWalletFragment: () -> Void
    let publishLocalPlugin: () -> Void
    let removeMarketPlugin: () -> Void
    let activateBotWebhook: () -> Void

    init(
        configureToken: @escaping () -> Void,
        verifyServerAuth: @escaping () -> Void,
        grantBadgeById: @escaping () -> Void,
        manageSponsorById: @escaping () -> Void,
        grantNFTById: @escaping () -> Void,
        grantEconomyById: @escaping () -> Void,
        openWalletFragment: @escaping () -> Void,
        publishLocalPlugin: @escaping () -> Void,
        removeMarketPlugin: @escaping () -> Void,
        activateBotWebhook: @escaping () -> Void
    ) {
        self.configureToken = configureToken
        self.verifyServerAuth = verifyServerAuth
        self.grantBadgeById = grantBadgeById
        self.manageSponsorById = manageSponsorById
        self.grantNFTById = grantNFTById
        self.grantEconomyById = grantEconomyById
        self.openWalletFragment = openWalletFragment
        self.publishLocalPlugin = publishLocalPlugin
        self.removeMarketPlugin = removeMarketPlugin
        self.activateBotWebhook = activateBotWebhook
    }
}

private enum FullGramAdminPanelSection: Int32 {
    case auth
    case actions
}

private enum FullGramAdminPanelEntry: ItemListNodeEntry {
    case authHeader(String)
    case ownerIdRow(String, String)
    case tokenRow(String, String)
    case verifyAuthRow(String)
    case authFooter(String)
    case actionsHeader(String)
    case grantBadge(String)
    case manageSponsor(String)
    case grantNFT(String)
    case grantEconomy(String)
    case walletFragment(String, String)
    case publishPlugin(String)
    case deletePlugin(String)
    case activateBot(String)
    case actionsFooter(String)

    var section: ItemListSectionId {
        switch self {
        case .authHeader, .ownerIdRow, .tokenRow, .verifyAuthRow, .authFooter:
            return FullGramAdminPanelSection.auth.rawValue
        case .actionsHeader, .grantBadge, .manageSponsor, .grantNFT, .grantEconomy, .walletFragment, .publishPlugin, .deletePlugin, .activateBot, .actionsFooter:
            return FullGramAdminPanelSection.actions.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        case .authHeader: return 0
        case .ownerIdRow: return 1
        case .tokenRow: return 2
        case .verifyAuthRow: return 3
        case .authFooter: return 4
        case .actionsHeader: return 10
        case .grantBadge: return 11
        case .manageSponsor: return 12
        case .grantNFT: return 13
        case .grantEconomy: return 14
        case .walletFragment: return 15
        case .publishPlugin: return 16
        case .deletePlugin: return 17
        case .activateBot: return 18
        case .actionsFooter: return 19
        }
    }

    static func < (lhs: FullGramAdminPanelEntry, rhs: FullGramAdminPanelEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let args = arguments as! FullGramAdminPanelArguments
        switch self {
        case let .authHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .ownerIdRow(title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: {})
        case let .tokenRow(title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: args.configureToken)
        case let .verifyAuthRow(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.verifyServerAuth)
        case let .authFooter(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .actionsHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .grantBadge(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.grantBadgeById)
        case let .manageSponsor(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.manageSponsorById)
        case let .grantNFT(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.grantNFTById)
        case let .grantEconomy(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.grantEconomyById)
        case let .walletFragment(title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: args.openWalletFragment)
        case let .publishPlugin(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.publishLocalPlugin)
        case let .deletePlugin(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: args.removeMarketPlugin)
        case let .activateBot(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.activateBotWebhook)
        case let .actionsFooter(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

func fullGramAdminController(context: AccountContext) -> ViewController {
    guard fullGramCanOpenAdmin(context: context) else {
        return fullGramPluginsController(context: context)
    }

    let presenter = FullGramBadgeDeskPresenterBox()
    let refresh = ValuePromise<Int>(0, ignoreRepeated: false)
    let tick = Atomic<Int>(value: 0)
    let bump: @Sendable () -> Void = {
        refresh.set(tick.modify { $0 + 1 })
    }

    let showAlert: @Sendable (String, String) -> Void = { title, message in
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                presenter.presentNative?(alert)
            }
        }
    }

    let args = FullGramAdminPanelArguments(
        configureToken: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let alert = UIAlertController(
                title: ru ? "Авторизация администратора" : "Admin authentication",
                message: ru
                    ? "Вставьте подписанный токен из /auth в боте (fg1.…) или Telegram initData. Хранится только в iOS Keychain."
                    : "Paste your signed token from /auth in the bot (fg1.…) or Telegram initData. Stored in iOS Keychain only.",
                preferredStyle: .alert
            )
            alert.addTextField { tf in
                tf.placeholder = "fg1.… / initData"
                tf.isSecureTextEntry = true
                tf.autocorrectionType = .no
                tf.autocapitalizationType = .none
            }
            alert.addAction(UIAlertAction(title: ru ? "Сохранить" : "Save", style: .default, handler: { [weak alert] _ in
                let raw = alert?.textFields?.first?.text ?? ""
                FullGramAdmin.shared.setToken(raw)
                bump()
                if raw.contains("hash=") && raw.contains("user=") {
                    FullGramAdmin.shared.exchangeTelegramInitData(raw) { _ in bump() }
                } else if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    FullGramAdmin.shared.verifySession { _ in bump() }
                }
            }))
            if FullGramAdmin.shared.hasToken {
                alert.addAction(UIAlertAction(title: ru ? "Удалить" : "Clear", style: .destructive, handler: { _ in
                    FullGramAdmin.shared.clearToken()
                    bump()
                }))
            }
            alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(alert)
        },
        verifyServerAuth: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            FullGramAdmin.shared.verifySession { res in
                bump()
                switch res {
                case let .success(info):
                    if info.isAdmin, let uid = info.userId {
                        showAlert(ru ? "Подтверждено сервером" : "Server verified", "Admin ID: \(uid) (\(info.method))")
                    } else {
                        showAlert(ru ? "Нет прав администратора" : "Not authorized", ru ? "Сервер не подтвердил права администратора. Получите новый токен командой /auth в боте." : "Server did not confirm admin rights. Request a fresh token with /auth in the bot.")
                    }
                case let .failure(err):
                    showAlert(ru ? "Ошибка проверки" : "Verification error", err.localizedDescription)
                }
            }
        },
        grantBadgeById: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let alert = UIAlertController(
                title: ru ? "Выдать / снять бейдж" : "Grant / remove badge",
                message: ru ? "Укажите Telegram ID или @username и роль (creator, official, sponsor_plus, sponsor, premium, dev или off)." : "Enter Telegram ID or @username and role (creator, official, sponsor_plus, sponsor, premium, dev, or off).",
                preferredStyle: .alert
            )
            alert.addTextField { tf in
                tf.placeholder = "ID / @username"
                tf.autocorrectionType = .no
                tf.autocapitalizationType = .none
            }
            alert.addTextField { tf in
                tf.text = "premium"
                tf.placeholder = "sponsor_plus / sponsor / premium / dev / official / creator / off"
                tf.autocorrectionType = .no
                tf.autocapitalizationType = .none
            }
            alert.addAction(UIAlertAction(title: ru ? "Применить" : "Apply", style: .default, handler: { [weak alert] _ in
                let target = (alert?.textFields?[0].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let role = (alert?.textFields?[1].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !target.isEmpty, !role.isEmpty else { return }
                let numericId = Int64(target)
                let enabled = role != "off" && role != "none" && role != "remove"
                FullGramAdmin.shared.updateBadge(
                    peerId: numericId,
                    username: numericId == nil ? target : nil,
                    enabled: enabled,
                    roleId: enabled ? role : nil,
                    customEmojiId: nil,
                    emoji: nil,
                    label: nil,
                    shortLabel: nil,
                    color: nil
                ) { res in
                    switch res {
                    case .success:
                        showAlert(ru ? "Готово" : "Done", enabled ? (ru ? "Бейдж выдан." : "Badge granted.") : (ru ? "Бейдж снят." : "Badge removed."))
                    case let .failure(err):
                        showAlert(ru ? "Ошибка" : "Error", err.localizedDescription)
                    }
                }
            }))
            alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(alert)
        },
        manageSponsorById: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let alert = UIAlertController(
                title: ru ? "Управление спонсором" : "Sponsor management",
                message: ru
                    ? "«Спонсор» меняет свой бейдж и свои NFT. «Спонсор+» также может выдавать NFT другим пользователям. Введите Telegram ID или @username:"
                    : "'Sponsor' customizes their own badge & NFTs. 'Sponsor+' can also grant NFTs to other users. Enter Telegram ID or @username:",
                preferredStyle: .alert
            )
            alert.addTextField { tf in
                tf.placeholder = "ID / @username"
                tf.autocorrectionType = .no
                tf.autocapitalizationType = .none
            }
            let performSponsorAction: (Bool, FullGramSponsorTier) -> Void = { [weak alert] enabled, tier in
                let target = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !target.isEmpty else { return }
                let numericId = Int64(target)
                FullGramAdmin.shared.setSponsor(
                    peerId: numericId,
                    username: numericId == nil ? target : nil,
                    enabled: enabled,
                    tier: tier
                ) { res in
                    switch res {
                    case let .success(resolvedId):
                        let msg: String
                        if !enabled {
                            msg = ru ? "Статус спонсора снят с \(resolvedId)." : "Sponsor removed from \(resolvedId)."
                        } else if tier == .sponsorPlus {
                            msg = ru ? "Пользователь \(resolvedId) назначен Спонсором+." : "User \(resolvedId) assigned as Sponsor+."
                        } else {
                            msg = ru ? "Пользователь \(resolvedId) назначен Спонсором." : "User \(resolvedId) assigned as Sponsor."
                        }
                        showAlert(ru ? "Готово" : "Done", msg)
                    case let .failure(err):
                        showAlert(ru ? "Ошибка" : "Error", err.localizedDescription)
                    }
                }
            }
            alert.addAction(UIAlertAction(title: ru ? "Назначить Спонсором" : "Assign Sponsor", style: .default, handler: { _ in
                performSponsorAction(true, .sponsor)
            }))
            alert.addAction(UIAlertAction(title: ru ? "Назначить Спонсором+" : "Assign Sponsor+", style: .default, handler: { _ in
                performSponsorAction(true, .sponsorPlus)
            }))
            alert.addAction(UIAlertAction(title: ru ? "Снять спонсора" : "Remove Sponsor", style: .destructive, handler: { _ in
                performSponsorAction(false, .none)
            }))
            alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(alert)
        },
        grantNFTById: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let alert = UIAlertController(
                title: ru ? "Выдать NFT с превью" : "Grant NFT with preview",
                message: ru ? "Введите Telegram User ID получателя (или оставьте свой ID):" : "Enter recipient Telegram User ID (or keep your own ID):",
                preferredStyle: .alert
            )
            let myId = context.account.peerId.id._internalGetInt64Value()
            alert.addTextField { tf in
                tf.text = String(myId)
                tf.placeholder = String(myId)
                tf.keyboardType = .numberPad
            }
            alert.addAction(UIAlertAction(title: ru ? "Выбрать NFT →" : "Choose NFT →", style: .default, handler: { [weak alert] _ in
                let raw = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let uid = Int64(raw), uid > 0 else { return }
                presenter.push?(fullGramNFTCatalogController(context: context, targetPeerId: uid, targetDisplayName: "ID \(uid)"))
            }))
            alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(alert)
        },
        grantEconomyById: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let alert = UIAlertController(
                title: ru ? "Выдать Gram / ★ / @ / +888" : "Grant Gram / ★ / @ / +888",
                message: ru ? "Введите Telegram User ID получателя (или оставьте свой ID):" : "Enter recipient Telegram User ID (or keep your own ID):",
                preferredStyle: .alert
            )
            let myId = context.account.peerId.id._internalGetInt64Value()
            alert.addTextField { tf in
                tf.text = String(myId)
                tf.placeholder = String(myId)
                tf.keyboardType = .numberPad
            }
            alert.addAction(UIAlertAction(title: ru ? "Далее →" : "Next →", style: .default, handler: { [weak alert] _ in
                let raw = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard let uid = Int64(raw), uid > 0 else { return }
                fullGramPresentGrantEconomyMenu(context: context, targetPeerId: uid, targetDisplayName: "ID \(uid)", presentNative: presenter.presentNative)
            }))
            alert.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(alert)
        },
        openWalletFragment: {
            presenter.push?(fullGramEconomyHubController(context: context))
        },
        publishLocalPlugin: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            let plugins = FullGramPluginManager.shared.allPlugins()
            let sheet = UIAlertController(
                title: ru ? "Опубликовать плагин в маркет" : "Publish plugin to market",
                message: ru ? "Выберите локальный плагин для публикации на сервер:" : "Choose a local plugin to publish:",
                preferredStyle: .actionSheet
            )
            for item in plugins {
                sheet.addAction(UIAlertAction(title: "\(item.name) [\(item.language.displayName)]", style: .default, handler: { _ in
                    FullGramAdmin.shared.publishPlugin(
                        id: item.id,
                        name: item.name,
                        language: item.language,
                        version: item.version,
                        author: item.author.isEmpty ? "shermanko" : item.author,
                        description: item.description,
                        code: item.code
                    ) { res in
                        switch res {
                        case let .success(published):
                            showAlert(ru ? "Опубликовано" : "Published", "\(published.name) (\(published.id))")
                        case let .failure(err):
                            showAlert(ru ? "Ошибка" : "Error", err.localizedDescription)
                        }
                    }
                }))
            }
            sheet.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
            presenter.presentNative?(sheet)
        },
        removeMarketPlugin: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            FullGramPluginManager.shared.fetchRemoteCatalog { res in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        switch res {
                        case let .failure(err):
                            showAlert(ru ? "Ошибка" : "Error", err.localizedDescription)
                        case let .success(catalog):
                            guard !catalog.plugins.isEmpty else {
                                showAlert(ru ? "Маркет пуст" : "Market is empty", ru ? "В маркете сейчас нет плагинов." : "No plugins in market.")
                                return
                            }
                            let sheet = UIAlertController(title: ru ? "Удалить из маркета" : "Delete from market", message: nil, preferredStyle: .actionSheet)
                            for item in catalog.plugins {
                                sheet.addAction(UIAlertAction(title: "\(item.name) (\(item.id))", style: .destructive, handler: { _ in
                                    FullGramAdmin.shared.deleteMarketPlugin(id: item.id) { delRes in
                                        switch delRes {
                                        case .success:
                                            showAlert(ru ? "Удалено" : "Deleted", item.name)
                                        case let .failure(err):
                                            showAlert(ru ? "Ошибка" : "Error", err.localizedDescription)
                                        }
                                    }
                                }))
                            }
                            sheet.addAction(UIAlertAction(title: ru ? "Отмена" : "Cancel", style: .cancel))
                            presenter.presentNative?(sheet)
                        }
                    }
                }
            }
        },
        activateBotWebhook: {
            let ru = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode.hasPrefix("ru")
            FullGramAdmin.shared.setupTelegramWebhook { res in
                switch res {
                case let .success(url):
                    showAlert(ru ? "Бот активирован" : "Bot webhook active", url)
                case let .failure(err):
                    showAlert(ru ? "Ошибка" : "Error", err.localizedDescription)
                }
            }
        }
    )

    let signal = combineLatest(queue: .mainQueue(), context.sharedContext.presentationData, refresh.get())
    |> map { presentationData, _ -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let ru = presentationData.strings.baseLanguageCode.hasPrefix("ru")
        let serverStatus: String
        if let verifiedId = FullGramAdmin.shared.serverVerifiedAdminUserId {
            serverStatus = ru ? "Подтверждён (\(verifiedId))" : "Verified (\(verifiedId))"
        } else if FullGramAdmin.shared.hasToken {
            serverStatus = ru ? "Сохранён (не проверен)" : "Saved (unverified)"
        } else {
            serverStatus = ru ? "Не задан" : "Not set"
        }
        let entries: [FullGramAdminPanelEntry] = [
            .authHeader(ru ? "ДОСТУП ВЛАДЕЛЬЦА (ПРОВЕРКА НА СЕРВЕРЕ)" : "OWNER ACCESS (SERVER-VERIFIED)"),
            .ownerIdRow(ru ? "Аккаунт Telegram" : "Telegram account", String(context.account.peerId.id._internalGetInt64Value())),
            .tokenRow(ru ? "Подписанный токен / initData" : "Signed token / initData", serverStatus),
            .verifyAuthRow(ru ? "Проверить права на сервере" : "Verify admin rights on server"),
            .authFooter(ru ? "Проверка прав администратора выполняется исключительно на сервере Cloudflare Worker по криптографической подписи Telegram (/auth в боте или initData)." : "Admin rights are enforced strictly on Cloudflare Worker using Telegram-signed credentials (/auth in bot or initData)."),
            .actionsHeader(ru ? "УПРАВЛЕНИЕ БЕЙДЖАМИ, NFT И МАРКЕТОМ" : "BADGES, NFTS & PLUGIN MARKET"),
            .grantBadge(ru ? "Выдать или снять бейдж по ID / @username" : "Grant or remove badge by ID / @username"),
            .manageSponsor(ru ? "Назначить / снять спонсора по ID / @username" : "Assign / remove sponsor by ID / @username"),
            .grantNFT(ru ? "Выдать NFT в профиль (модель, фон, узор, #)" : "Grant NFT to profile (model, backdrop, pattern, #)"),
            .grantEconomy(ru ? "Выдать Gram / Звёзды / @username / +888 по ID" : "Grant Gram / Stars / @username / +888 by ID"),
            .walletFragment(ru ? "Кошелёк и Fragment" : "Wallet & Fragment", "\(FullGramEconomy.shared.starsBalance) ★"),
            .publishPlugin(ru ? "Опубликовать локальный плагин в маркет" : "Publish local plugin to market"),
            .deletePlugin(ru ? "Удалить плагин из маркета" : "Delete plugin from market"),
            .activateBot(ru ? "Проверить / обновить Telegram-бота" : "Verify / refresh Telegram bot webhook"),
            .actionsFooter(ru ? "Вы также можете открыть любой профиль → «Бейдж» → «Выдать NFT» для выбора коллекции (например Plush Pepe), модели, фона, узора и номера с живым превью." : "You can also open any profile → Badge → Grant NFT to pick a collection, model, backdrop, pattern and number with live preview.")
        ]

        let data = ItemListPresentationData(presentationData)
        let state = ItemListControllerState(
            presentationData: data,
            title: .text(ru ? "Админ-панель FullGram" : "FullGram Admin"),
            leftNavigationButton: nil,
            rightNavigationButton: nil,
            backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back)
        )
        let listState = ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false)
        return (state, (listState, args))
    }

    let controller = ItemListController(context: context, state: signal)
    presenter.presentNative = { [weak controller] vc in
        if let pop = vc.popoverPresentationController, let view = controller?.view {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1.0, height: 1.0)
        }
        controller?.present(vc, animated: true)
    }
    presenter.push = { [weak controller] c in controller?.push(c) }
    return controller
}
