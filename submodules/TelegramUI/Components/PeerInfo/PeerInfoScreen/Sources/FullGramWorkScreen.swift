import Foundation
import UIKit
import UniformTypeIdentifiers
import Display
import AsyncDisplayKit
@preconcurrency import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
@preconcurrency import AccountContext
import UndoUI

// MARK: - Для работы (Подтверждение важных чатов, Архивы ZIP/RAR, Документы, Переименование)

private enum FullGramWorkToggleOption: Int32 {
    case confirmEnabled = 1
    case confirmAllChats = 2
    case kindText = 3
    case kindVoice = 4
    case kindVideoNote = 5
    case kindVideo = 6
    case kindFile = 7
    case archivePreview = 8
    case docViewer = 9
    case renameFile = 10
}

private final class FullGramWorkArguments {
    let toggle: (FullGramWorkToggleOption, Bool) -> Void
    let addChat: () -> Void
    let removeChat: (Int64) -> Void
    let clearChats: () -> Void
    let openBookmarks: () -> Void
    let openLocalFile: () -> Void

    init(
        toggle: @escaping (FullGramWorkToggleOption, Bool) -> Void,
        addChat: @escaping () -> Void,
        removeChat: @escaping (Int64) -> Void,
        clearChats: @escaping () -> Void,
        openBookmarks: @escaping () -> Void,
        openLocalFile: @escaping () -> Void
    ) {
        self.toggle = toggle
        self.addChat = addChat
        self.removeChat = removeChat
        self.clearChats = clearChats
        self.openBookmarks = openBookmarks
        self.openLocalFile = openLocalFile
    }
}

private enum FullGramWorkEntry: ItemListNodeEntry {
    case confirmHeader(String)
    case toggle(FullGramWorkToggleOption, String, Bool)
    case addChat(String)
    case chatPeer(Int32, Int64, String, String)
    case clearChats(String)
    case confirmInfo(String)

    case kindsHeader(String)
    case kindToggle(FullGramWorkToggleOption, String, Bool)
    case kindsInfo(String)

    case filesHeader(String)
    case fileToggle(FullGramWorkToggleOption, String, Bool)
    case openLocalFile(String)
    case filesInfo(String)
    case bookmarks(String)

    var section: ItemListSectionId {
        switch self {
        case .confirmHeader, .toggle, .addChat, .chatPeer, .clearChats, .confirmInfo:
            return 0
        case .kindsHeader, .kindToggle, .kindsInfo:
            return 1
        case .filesHeader, .fileToggle, .openLocalFile, .filesInfo, .bookmarks:
            return 2
        }
    }

    var stableId: Int32 {
        switch self {
        case .confirmHeader: return 0
        case let .toggle(opt, _, _): return opt.rawValue
        case .addChat: return 20
        case let .chatPeer(idx, _, _, _): return 100 + idx
        case .clearChats: return 400
        case .confirmInfo: return 401
        case .kindsHeader: return 500
        case let .kindToggle(opt, _, _): return 500 + opt.rawValue
        case .kindsInfo: return 550
        case .filesHeader: return 600
        case let .fileToggle(opt, _, _): return 600 + opt.rawValue
        case .openLocalFile: return 650
        case .filesInfo: return 651
        case .bookmarks: return 652
        }
    }

    static func < (lhs: FullGramWorkEntry, rhs: FullGramWorkEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let args = arguments as! FullGramWorkArguments
        switch self {
        case let .confirmHeader(text), let .kindsHeader(text), let .filesHeader(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .toggle(opt, title, value), let .kindToggle(opt, title, value), let .fileToggle(opt, title, value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: value, sectionId: self.section, style: .blocks, updated: { args.toggle(opt, $0) })
        case let .addChat(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.addChat)
        case let .chatPeer(_, peerId, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: { args.removeChat(peerId) })
        case let .clearChats(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: args.clearChats)
        case let .bookmarks(title):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: "", sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: args.openBookmarks)
        case let .openLocalFile(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: args.openLocalFile)
        case let .confirmInfo(text), let .kindsInfo(text), let .filesInfo(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

private final class FullGramWorkFilePickerDelegate: NSObject, UIDocumentPickerDelegate {
    let onPick: (URL) -> Void
    init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        activeWorkFilePickerDelegate = nil
        if let first = urls.first {
            self.onPick(first)
        }
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        activeWorkFilePickerDelegate = nil
    }
}

private nonisolated(unsafe) var activeWorkFilePickerDelegate: FullGramWorkFilePickerDelegate?

public func fullGramWorkController(context: AccountContext) -> ViewController {
    var pushImpl: ((ViewController) -> Void)?
    var presentNativeImpl: ((UIViewController) -> Void)?

    let changed = ValuePromise<Int>(0, ignoreRepeated: false)
    let version = Atomic<Int>(value: 0)
    let observer = NotificationCenter.default.addObserver(forName: FullGramExtras.didChangeNotification, object: nil, queue: .main) { _ in
        changed.set(version.modify { $0 + 1 })
    }

    let args = FullGramWorkArguments(
        toggle: { opt, value in
            let e = FullGramExtras.shared
            switch opt {
            case .confirmEnabled: e.confirmSendBeforePosting = value
            case .confirmAllChats: e.confirmSendForAllChats = value
            case .kindText: e.confirmSendText = value
            case .kindVoice: e.confirmSendVoice = value
            case .kindVideoNote: e.confirmSendVideoNotes = value
            case .kindVideo: e.confirmSendVideo = value
            case .kindFile: e.confirmSendFiles = value
            case .archivePreview: e.archivePreviewWithoutDownload = value
            case .docViewer: e.builtInDocumentViewer = value
            case .renameFile: e.renameFileBeforeSend = value
            }
        },
        addChat: {
            let selector = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
                context: context,
                filter: [.onlyWriteable, .excludeDisabled],
                hasChatListSelector: true,
                hasContactSelector: true,
                hasGlobalSearch: true,
                title: "Важный чат для подтверждения"
            ))
            selector.peerSelected = { [weak selector] peer, _ in
                FullGramExtras.shared.addConfirmSendChat(peer.id.toInt64())
                selector?.dismiss()
            }
            pushImpl?(selector)
        },
        removeChat: { peerId in
            FullGramExtras.shared.removeConfirmSendChat(peerId)
        },
        clearChats: {
            FullGramExtras.shared.clearConfirmSendChats()
        },
        openBookmarks: { pushImpl?(fullGramBookmarksController(context: context)) },
        openLocalFile: {
            var types: [UTType] = [.pdf, .zip, .data, .item]
            if let rar = UTType(filenameExtension: "rar") { types.append(rar) }
            if let docx = UTType(filenameExtension: "docx") { types.append(docx) }
            if let xlsx = UTType(filenameExtension: "xlsx") { types.append(xlsx) }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            let delegate = FullGramWorkFilePickerDelegate { url in
                activeWorkFilePickerDelegate = nil
                let fileName = url.lastPathComponent
                if FullGramArchivePreviewController.isSupportedArchive(fileName: fileName, mimeType: "") {
                    pushImpl?(FullGramArchivePreviewController(fileURL: url, fileName: fileName))
                } else {
                    pushImpl?(FullGramDocumentViewerController(fileURL: url, fileName: fileName, canShare: true))
                }
            }
            activeWorkFilePickerDelegate = delegate
            picker.delegate = delegate
            presentNativeImpl?(picker)
        }
    )

    let signal = combineLatest(context.sharedContext.presentationData, changed.get())
    |> mapToSignal { presentationData, _ -> Signal<(PresentationData, [(Int64, String)]), NoError> in
        let peerIds = Array(FullGramExtras.shared.confirmSendPeerIds).sorted()
        if peerIds.isEmpty {
            return .single((presentationData, []))
        }
        return context.engine.data.get(
            EngineDataList(
                peerIds.map { TelegramEngine.EngineData.Item.Peer.Peer(id: EnginePeer.Id($0)) }
            )
        )
        |> map { peers -> (PresentationData, [(Int64, String)]) in
            var rows: [(Int64, String)] = []
            for (idx, rawId) in peerIds.enumerated() {
                let title = peers[idx]?.compactDisplayTitle ?? "Чат \(rawId)"
                rows.append((rawId, title))
            }
            return (presentationData, rows)
        }
    }
    |> deliverOnMainQueue
    |> map { presentationData, chatRows -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let e = FullGramExtras.shared
        var entries: [FullGramWorkEntry] = [
            .confirmHeader("ПОДТВЕРЖДЕНИЕ ДЛЯ ВАЖНЫХ ЧАТОВ"),
            .toggle(.confirmEnabled, "Запрос «Вы точно хотите отправить?»", e.confirmSendBeforePosting),
            .toggle(.confirmAllChats, "Спрашивать во всех чатах", e.confirmSendForAllChats),
            .addChat("Добавить важный чат…")
        ]
        for (idx, row) in chatRows.enumerated() {
            entries.append(.chatPeer(Int32(idx), row.0, row.1, "Убрать"))
        }
        if !chatRows.isEmpty {
            entries.append(.clearChats("Очистить список важных чатов"))
        }
        entries.append(.confirmInfo("Для выбранных чатов (или для всех) перед отправкой появится плашка подтверждения. Нажмите на чат в списке, чтобы убрать его."))

        entries.append(contentsOf: [
            .kindsHeader("ДЛЯ КАКИХ ТИПОВ ПОКАЗЫВАТЬ ПЛАШКУ"),
            .kindToggle(.kindText, "Текстовые сообщения", e.confirmSendText),
            .kindToggle(.kindVoice, "Голосовые сообщения", e.confirmSendVoice),
            .kindToggle(.kindVideoNote, "Видеокружки", e.confirmSendVideoNotes),
            .kindToggle(.kindVideo, "Фото и видео", e.confirmSendVideo),
            .kindToggle(.kindFile, "Файлы и документы", e.confirmSendFiles),
            .kindsInfo("Вы можете оставить подтверждение, например, только для текста или только для файлов."),

            .filesHeader("АРХИВЫ, ДОКУМЕНТЫ И ФАЙЛЫ"),
            .fileToggle(.archivePreview, "Предпросмотр архивов ZIP / RAR без скачивания", e.archivePreviewWithoutDownload),
            .fileToggle(.docViewer, "Просмотр документов (DOCX, XLSX, PDF)", e.builtInDocumentViewer),
            .fileToggle(.renameFile, "Переименование файла перед отправкой", e.renameFileBeforeSend),
            .openLocalFile("Открыть архив или документ с устройства…"),
            .filesInfo("ZIP и RAR открываются сразу по заголовкам без ожидания полной загрузки всего файла. DOCX, XLSX и PDF поддерживают поиск по тексту."),
            .bookmarks("Закладки FullGram")
        ])

        let data = ItemListPresentationData(presentationData)
        let state = ItemListControllerState(
            presentationData: data,
            title: .text("Для работы"),
            leftNavigationButton: nil,
            rightNavigationButton: nil,
            backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back)
        )
        let listState = ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false)
        return (state, (listState, args))
    }
    |> afterDisposed {
        NotificationCenter.default.removeObserver(observer)
    }

    let controller = ItemListController(context: context, state: signal)
    pushImpl = { [weak controller] c in controller?.push(c) }
    presentNativeImpl = { [weak controller] vc in controller?.present(vc, animated: true) }
    return controller
}

private enum FullGramBookmarkCommand: Int, Equatable {
    case search
    case folders
    case addNote
}

private struct FullGramBookmarkFilter: Equatable {
    var query = ""
    var folder: String?
}

private struct FullGramBookmarksArguments {
    let command: (FullGramBookmarkCommand) -> Void
    let tapBookmark: (FullGramExtras.FullGramBookmark) -> Void
    let clear: () -> Void
}

private enum FullGramBookmarksEntry: ItemListNodeEntry {
    case command(FullGramBookmarkCommand, String, String)
    case item(Int, FullGramExtras.FullGramBookmark)
    case empty(String)
    case clear(String)

    var section: ItemListSectionId {
        switch self {
        case .command: return 0
        case .item, .empty: return 1
        case .clear: return 2
        }
    }

    var stableId: String {
        switch self {
        case let .command(command, _, _): return "command-\(command.rawValue)"
        case let .item(_, bookmark): return bookmark.id
        case .empty: return "empty"
        case .clear: return "clear"
        }
    }

    private var order: Int {
        switch self {
        case let .command(command, _, _): return command.rawValue
        case let .item(index, _): return 10 + index
        case .empty: return 1000
        case .clear: return 1001
        }
    }

    static func < (lhs: FullGramBookmarksEntry, rhs: FullGramBookmarksEntry) -> Bool {
        lhs.order < rhs.order
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let args = arguments as! FullGramBookmarksArguments
        switch self {
        case let .command(command, title, detail):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: detail, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: { args.command(command) })
        case let .item(_, bookmark):
            let detail = bookmark.folder.map { bookmark.peerTitle + " · " + $0 } ?? bookmark.peerTitle
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: bookmark.text, label: detail, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: { args.tapBookmark(bookmark) })
        case let .clear(title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: args.clear)
        case let .empty(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

public func fullGramBookmarksController(context: AccountContext) -> ViewController {
    var presentNative: ((UIViewController) -> Void)?
    var openMessage: ((FullGramExtras.FullGramBookmark) -> Void)?
    let extras = FullGramExtras.shared
    let accountId = context.account.peerId.toInt64()
    let isRussian = context.sharedContext.currentPresentationData.with { $0.strings.baseLanguageCode.hasPrefix("ru") }
    func t(_ russian: String, _ english: String) -> String { isRussian ? russian : english }

    let filter = ValuePromise(FullGramBookmarkFilter(), ignoreRepeated: true)
    let currentFilter = Atomic(value: FullGramBookmarkFilter())
    func updateFilter(_ update: (inout FullGramBookmarkFilter) -> Void) {
        filter.set(currentFilter.modify { value in
            var value = value
            update(&value)
            return value
        })
    }
    let changed = ValuePromise<Int>(0, ignoreRepeated: false)
    let version = Atomic<Int>(value: 0)
    let observer = NotificationCenter.default.addObserver(forName: FullGramExtras.didChangeNotification, object: nil, queue: .main) { _ in
        changed.set(version.modify { $0 + 1 })
    }

    func prompt(_ title: String, initial: String = "", button: String, completion: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: t("Отмена", "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: button, style: .default) { [weak alert] _ in
            completion(alert?.textFields?.first?.text ?? "")
        })
        presentNative?(alert)
    }

    func pickFolder(_ title: String, allTitle: String, completion: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: allTitle, style: .default) { _ in completion(nil) })
        for name in extras.bookmarkFolders(accountId: accountId).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            alert.addAction(UIAlertAction(title: name, style: .default) { _ in completion(name) })
        }
        alert.addAction(UIAlertAction(title: t("Создать папку…", "New Folder…"), style: .default) { _ in
            prompt(t("Название папки", "Folder Name"), button: t("Создать", "Create")) { name in
                if let folder = extras.addBookmarkFolder(name, accountId: accountId) {
                    completion(folder)
                }
            }
        })
        alert.addAction(UIAlertAction(title: t("Отмена", "Cancel"), style: .cancel))
        presentNative?(alert)
    }

    let args = FullGramBookmarksArguments(
        command: { command in
            switch command {
            case .search:
                prompt(t("Поиск закладок", "Search Bookmarks"), initial: currentFilter.with { $0.query }, button: t("Найти", "Search")) { query in
                    updateFilter { $0.query = query.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            case .folders:
                pickFolder(t("Папки", "Folders"), allTitle: t("Все закладки", "All Bookmarks")) { folder in
                    updateFilter { $0.folder = folder }
                }
            case .addNote:
                prompt(t("Новая заметка", "New Note"), button: t("Сохранить", "Save")) { text in
                    extras.addBookmark(peerId: accountId, peerTitle: t("Заметка", "Note"), text: text, folder: currentFilter.with { $0.folder }, accountId: accountId)
                }
            }
        },
        tapBookmark: { bookmark in
            let sheet = UIAlertController(title: bookmark.peerTitle, message: bookmark.text, preferredStyle: .actionSheet)
            if bookmark.messageId != nil {
                sheet.addAction(UIAlertAction(title: t("Открыть сообщение", "Open Message"), style: .default) { _ in openMessage?(bookmark) })
            }
            sheet.addAction(UIAlertAction(title: t("Переместить в папку…", "Move to Folder…"), style: .default) { _ in
                pickFolder(t("Переместить в папку", "Move to Folder"), allTitle: t("Без папки", "No Folder")) { folder in
                    extras.moveBookmark(id: bookmark.id, to: folder)
                }
            })
            sheet.addAction(UIAlertAction(title: t("Скопировать", "Copy"), style: .default) { _ in
                UIPasteboard.general.string = bookmark.text
            })
            sheet.addAction(UIAlertAction(title: t("Удалить", "Delete"), style: .destructive) { _ in
                extras.removeBookmark(id: bookmark.id)
            })
            sheet.addAction(UIAlertAction(title: t("Отмена", "Cancel"), style: .cancel))
            presentNative?(sheet)
        },
        clear: {
            let alert = UIAlertController(title: t("Удалить все закладки?", "Delete all bookmarks?"), message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: t("Отмена", "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: t("Удалить", "Delete"), style: .destructive) { _ in
                extras.bookmarks = extras.bookmarks.filter { $0.accountId != nil && $0.accountId != accountId }
            })
            presentNative?(alert)
        }
    )

    let signal = combineLatest(context.sharedContext.presentationData, changed.get(), filter.get())
    |> deliverOnMainQueue
    |> map { presentationData, _, filter -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let all = extras.bookmarks.filter { $0.accountId == nil || $0.accountId == accountId }
        let visible = all.filter { bookmark in
            (filter.folder == nil || filter.folder == bookmark.folder)
                && (filter.query.isEmpty || [bookmark.text, bookmark.peerTitle, bookmark.folder ?? ""].contains { $0.localizedCaseInsensitiveContains(filter.query) })
        }
        var entries: [FullGramBookmarksEntry] = [
            .command(.search, t("Поиск", "Search"), filter.query),
            .command(.folders, t("Папки", "Folders"), filter.folder ?? t("Все", "All")),
            .command(.addNote, t("Добавить заметку", "Add Note"), "")
        ]
        if visible.isEmpty {
            entries.append(.empty(t("Здесь пока нет закладок.", "No bookmarks here yet.")))
        }
        for (index, bookmark) in visible.enumerated() {
            entries.append(.item(index, bookmark))
        }
        if !all.isEmpty && filter.query.isEmpty && filter.folder == nil {
            entries.append(.clear(t("Очистить все закладки", "Clear All Bookmarks")))
        }

        let data = ItemListPresentationData(presentationData)
        let state = ItemListControllerState(
            presentationData: data,
            title: .text(t("Закладки FullGram", "FullGram Bookmarks")),
            leftNavigationButton: nil,
            rightNavigationButton: nil,
            backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back)
        )
        let listState = ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false)
        return (state, (listState, args))
    }
    |> afterDisposed {
        NotificationCenter.default.removeObserver(observer)
    }

    let controller = ItemListController(context: context, state: signal)
    presentNative = { [weak controller] vc in
        if let pop = vc.popoverPresentationController, let view = controller?.view {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1.0, height: 1.0)
        }
        controller?.present(vc, animated: true)
    }
    openMessage = { [weak controller] bookmark in
        guard let messageId = bookmark.messageId else { return }
        let id = EngineMessage.Id(peerId: EnginePeer.Id(bookmark.peerId), namespace: Namespaces.Message.Cloud, id: messageId)
        let _ = (context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: id.peerId))
        |> deliverOnMainQueue).start(next: { [weak controller] peer in
            guard let peer, let navigation = controller?.navigationController as? NavigationController else { return }
            context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: navigation, context: context, chatLocation: .peer(peer), subject: .message(id: .id(id), highlight: ChatControllerSubject.MessageHighlight(quote: nil), timecode: nil, setupReply: false), keepStack: .always))
        })
    }
    return controller
}
