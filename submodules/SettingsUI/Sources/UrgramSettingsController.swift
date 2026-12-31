import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import PresentationDataUtils
import AccountContext
import LocalAuthentication

// URGRAM: the single dedicated settings screen for all Urgram fork features
// (placement rule: every feature control lives here, never scattered through
// Telegram's own settings). Modelled on ArchiveSettingsController.

// URGRAM: fork UI strings are bilingual — Telegram's generated string
// tables carry no fork keys, so Urgram screens pick Arabic when the app
// language is Arabic and English otherwise.
func urgramIsArabicLanguage(_ presentationData: ItemListPresentationData) -> Bool {
    return presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
}

func urgramText(_ presentationData: ItemListPresentationData, _ en: String, _ ar: String) -> String {
    return urgramIsArabicLanguage(presentationData) ? ar : en
}

private final class UrgramSettingsControllerArguments {
    let update: (WritableKeyPath<UrgramSettings, Bool>, Bool) -> Void
    let openFonts: () -> Void
    let openProxies: () -> Void
    let openArchive: () -> Void
    let openBookmarks: () -> Void
    let openTemplates: () -> Void
    let openHiddenChats: () -> Void
    let openChannel: () -> Void
    let openUrl: (String) -> Void
    let pickAutoReplyTemplate: () -> Void
    let cycleAutoArchive: () -> Void
    let markAllChatsAsRead: () -> Void
    // URGRAM (build 40): keyword-filter list editing.
    let keywordFilterAction: (Int) -> Void
    let addKeywordFilter: () -> Void
    // URGRAM (build 41, A1): the snow-intensity row writes DIRECTLY
    // through UrgramSettingsStore (the standard settings update path,
    // like every switch on this page) instead of delegating to the
    // studio inline state's cycle function.
    let cycleSnowIntensity: () -> Void
    // URGRAM (build 43): the remaining Nagram set's non-switch rows.
    let pickStartupFolder: () -> Void
    let cycleRecentStickerLimit: () -> Void
    let cycleTranslationProvider: () -> Void
    // URGRAM (build 46, D): export a chat to a file — moved here from
    // the profile info card at the user's order.
    let exportChat: () -> Void
    // URGRAM: opens the dedicated Design page (preview + colors).
    let openDesign: () -> Void
    // URGRAM (2026-12-31): restore every Urgram setting to its default.
    let resetAllSettings: () -> Void

    // URGRAM (build 39): the unified page renders the Studio and the
    // identity editor inline; wrapped entries delegate to these
    // sub-arguments (assigned once the inline states are created).
    var studioArguments: UrgramStudioControllerArguments?
    var identityArguments: UrgramIdentityControllerArguments?

    init(
        update: @escaping (WritableKeyPath<UrgramSettings, Bool>, Bool) -> Void,
        openFonts: @escaping () -> Void,
        openProxies: @escaping () -> Void,
        openArchive: @escaping () -> Void,
        openBookmarks: @escaping () -> Void,
        openTemplates: @escaping () -> Void,
        openHiddenChats: @escaping () -> Void,
        openChannel: @escaping () -> Void,
        openUrl: @escaping (String) -> Void,
        pickAutoReplyTemplate: @escaping () -> Void,
        cycleAutoArchive: @escaping () -> Void,
        markAllChatsAsRead: @escaping () -> Void,
        keywordFilterAction: @escaping (Int) -> Void,
        addKeywordFilter: @escaping () -> Void,
        cycleSnowIntensity: @escaping () -> Void,
        pickStartupFolder: @escaping () -> Void,
        cycleRecentStickerLimit: @escaping () -> Void,
        cycleTranslationProvider: @escaping () -> Void,
        exportChat: @escaping () -> Void,
        openDesign: @escaping () -> Void,
        resetAllSettings: @escaping () -> Void
    ) {
        self.update = update
        self.openFonts = openFonts
        self.openProxies = openProxies
        self.openArchive = openArchive
        self.openBookmarks = openBookmarks
        self.openTemplates = openTemplates
        self.openHiddenChats = openHiddenChats
        self.openChannel = openChannel
        self.openUrl = openUrl
        self.pickAutoReplyTemplate = pickAutoReplyTemplate
        self.cycleAutoArchive = cycleAutoArchive
        self.markAllChatsAsRead = markAllChatsAsRead
        self.keywordFilterAction = keywordFilterAction
        self.addKeywordFilter = addKeywordFilter
        self.cycleSnowIntensity = cycleSnowIntensity
        self.pickStartupFolder = pickStartupFolder
        self.cycleRecentStickerLimit = cycleRecentStickerLimit
        self.cycleTranslationProvider = cycleTranslationProvider
        self.exportChat = exportChat
        self.openDesign = openDesign
        self.resetAllSettings = resetAllSettings
    }
}

private enum UrgramSettingsSection: Int32 {
    case identity
    case ghost
    case privacy
    case content
    case chats
    case media
    case calls
    case translation
    case font
    case studio
    case proxy
    case actions
    // URGRAM (build 39): unified-page sections. The wrapped identity
    // entries carry section ids 30...32 and the wrapped studio entries
    // 40...49 (offsets applied inside their own enums), so nothing
    // collides with the native 0...14 range.
    case signature
    case home
    case ambience
    // URGRAM: the single row linking to the Design page.
    case quick
    // URGRAM (2026-12-31): navigation-bar tab switches live in the
    // Urgram interface, NOT on the Design page (user's order).
    case navBar
}

private enum UrgramSettingsControllerEntry: ItemListNodeEntry {
    // URGRAM (build 39): unified page — developer signature, then the
    // identity editor and the Studio rendered inline as wrapped
    // entries, then the home/ambience sections, then the sections that
    // always lived here.
    // URGRAM (build 43): the signature is ONE card — no section header
    // above it (the «المطوّر» header duplicated the in-card
    // «مطوّر أورغرام» subtitle line on device).
    // URGRAM (build 45): name + «المطوّر» are ONE entry now. As two
    // entries they rendered as detached pieces on device: the name in
    // its block, then «المطوّر» as a floating gray line OUTSIDE the
    // card (ItemListTextItem has no .blocks style — it is the plain
    // footer item), then the channel row as another block. One entry
    // whose item renders both lines inside one block is the only way
    // to guarantee one card.
    case signature
    case signatureChannel
    case signatureTikTok
    case signatureInstagram
    case signatureGitHub
    case signatureWebsite
    case aboutDeveloper

    // URGRAM (2026-12-31): one row into the Design page. The quick
    // toggles and the duplicated design controls that used to sit
    // here are deleted at the user's order — design controls live
    // only on the Design page, interface settings only in the Main
    // Interface section below, each setting exactly once.
    case designHeader
    case downloadBoostStrength(Int32)

    case identity(UrgramIdentityControllerEntry)

    case studio(UrgramStudioControllerEntry)

    case homeHeader
    case homeHideStoriesBar(Bool)
    case homeHideEdit(Bool)
    case homeHideCompose(Bool)
    case homeHideStory(Bool)
    case homeArchiveHidden(Bool)
    case openArchiveOnPull(Bool)
    // URGRAM (build 43): chat-list display rows.
    case threeLineChatPreview(Bool)
    case compactChatListLayout(Bool)
    case hideSavedMessagesRow(Bool)
    case hideFolderUnreadCounts(Bool)
    case disableGalleryCamera(Bool)
    case disableCameraPreview(Bool)
    // URGRAM (2026-12-31): moved here from the Design page — these are
    // interface settings, not design. Navigation tabs (Messages and
    // Settings are fixed and cannot be removed), profile photo size,
    // and hiding non-main buttons.
    case navHeader
    case navShowCalls(Bool)
    case navShowActivity(Bool)
    case navShowProfile(Bool)
    case navFooter
    case largeProfileAvatar(Bool)
    case hideSettingsSearchButton(Bool)
    case homeHideProxy(Bool)
    case hideOnlineMarker(Bool)
    case hideChatUnreadBadges(Bool)
    case hideMuteIcon(Bool)
    case hidePinnedChatIcon(Bool)
    case hideMessageTime(Bool)

    case ambienceHeader
    case snowEnabled(Bool)
    case snowIntensity(Int32)

    case ghostHeader
    case ghostHideRead(Bool)
    case ghostHideTyping(Bool)
    case ghostHideOnline(Bool)
    case ghostHideStoryViews(Bool)

    case privacyHeader
    case secretChatScreenshotSilent(Bool)
    case hidePhoneInProfile(Bool)

    case contentHeader
    case saveRestrictedBypass(Bool)
    case keepDeletedMessages(Bool)
    case keepEditedMessages(Bool)
    case openArchive
    case openBookmarks
    case hideSponsored(Bool)
    case hideChannelForwardButton(Bool)

    case chatsHeader
    case disableStories(Bool)
    case doubleTapEditOwnMessages(Bool)
    case mentionAll(Bool)
    case autoReplyEnabled(Bool)
    case autoReplyTemplate(String)
    case keywordFiltersEnabled(Bool)
    case keywordFilter(Int, String)
    case addKeywordFilter
    // URGRAM (build 41, display set): message-display rows.
    case showSecondsInTimestamps(Bool)
    case showOriginalForwardTime(Bool)
    case hideReactions(Bool)
    case hideEditedLabel(Bool)
    case hideViewCount(Bool)
    case confirmBeforeUnpin(Bool)
    case disableSwipeToNextChannel(Bool)
    // URGRAM (build 43): folder startup + message-behaviour rows.
    case startupFolder(Int32, String)
    case deleteRemovedMemberMessages(Bool)
    case showMessageId(Bool)
    case hidePrivateActivityStatus(Bool)
    case hideChannelBottomPanel(Bool)
    case hideVoiceRecordButton(Bool)
    // URGRAM (build 46, D): export chat to file — moved from the
    // profile info card at the user's order.
    case exportChat

    case mediaHeader
    case defaultHDPhotos(Bool)
    case downloadBoost(Bool)
    case stickerSize(Int32)
    // URGRAM (build 43): media rows.
    case recentStickerLimit(Int32)
    case showMediaMetadata(Bool)

    case callsHeader
    case callConfirmation(Bool)
    case forceTcpCalls(Bool)

    case translationHeader
    case translateChats(Bool)
    // URGRAM (build 43): translation-engine rows.
    case translationProvider(Int32)
    case keepFormattingWhenTranslating(Bool)
    case translateBeforeSend(Bool)

    case fontHeader
    case fontChoice(String)

    case proxyHeader
    case proxies

    case actionsHeader
    case markAllRead
    case openTemplates(Int)
    case openHiddenChats(Int)
    case autoArchive(Int32)
    case accountInfo(Int64, Int32)
    case editionInfo
    // URGRAM (build 43): profile-info rows.
    case showUserIdOnProfiles(Bool)
    case showDataCenterOnProfiles(Bool)
    case showGroupIdOnProfiles(Bool)
    // URGRAM (2026-12-31): restore-all-settings button (user's order).
    case resetAllSettings

    var section: ItemListSectionId {
        switch self {
        case .signature, .signatureChannel, .signatureTikTok, .signatureInstagram, .signatureGitHub, .signatureWebsite, .aboutDeveloper:
            return UrgramSettingsSection.signature.rawValue
        case .designHeader:
            return UrgramSettingsSection.quick.rawValue
        case let .identity(wrapped):
            // The wrapped enums return unified-page section ids
            // themselves (identity 30...32, studio 40...49).
            return wrapped.section
        case let .studio(wrapped):
            return wrapped.section
        case .homeHeader, .homeHideStoriesBar, .homeHideEdit, .homeHideCompose, .homeHideStory, .homeArchiveHidden, .openArchiveOnPull, .threeLineChatPreview, .compactChatListLayout, .hideSavedMessagesRow, .hideFolderUnreadCounts, .disableGalleryCamera, .disableCameraPreview, .largeProfileAvatar, .hideSettingsSearchButton, .homeHideProxy, .hideOnlineMarker, .hideChatUnreadBadges, .hideMuteIcon, .hidePinnedChatIcon, .hideMessageTime:
            return UrgramSettingsSection.home.rawValue
        case .navHeader, .navShowCalls, .navShowActivity, .navShowProfile, .navFooter:
            return UrgramSettingsSection.navBar.rawValue
        case .ambienceHeader, .snowEnabled, .snowIntensity:
            return UrgramSettingsSection.ambience.rawValue
        case .ghostHeader, .ghostHideRead, .ghostHideTyping, .ghostHideOnline, .ghostHideStoryViews:
            return UrgramSettingsSection.ghost.rawValue
        case .privacyHeader, .secretChatScreenshotSilent, .hidePhoneInProfile:
            return UrgramSettingsSection.privacy.rawValue
        case .contentHeader, .saveRestrictedBypass, .keepDeletedMessages, .keepEditedMessages, .openArchive, .openBookmarks, .hideSponsored, .hideChannelForwardButton:
            return UrgramSettingsSection.content.rawValue
        case .chatsHeader, .disableStories, .doubleTapEditOwnMessages, .mentionAll, .autoReplyEnabled, .autoReplyTemplate, .keywordFiltersEnabled, .keywordFilter, .addKeywordFilter, .showSecondsInTimestamps, .showOriginalForwardTime, .hideReactions, .hideEditedLabel, .hideViewCount, .confirmBeforeUnpin, .disableSwipeToNextChannel, .startupFolder, .deleteRemovedMemberMessages, .showMessageId, .hidePrivateActivityStatus, .hideChannelBottomPanel, .hideVoiceRecordButton, .exportChat:
            return UrgramSettingsSection.chats.rawValue
        case .mediaHeader, .defaultHDPhotos, .downloadBoost, .downloadBoostStrength, .stickerSize, .recentStickerLimit, .showMediaMetadata:
            return UrgramSettingsSection.media.rawValue
        case .callsHeader, .callConfirmation, .forceTcpCalls:
            return UrgramSettingsSection.calls.rawValue
        case .translationHeader, .translateChats, .translationProvider, .keepFormattingWhenTranslating, .translateBeforeSend:
            return UrgramSettingsSection.translation.rawValue
        case .fontHeader, .fontChoice:
            return UrgramSettingsSection.font.rawValue
        case .proxyHeader, .proxies:
            return UrgramSettingsSection.proxy.rawValue
        case .actionsHeader, .markAllRead, .openTemplates, .openHiddenChats, .autoArchive, .accountInfo, .editionInfo, .showUserIdOnProfiles, .showDataCenterOnProfiles, .showGroupIdOnProfiles, .resetAllSettings:
            return UrgramSettingsSection.actions.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        // URGRAM (build 39): entries are ordered by stableId across the
        // whole list. The unified blocks take large negative bases so
        // they sort before the classic sections: signature, identity,
        // studio, home, ambience, then the classic sections (whose
        // ranges build 40 re-blocked — see the chats block below).
        case .signature: return -499999
        case .signatureChannel: return -499998
        case .signatureTikTok: return -499997
        case .signatureInstagram: return -499996
        case .signatureGitHub: return -499995
        case .signatureWebsite: return -499994
        case .aboutDeveloper: return -499993
        case .designHeader: return -489995
        case let .identity(wrapped): return -400000 + wrapped.stableId
        case let .studio(wrapped): return -300000 + wrapped.stableId
        case .homeHeader: return -200000
        case .homeHideStoriesBar: return -199999
        case .homeHideEdit: return -199998
        case .homeHideCompose: return -199997
        case .homeHideStory: return -199996
        case .homeArchiveHidden: return -199995
        case .threeLineChatPreview: return -199994
        case .openArchiveOnPull: return -199993
        case .compactChatListLayout: return -199992
        case .hideSavedMessagesRow: return -199991
        case .hideFolderUnreadCounts: return -199990
        case .disableGalleryCamera: return -199989
        case .disableCameraPreview: return -199988
        case .largeProfileAvatar: return -199987
        case .hideSettingsSearchButton: return -199986
        case .homeHideProxy: return -199985
        case .hideOnlineMarker: return -199984
        case .hideChatUnreadBadges: return -199983
        case .hideMuteIcon: return -199982
        case .hidePinnedChatIcon: return -199981
        case .hideMessageTime: return -199980
        // Right after the Design row, before the identity editor:
        // buried at the end of Main Interface the user never found
        // these switches (2026-12-31).
        case .navHeader: return -480000
        case .navShowCalls: return -479999
        case .navShowActivity: return -479998
        case .navShowProfile: return -479997
        case .navFooter: return -479996
        case .ambienceHeader: return -190000
        case .snowEnabled: return -189999
        case .snowIntensity: return -189998
        case .ghostHeader: return 0
        case .ghostHideRead: return 1
        case .ghostHideTyping: return 2
        case .ghostHideOnline: return 3
        case .ghostHideStoryViews: return 4
        case .privacyHeader: return 10
        case .secretChatScreenshotSilent: return 12
        case .hidePhoneInProfile: return 13
        // URGRAM (build 40): the classic sections were re-blocked to
        // match the tidied page order (chats → content → media → calls
        // → translation → font → network → utilities) and to leave
        // room for the dynamic keyword rows inside the chats block.
        case .chatsHeader: return 20
        case .disableStories: return 21
        case .doubleTapEditOwnMessages: return 22
        case .mentionAll: return 23
        case .autoReplyEnabled: return 24
        case .autoReplyTemplate: return 25
        case .keywordFiltersEnabled: return 27
        case let .keywordFilter(index, _): return 28 + Int32(index)
        case .addKeywordFilter: return 48
        case .startupFolder: return 49
        case .deleteRemovedMemberMessages: return 50
        case .showSecondsInTimestamps: return 51
        case .showOriginalForwardTime: return 52
        case .hideReactions: return 53
        case .hideEditedLabel: return 54
        case .hideViewCount: return 55
        case .confirmBeforeUnpin: return 56
        case .disableSwipeToNextChannel: return 57
        case .showMessageId: return 58
        case .hidePrivateActivityStatus: return 59
        case .hideChannelBottomPanel: return 60
        case .hideVoiceRecordButton: return 61
        // URGRAM (build 46, D): the export row takes 60, the last
        // chats slot; the content section shifts up by one (61...69)
        // to make room — section runs stay contiguous (the media
        // section still starts at 70).
        case .exportChat: return 62
        case .contentHeader: return 63
        case .saveRestrictedBypass: return 64
        case .keepDeletedMessages: return 65
        case .keepEditedMessages: return 66
        case .openArchive: return 67
        case .openBookmarks: return 68
        case .hideSponsored: return 69
        case .hideChannelForwardButton: return 71
        case .mediaHeader: return 72
        case .defaultHDPhotos: return 73
        case .downloadBoost: return 74
        case .downloadBoostStrength: return 75
        case .stickerSize: return 77
        case .recentStickerLimit: return 78
        case .showMediaMetadata: return 79
        case .callsHeader: return 80
        case .callConfirmation: return 81
        case .forceTcpCalls: return 82
        case .translationHeader: return 90
        case .translateChats: return 91
        case .translationProvider: return 93
        case .keepFormattingWhenTranslating: return 94
        case .translateBeforeSend: return 95
        case .fontHeader: return 100
        case .fontChoice: return 101
        case .proxyHeader: return 110
        case .proxies: return 111
        case .actionsHeader: return 120
        case .markAllRead: return 121
        case .openTemplates: return 122
        case .openHiddenChats: return 123
        case .autoArchive: return 124
        case .accountInfo: return 125
        case .editionInfo: return 126
        case .showUserIdOnProfiles: return 127
        case .showDataCenterOnProfiles: return 128
        case .showGroupIdOnProfiles: return 129
        case .resetAllSettings: return 130
        }
    }

    static func <(lhs: UrgramSettingsControllerEntry, rhs: UrgramSettingsControllerEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    private func switchItem(presentationData: ItemListPresentationData, arguments: UrgramSettingsControllerArguments, title: String, value: Bool, keyPath: WritableKeyPath<UrgramSettings, Bool>) -> ListViewItem {
        return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: value, sectionId: self.section, style: .blocks, updated: { value in
            arguments.update(keyPath, value)
        })
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! UrgramSettingsControllerArguments
        switch self {
        case .signature:
            // URGRAM (build 45): ONE item, ONE card — the name and
            // «المطوّر» as two lines inside a single block (builds
            // 43/44's two entries rendered as detached pieces: the
            // subtitle's ItemListTextItem has no .blocks style, so it
            // floated outside the card as a gray line).
            // URGRAM (build 46): the user's picked layout (variant 4
            // of the mock) — BOTH lines CENTRED. The build-45 item
            // (ItemListMultilineTextItem) cannot centre anything: it
            // takes no alignment parameter and its node hardcodes
            // .natural in the TextNode layout, so on device the name
            // rendered start-aligned and «المطوّر» off-centre (the
            // build-49 verdict). UrgramSignatureItem is a dedicated
            // item whose TextNode is laid out with .center alignment
            // across the full card width (see below).
            // URGRAM (2026-12-31): his accounts as circle icons
            // directly under his name (user's order) — channel,
            // TikTok, Instagram, GitHub, website. The disclosure
            // rows that duplicated them are gone.
            return UrgramSignatureItem(presentationData: presentationData, name: "عبدالباسط خضير", subtitle: urgramText(presentationData, "The Developer", "المطوّر"), links: [
                UrgramSignatureLink(symbol: "paperplane.fill", label: urgramText(presentationData, "Official channel", "القناة الرسمية"), action: { arguments.openChannel() }),
                UrgramSignatureLink(symbol: "music.note", label: "TikTok @087.n", action: { arguments.openUrl("https://www.tiktok.com/@087.n") }),
                UrgramSignatureLink(symbol: "camera.fill", label: "Instagram @087.e", action: { arguments.openUrl("https://www.instagram.com/087.e") }),
                UrgramSignatureLink(symbol: "chevron.left.forwardslash.chevron.right", label: "GitHub O87l", action: { arguments.openUrl("https://github.com/O87l") }),
                UrgramSignatureLink(symbol: "globe", label: urgramText(presentationData, "Official website", "الموقع الرسمي"), action: { arguments.openUrl("https://o87l.github.io") })
            ], sectionId: self.section)
        case .signatureChannel:
            // URGRAM (build 45): the row's only text is «القناة رسمية
            // للتطبيق» — the long build-44 label and the «ipafilesfor»
            // username label beside it are deleted at the user's
            // order; the tap still opens the channel.
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "The app's official channel", "القناة رسمية للتطبيق"), label: "", sectionId: self.section, style: .blocks, action: {
                arguments.openChannel()
            })
        case .signatureTikTok:
            return ItemListDisclosureItem(presentationData: presentationData, title: "TikTok", label: "@087.n", sectionId: self.section, style: .blocks, action: {
                arguments.openUrl("https://www.tiktok.com/@087.n")
            })
        case .signatureInstagram:
            return ItemListDisclosureItem(presentationData: presentationData, title: "Instagram", label: "@087.e", sectionId: self.section, style: .blocks, action: {
                arguments.openUrl("https://www.instagram.com/087.e")
            })
        case .signatureGitHub:
            return ItemListDisclosureItem(presentationData: presentationData, title: "GitHub", label: "O87l", sectionId: self.section, style: .blocks, action: {
                arguments.openUrl("https://github.com/O87l")
            })
        case .signatureWebsite:
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Official Website", "الموقع الرسمي"), label: "o87l.github.io", sectionId: self.section, style: .blocks, action: {
                arguments.openUrl("https://o87l.github.io")
            })
        case .aboutDeveloper:
            return ItemListTextItem(presentationData: presentationData, text: .plain(urgramText(presentationData, "About — Urgram is designed and developed by Abdulbasit Khudair. All rights reserved © 2026. The design, features and identity of this app are his work; please do not copy or redistribute them without permission.", "حولي — Urgram من تصميم وتطوير عبدالباسط خضير. جميع الحقوق محفوظة © 2026. تصميم هذا التطبيق وميزاته وهويته من عمله؛ يُرجى عدم نسخها أو إعادة نشرها دون إذن.")), sectionId: self.section)
        case let .identity(wrapped):
            guard let identityArguments = arguments.identityArguments else {
                return ItemListTextItem(presentationData: presentationData, text: .plain(""), sectionId: self.section)
            }
            return wrapped.item(presentationData: presentationData, arguments: identityArguments)
        case let .studio(wrapped):
            guard let studioArguments = arguments.studioArguments else {
                return ItemListTextItem(presentationData: presentationData, text: .plain(""), sectionId: self.section)
            }
            return wrapped.item(presentationData: presentationData, arguments: studioArguments)
        case .designHeader:
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Design", "تصميم"), label: urgramText(presentationData, "Preview & Colors", "معاينة وألوان"), sectionId: self.section, style: .blocks, action: {
                arguments.openDesign()
            })
        case let .downloadBoostStrength(value):
            return UrgramStudioSliderItem(systemStyle: .glass, theme: presentationData.theme, title: urgramText(presentationData, "Download Boost Strength", "قوة تسريع التنزيل") + " — \(value)", value: CGFloat(value - 1) / 4.0, sectionId: self.section, updated: { newValue in
                let strength = Int32(1 + (newValue * 4.0).rounded())
                UrgramSettingsStore.shared.update { settings in
                    settings.downloadBoostStrength = min(5, max(1, strength))
                }
            })
        case .homeHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Main Interface", "الواجهة الرئيسية"), sectionId: self.section)
        case let .homeHideStoriesBar(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Stories Bar", "إخفاء شريط القصص"), value: value, keyPath: \.hideStoriesBar)
        case let .homeHideEdit(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Edit Button", "إخفاء زر التحرير"), value: value, keyPath: \.homeHideEditButton)
        case let .homeHideCompose(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide New Message Button", "إخفاء زر رسالة جديدة"), value: value, keyPath: \.homeHideComposeButton)
        case let .homeHideStory(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Add Story Button", "إخفاء زر إضافة قصة"), value: value, keyPath: \.homeHideStoryButton)
        case let .homeArchiveHidden(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide Archived Chats Row", "إخفاء صف المحادثات المؤرشفة"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.studioArguments?.setArchiveHidden(value)
            })
        case let .openArchiveOnPull(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Open Archive on Pull", "فتح الأرشيف بالسحب للأسفل"), value: value, keyPath: \.openArchiveOnPull)
        case let .threeLineChatPreview(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Three-Line Chat Preview", "معاينة المحادثة بثلاثة أسطر"), value: value, keyPath: \.threeLineChatPreview)
        case let .compactChatListLayout(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Compact Chat List", "قائمة محادثات مدمجة"), value: value, keyPath: \.compactChatListLayout)
        case let .hideSavedMessagesRow(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Saved Messages Row", "إخفاء صف الرسائل المحفوظة"), value: value, keyPath: \.hideSavedMessagesRow)
        case let .hideFolderUnreadCounts(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Folder Unread Counts", "إخفاء عدّادات غير المقروء في المجلدات"), value: value, keyPath: \.hideFolderUnreadCounts)
        case let .disableGalleryCamera(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Disable Gallery Camera", "تعطيل كاميرا المعرض"), value: value, keyPath: \.disableGalleryCamera)
        case let .disableCameraPreview(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Disable Camera Preview", "تعطيل معاينة الكاميرا"), value: value, keyPath: \.disableCameraPreview)
        case .navHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Navigation Bar", "شريط التنقل"), sectionId: self.section)
        case let .navShowCalls(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Calls in Navigation Bar", "الاتصال في شريط التنقل"), value: value, keyPath: \.navShowCalls)
        case let .navShowActivity(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Activity in Navigation Bar", "النشاط في شريط التنقل"), value: value, keyPath: \.navShowActivity)
        case let .navShowProfile(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Profile in Navigation Bar", "البروفايل في شريط التنقل"), value: value, keyPath: \.navShowProfile)
        case .navFooter:
            return ItemListTextItem(presentationData: presentationData, text: .plain(urgramText(presentationData, "Turn a switch off to delete that tab from the navigation bar. Chats and Settings always stay.", "أطفئ المفتاح لحذف التبويب من شريط التنقل. الرسائل والإعدادات ثابتة ما تنحذف.")), sectionId: self.section)
        case let .largeProfileAvatar(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Large Profile Photo", "صورة بروفايل أكبر"), value: value, keyPath: \.largeProfileAvatar)
        case let .hideSettingsSearchButton(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Settings Search Button", "إخفاء زر بحث الإعدادات"), value: value, keyPath: \.hideSettingsSearchButton)
        case let .homeHideProxy(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Proxy Button", "إخفاء زر البروكسي"), value: value, keyPath: \.hideProxyButton)
        case .ambienceHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Ambience", "أجواء"), sectionId: self.section)
        case let .snowEnabled(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Snowfall", "تساقط الثلج"), value: value, keyPath: \.snowEnabled)
        case let .snowIntensity(value):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Snow Intensity", "كثافة الثلج"), label: urgramStudioSnowIntensityName(value, isArabic: urgramIsArabicLanguage(presentationData)), sectionId: self.section, style: .blocks, action: {
                arguments.cycleSnowIntensity()
            })
        case .ghostHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Ghost Mode", "وضع الشبح"), sectionId: self.section)
        case let .ghostHideRead(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Read Receipts", "إخفاء علامات القراءة"), value: value, keyPath: \.ghostHideRead)
        case let .ghostHideTyping(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Typing", "إخفاء مؤشر الكتابة"), value: value, keyPath: \.ghostHideTyping)
        case let .ghostHideOnline(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Online Status", "إخفاء حالة الاتصال"), value: value, keyPath: \.ghostHideOnline)
        case let .ghostHideStoryViews(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Story Views", "إخفاء مشاهدات القصص"), value: value, keyPath: \.ghostHideStoryViews)
        case .privacyHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Privacy", "الخصوصية"), sectionId: self.section)
        case let .secretChatScreenshotSilent(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Secret Chat Screenshots Without Notification", "لقطات المحادثة السرية بدون إشعار"), value: value, keyPath: \.secretChatScreenshotSilent)
        case let .hidePhoneInProfile(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Phone Number in My Profile", "إخفاء رقم هاتفي في ملفي الشخصي"), value: value, keyPath: \.hidePhoneInProfile)
        case .contentHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Content", "المحتوى"), sectionId: self.section)
        case let .saveRestrictedBypass(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Save Restricted Content", "حفظ المحتوى المقيد"), value: value, keyPath: \.saveRestrictedBypass)
        case let .keepDeletedMessages(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Keep Deleted Messages", "الاحتفاظ بالرسائل المحذوفة"), value: value, keyPath: \.keepDeletedMessages)
        case let .keepEditedMessages(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Keep Original Text of Edited Messages", "الاحتفاظ بالنص الأصلي للرسائل المعدّلة"), value: value, keyPath: \.keepEditedMessages)
        case .openArchive:
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Deleted & Edited Messages Archive", "أرشيف الرسائل المحذوفة والمعدّلة"), label: "", sectionId: self.section, style: .blocks, action: {
                arguments.openArchive()
            })
        case .openBookmarks:
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Bookmarks", "الإشارات المرجعية"), label: "", sectionId: self.section, style: .blocks, action: {
                arguments.openBookmarks()
            })
        case let .hideSponsored(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Sponsored Messages", "إخفاء الرسائل المموّلة"), value: value, keyPath: \.hideSponsored)
        case let .keywordFiltersEnabled(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Keyword Filters", "فلاتر الكلمات"), value: value, keyPath: \.keywordFiltersEnabled)
        case let .keywordFilter(index, keyword):
            return ItemListDisclosureItem(presentationData: presentationData, title: keyword, label: "", sectionId: self.section, style: .blocks, action: {
                arguments.keywordFilterAction(index)
            })
        case .addKeywordFilter:
            return ItemListActionItem(presentationData: presentationData, title: urgramText(presentationData, "Add Keyword", "إضافة كلمة"), kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.addKeywordFilter()
            })
        case let .hideChannelForwardButton(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Channel Forward Button", "إخفاء زر التحويل في القنوات"), value: value, keyPath: \.hideChannelForwardButton)
        case .chatsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Chats", "المحادثات"), sectionId: self.section)
        case let .disableStories(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Disable Stories", "تعطيل القصص"), value: value, keyPath: \.disableStories)
        case let .doubleTapEditOwnMessages(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Double-Tap to Edit My Messages", "الضغط مرتين لتعديل رسائلي"), value: value, keyPath: \.doubleTapEditOwnMessages)
        case let .mentionAll(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Mention All (@all)", "منشن الجميع (@all)"), value: value, keyPath: \.mentionAll)
        case let .autoReplyEnabled(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Auto-Reply", "الرد التلقائي"), value: value, keyPath: \.autoReplyEnabled)
        case let .autoReplyTemplate(text):
            let label = text.isEmpty ? urgramText(presentationData, "Not Set", "غير مضبوط") : String(text.prefix(24))
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Auto-Reply Message", "رسالة الرد التلقائي"), label: label, sectionId: self.section, style: .blocks, action: {
                arguments.pickAutoReplyTemplate()
            })
        case let .openTemplates(count):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Quick Replies", "ردود سريعة"), label: count > 0 ? "\(count)" : "", sectionId: self.section, style: .blocks, action: {
                arguments.openTemplates()
            })
        case let .autoArchive(days):
            let label: String
            switch days {
            case 30:
                label = urgramText(presentationData, "30 days", "30 يومًا")
            case 90:
                label = urgramText(presentationData, "90 days", "90 يومًا")
            default:
                label = urgramText(presentationData, "Off", "إيقاف")
            }
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Auto-Archive Inactive Chats", "أرشفة المحادثات الخاملة تلقائيًا"), label: label, sectionId: self.section, style: .blocks, action: {
                arguments.cycleAutoArchive()
            })
        case let .openHiddenChats(count):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Hidden Chats", "المحادثات المخفية"), label: count > 0 ? "\(count)" : "", sectionId: self.section, style: .blocks, action: {
                arguments.openHiddenChats()
            })
        case let .showSecondsInTimestamps(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Show Seconds in Timestamps", "إظهار الثواني في التوقيت"), value: value, keyPath: \.showSecondsInTimestamps)
        case let .showOriginalForwardTime(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Show Original Time for Forwarded Messages", "إظهار الوقت الأصلي للرسائل المحوّلة"), value: value, keyPath: \.showOriginalForwardTime)
        case let .hideReactions(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Reactions", "إخفاء التفاعلات"), value: value, keyPath: \.hideReactions)
        case let .hideEditedLabel(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Edited Label", "إخفاء علامة «معدّلة»"), value: value, keyPath: \.hideEditedLabel)
        case let .hideViewCount(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide View Count", "إخفاء عدد المشاهدات"), value: value, keyPath: \.hideViewCount)
        case let .hideOnlineMarker(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Online Marker", "إخفاء نقطة الاتصال"), value: value, keyPath: \.hideOnlineMarker)
        case let .hideChatUnreadBadges(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Unread Badges", "إخفاء شارات غير المقروء"), value: value, keyPath: \.hideChatUnreadBadges)
        case let .hideMuteIcon(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Mute Icon", "إخفاء أيقونة الكتم"), value: value, keyPath: \.hideMuteIcon)
        case let .hidePinnedChatIcon(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Pinned Chat Icon", "إخفاء أيقونة تثبيت المحادثة"), value: value, keyPath: \.hidePinnedChatIcon)
        case let .hideMessageTime(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Message Time", "إخفاء وقت الرسالة"), value: value, keyPath: \.hideMessageTime)
        case let .confirmBeforeUnpin(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Confirm Before Unpinning", "التأكيد قبل إلغاء التثبيت"), value: value, keyPath: \.confirmBeforeUnpin)
        case let .disableSwipeToNextChannel(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Disable Swipe to Next Channel", "تعطيل التمرير للقناة التالية"), value: value, keyPath: \.disableSwipeToNextChannel)
        case let .startupFolder(_, label):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Open Folder on Startup", "فتح مجلد عند بدء التشغيل"), label: label, sectionId: self.section, style: .blocks, action: {
                arguments.pickStartupFolder()
            })
        case let .deleteRemovedMemberMessages(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Delete Removed Member's Messages", "حذف رسائل العضو المحذوف"), value: value, keyPath: \.deleteRemovedMemberMessages)
        case let .showMessageId(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Show Message ID", "إظهار معرّف الرسالة"), value: value, keyPath: \.showMessageId)
        case let .hidePrivateActivityStatus(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Activity in Private Chats", "إخفاء مؤشر النشاط في المحادثات الخاصة"), value: value, keyPath: \.hidePrivateActivityStatus)
        case let .hideChannelBottomPanel(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Channel Bottom Panel", "إخفاء الشريط السفلي في القنوات"), value: value, keyPath: \.hideChannelBottomPanel)
        case let .hideVoiceRecordButton(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Hide Voice Record Button", "إخفاء زر التسجيل الصوتي"), value: value, keyPath: \.hideVoiceRecordButton)
        case .exportChat:
            // URGRAM (build 46, D): the export that used to live on
            // the profile info card, now behind a chat picker.
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Export Chat to File", "تصدير محادثة إلى ملف"), label: "", sectionId: self.section, style: .blocks, action: {
                arguments.exportChat()
            })
        case .mediaHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Media and Downloads", "الوسائط والتنزيلات"), sectionId: self.section)
        case let .defaultHDPhotos(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Send Photos in HD by Default", "إرسال الصور بجودة HD افتراضيًا"), value: value, keyPath: \.defaultHDPhotos)
        case let .downloadBoost(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Download Boost", "تسريع التنزيل"), value: value, keyPath: \.downloadBoost)
        case let .stickerSize(value):
            // URGRAM (build 41, D4): a real slider row — the tree's own
            // slider item (UrgramStudioSliderItem, built for the Studio
            // color editor; this tree has no ItemListSliderItem). The
            // slider's 0...1 range maps to 50...150 percent.
            return UrgramStudioSliderItem(systemStyle: .glass, theme: presentationData.theme, title: urgramText(presentationData, "Sticker Size", "حجم الملصقات") + " — \(value)%", value: CGFloat(value - 50) / 100.0, sectionId: self.section, updated: { newValue in
                let percent = Int32(50 + (newValue * 100.0).rounded())
                UrgramSettingsStore.shared.update { settings in
                    settings.stickerSizePercent = min(150, max(50, percent))
                }
            })
        case let .recentStickerLimit(value):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Recent Stickers Limit", "حدّ الملصقات الأخيرة"), label: "\(value)", sectionId: self.section, style: .blocks, action: {
                arguments.cycleRecentStickerLimit()
            })
        case let .showMediaMetadata(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Show Media Metadata", "إظهار بيانات الوسائط"), value: value, keyPath: \.showMediaMetadata)
        case .callsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Calls", "المكالمات"), sectionId: self.section)
        case let .callConfirmation(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Confirm Before Calling", "التأكيد قبل الاتصال"), value: value, keyPath: \.callConfirmation)
        case let .forceTcpCalls(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Force TCP for Calls", "فرض TCP للمكالمات"), value: value, keyPath: \.forceTcpCalls)
        case .translationHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Translation", "الترجمة"), sectionId: self.section)
        case let .translateChats(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Translate Whole Chats", "ترجمة المحادثات كاملة"), value: value, keyPath: \.translateChats)
        case let .translationProvider(value):
            let label: String
            switch value {
            case 1:
                label = "Telegram"
            case 2:
                label = urgramText(presentationData, "On-Device", "على الجهاز")
            default:
                label = urgramText(presentationData, "Automatic", "تلقائي")
            }
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Translation Provider", "محرّك الترجمة"), label: label, sectionId: self.section, style: .blocks, action: {
                arguments.cycleTranslationProvider()
            })
        case let .keepFormattingWhenTranslating(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Keep Formatting When Translating", "الحفاظ على التنسيق عند الترجمة"), value: value, keyPath: \.keepFormattingWhenTranslating)
        case let .translateBeforeSend(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Translate Messages Before Sending", "ترجمة الرسائل قبل الإرسال"), value: value, keyPath: \.translateBeforeSend)
        case .fontHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Font", "الخط"), sectionId: self.section)
        case let .fontChoice(label):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "App Font", "خط التطبيق"), label: label, sectionId: self.section, style: .blocks, action: {
                arguments.openFonts()
            })
        case .proxyHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Network", "الشبكة"), sectionId: self.section)
        case .proxies:
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Proxies", "البروكسيات"), label: "", sectionId: self.section, style: .blocks, action: {
                arguments.openProxies()
            })
        case .actionsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Utilities", "أدوات"), sectionId: self.section)
        case .markAllRead:
            return ItemListActionItem(presentationData: presentationData, title: urgramText(presentationData, "Mark All Chats as Read", "تعليم كل المحادثات كمقروءة"), kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.markAllChatsAsRead()
            })
        case let .accountInfo(id, datacenterId):
            return ItemListTextItem(presentationData: presentationData, text: .plain(urgramText(presentationData, "Your Telegram ID: \(id) • Datacenter: DC\(datacenterId)", "معرّف حسابك (ID): \(id) • مركز البيانات: DC\(datacenterId)")), sectionId: self.section)
        case .editionInfo:
            return ItemListTextItem(presentationData: presentationData, text: .plain(urgramText(presentationData, "Edition: Clean", "النسخة النظيفة")), sectionId: self.section)
        case let .showUserIdOnProfiles(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Show User ID on Profiles", "إظهار معرّف المستخدم في الملفات"), value: value, keyPath: \.showUserIdOnProfiles)
        case let .showDataCenterOnProfiles(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Show Data Center on Profiles", "إظهار مركز البيانات في الملفات"), value: value, keyPath: \.showDataCenterOnProfiles)
        case let .showGroupIdOnProfiles(value):
            return self.switchItem(presentationData: presentationData, arguments: arguments, title: urgramText(presentationData, "Show Group/Channel ID on Profiles", "إظهار معرّف المجموعة/القناة في الملفات"), value: value, keyPath: \.showGroupIdOnProfiles)
        case .resetAllSettings:
            return ItemListActionItem(presentationData: presentationData, title: urgramText(presentationData, "Restore All Settings", "استرجاع كل الإعدادات"), kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.resetAllSettings()
            })
        }
    }
}

// URGRAM (build 46, D): chat export — the SAME routine that lived
// in PeerInfoProfileItems behind the profile's «تصدير إلى ملف
// (أورغرام)» row until this build. The user ordered both profile
// rows (export + hide/unhide) off the profile card and into this
// page; the routine moved here with its only remaining caller.
// Pages through the engine's verified in-chat search (empty query,
// .peer location — the same call the admin tools use to enumerate
// a peer's messages), newest-first pages continued via the
// returned SearchMessagesState, and writes the most recent
// messages to a plain-text file, shared via the activity sheet.
private func urgramExportRecentMessages(context: AccountContext, peerId: PeerId, state: SearchMessagesState?, accumulated: [Message], limit: Int) -> Signal<[Message], NoError> {
    return context.engine.messages.searchMessages(location: .peer(peerId: peerId, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil), query: "", state: state, limit: 100)
    |> mapToSignal { result -> Signal<[Message], NoError> in
        let (searchResult, nextState) = result
        var messages = accumulated
        messages.append(contentsOf: searchResult.messages)
        if searchResult.completed || searchResult.messages.isEmpty || messages.count >= limit {
            return .single(messages)
        }
        return urgramExportRecentMessages(context: context, peerId: peerId, state: nextState, accumulated: messages, limit: limit)
    }
}

private func urgramExportChat(context: AccountContext, peerId: PeerId, peerTitle: String, present: @escaping (UIViewController) -> Void) {
    let limit = 1000
    let _ = (urgramExportRecentMessages(context: context, peerId: peerId, state: nil, accumulated: [], limit: limit)
    |> deliverOnMainQueue).start(next: { fetched in
        let messages = Array(fetched.prefix(limit)).sorted(by: { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp < rhs.timestamp
            }
            return lhs.id.id < rhs.id.id
        })
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines: [String] = []
        lines.append("Urgram Chat Export")
        if !peerTitle.isEmpty {
            lines.append("Chat: \(peerTitle)")
        }
        lines.append("Exported: \(dateFormatter.string(from: Date()))")
        lines.append("Messages: \(messages.count) (most recent)")
        lines.append("---")
        for message in messages {
            var body = message.text
            if body.isEmpty {
                for media in message.media {
                    if media is TelegramMediaImage {
                        body = "[photo]"
                        break
                    } else if let file = media as? TelegramMediaFile {
                        if file.mimeType.hasPrefix("video/") {
                            body = "[video]"
                        } else if file.mimeType.hasPrefix("audio/") {
                            body = "[audio]"
                        } else {
                            body = "[file]"
                        }
                        break
                    } else if media is TelegramMediaPoll {
                        body = "[poll]"
                        break
                    } else if media is TelegramMediaAction {
                        body = "[service]"
                        break
                    }
                }
                if body.isEmpty {
                    body = "[media]"
                }
            }
            let date = dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(message.timestamp)))
            let author = urgramExportPeerName(message.author)
            if author.isEmpty {
                lines.append("[\(date)] \(body)")
            } else {
                lines.append("[\(date)] \(author): \(body)")
            }
        }
        let text = lines.joined(separator: "\n")
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("urgram-export-\(peerId.toInt64()).txt")
        guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else {
            return
        }
        // The profile version presented from the profile controller
        // and anchored the popover itself; here the settings page's
        // presentImpl applies the same popover anchoring.
        let activityController = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        present(activityController)
    })
}

private func urgramExportPeerName(_ peer: Peer?) -> String {
    guard let peer = peer else {
        return ""
    }
    if let user = peer as? TelegramUser {
        var name = user.firstName ?? ""
        if let lastName = user.lastName, !lastName.isEmpty {
            if !name.isEmpty {
                name += " "
            }
            name += lastName
        }
        if name.isEmpty {
            name = user.username ?? ""
        }
        return name
    } else if let channel = peer as? TelegramChannel {
        return channel.title
    } else if let group = peer as? TelegramGroup {
        return group.title
    } else if let community = peer as? TelegramCommunity {
        return community.title
    }
    return ""
}

// URGRAM (2026-12-31): one account circle — soft accent disc with
// the account's symbol centred on it.
private func urgramSignatureCircleImage(symbol: String, diameter: CGFloat, fillColor: UIColor, iconColor: UIColor) -> UIImage? {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: diameter, height: diameter))
    return renderer.image { context in
        fillColor.setFill()
        context.cgContext.fillEllipse(in: CGRect(x: 0.0, y: 0.0, width: diameter, height: diameter))
        if let icon = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19.0, weight: .semibold))?.withTintColor(iconColor, renderingMode: .alwaysOriginal) {
            let iconSize = icon.size
            icon.draw(in: CGRect(x: (diameter - iconSize.width) / 2.0, y: (diameter - iconSize.height) / 2.0, width: iconSize.width, height: iconSize.height))
        }
    }
}

// URGRAM (build 46): the developer-signature item — one card, the
// name CENTRED with «المطوّر» CENTRED directly under it (the user's
// picked mock variant). Modelled on UrgramBannerPreviewItem's blocks
// machinery (background / stripes / corner mask over
// itemListNeighborsGroupedInsets); the text is a Display TextNode
// laid out with .center alignment across the full card content
// width, both paragraphs carrying a centred paragraph style — the
// two mechanisms agree, so neither line can drift off-centre the
// way the .natural ItemListMultilineTextItem did.
private struct UrgramSignatureLink {
    let symbol: String
    let label: String
    let action: () -> Void
}

private final class UrgramSignatureItem: ListViewItem, ItemListItem {
    let presentationData: ItemListPresentationData
    let name: String
    let subtitle: String
    let links: [UrgramSignatureLink]
    let sectionId: ItemListSectionId

    init(presentationData: ItemListPresentationData, name: String, subtitle: String, links: [UrgramSignatureLink], sectionId: ItemListSectionId) {
        self.presentationData = presentationData
        self.name = name
        self.subtitle = subtitle
        self.links = links
        self.sectionId = sectionId
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = UrgramSignatureItemNode()
            let (layout, apply) = node.asyncLayout()(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))

            node.contentSize = layout.contentSize
            node.insets = layout.insets

            Queue.mainQueue().async {
                completion(node, {
                    return (nil, { _ in apply() })
                })
            }
        }
    }

    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            if let nodeValue = node() as? UrgramSignatureItemNode {
                let makeLayout = nodeValue.asyncLayout()

                async {
                    let (layout, apply) = makeLayout(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))
                    Queue.mainQueue().async {
                        completion(layout, { _ in
                            apply()
                        })
                    }
                }
            }
        }
    }

    let selectable: Bool = false

    func selected(listView: ListView) {
    }
}

private final class UrgramSignatureItemNode: ListViewItemNode {
    private let backgroundNode: ASDisplayNode
    private let topStripeNode: ASDisplayNode
    private let bottomStripeNode: ASDisplayNode
    private let maskNode: ASImageNode
    private let textNode: TextNode
    private var circleNodes: [ASButtonNode] = []

    private var item: UrgramSignatureItem?

    @objc private func circleTapped(_ node: ASButtonNode) {
        guard let item = self.item, let index = self.circleNodes.firstIndex(where: { $0 === node }), index < item.links.count else {
            return
        }
        item.links[index].action()
    }

    init() {
        self.backgroundNode = ASDisplayNode()
        self.backgroundNode.isLayerBacked = true

        self.topStripeNode = ASDisplayNode()
        self.topStripeNode.isLayerBacked = true

        self.bottomStripeNode = ASDisplayNode()
        self.bottomStripeNode.isLayerBacked = true

        self.maskNode = ASImageNode()
        self.textNode = TextNode()

        super.init(layerBacked: false)

        self.addSubnode(self.textNode)
    }

    func asyncLayout() -> (_ item: UrgramSignatureItem, _ params: ListViewItemLayoutParams, _ neighbors: ItemListNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        let makeTextLayout = TextNode.asyncLayout(self.textNode)
        let currentItem = self.item

        return { [weak self] item, params, neighbors in
            let theme = item.presentationData.theme
            let fontSize = item.presentationData.fontSize.itemListBaseFontSize

            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.alignment = .center
            let string = NSMutableAttributedString()
            string.append(NSAttributedString(string: item.name, attributes: [.font: Font.semibold(fontSize), .foregroundColor: theme.list.itemPrimaryTextColor, .paragraphStyle: paragraphStyle]))
            string.append(NSAttributedString(string: "\n", attributes: [.font: Font.regular(fontSize), .paragraphStyle: paragraphStyle]))
            string.append(NSAttributedString(string: item.subtitle, attributes: [.font: Font.regular(fontSize), .foregroundColor: theme.list.itemSecondaryTextColor, .paragraphStyle: paragraphStyle]))

            // The text spans the FULL card content width and the
            // layout alignment is .center, so both lines centre on
            // the card itself — not on a start-aligned text block.
            let contentWidth = params.width - params.leftInset - params.rightInset
            let (textLayout, textApply) = makeTextLayout(TextNodeLayoutArguments(attributedString: string, backgroundColor: nil, maximumNumberOfLines: 0, truncationType: .end, constrainedSize: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude), alignment: .center, cutout: nil, insets: UIEdgeInsets()))

            let insets = itemListNeighborsGroupedInsets(neighbors, params)
            // Name + subtitle, then one centred row of circle icons.
            let contentSize = CGSize(width: params.width, height: textLayout.size.height + 22.0 + 56.0)
            let layout = ListViewItemNodeLayout(contentSize: contentSize, insets: insets)

            var updatedTheme: PresentationTheme?
            if currentItem?.presentationData.theme !== item.presentationData.theme {
                updatedTheme = item.presentationData.theme
            }

            return (layout, { [weak self] in
                if let strongSelf = self {
                    strongSelf.item = item

                    if let _ = updatedTheme {
                        strongSelf.topStripeNode.backgroundColor = theme.list.itemBlocksSeparatorColor
                        strongSelf.bottomStripeNode.backgroundColor = theme.list.itemBlocksSeparatorColor
                        strongSelf.backgroundNode.backgroundColor = theme.list.itemBlocksBackgroundColor
                    }

                    let _ = textApply()

                    if strongSelf.backgroundNode.supernode == nil {
                        strongSelf.insertSubnode(strongSelf.backgroundNode, at: 0)
                    }
                    if strongSelf.topStripeNode.supernode == nil {
                        strongSelf.insertSubnode(strongSelf.topStripeNode, at: 1)
                    }
                    if strongSelf.bottomStripeNode.supernode == nil {
                        strongSelf.insertSubnode(strongSelf.bottomStripeNode, at: 2)
                    }
                    if strongSelf.maskNode.supernode == nil {
                        strongSelf.insertSubnode(strongSelf.maskNode, at: 3)
                    }
                    let separatorHeight = UIScreenPixel
                    let hasCorners = itemListHasRoundedBlockLayout(params)
                    var hasTopCorners = false
                    var hasBottomCorners = false
                    switch neighbors.top {
                    case .sameSection(false):
                        strongSelf.topStripeNode.isHidden = true
                    default:
                        hasTopCorners = true
                        strongSelf.topStripeNode.isHidden = hasCorners
                    }
                    switch neighbors.bottom {
                    case .sameSection(false):
                        strongSelf.bottomStripeNode.isHidden = false
                    default:
                        hasBottomCorners = true
                        strongSelf.bottomStripeNode.isHidden = hasCorners
                    }

                    strongSelf.maskNode.image = hasCorners ? PresentationResourcesItemList.cornersImage(theme, top: hasTopCorners, bottom: hasBottomCorners, glass: false) : nil

                    strongSelf.backgroundNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: contentSize.height + min(insets.top, separatorHeight) + min(insets.bottom, separatorHeight)))
                    strongSelf.maskNode.frame = strongSelf.backgroundNode.frame.inset(by: UIEdgeInsets(top: 0.0, left: params.leftInset, bottom: 0.0, right: params.rightInset))
                    strongSelf.topStripeNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: separatorHeight))
                    strongSelf.bottomStripeNode.frame = CGRect(origin: CGPoint(x: 0.0, y: contentSize.height - separatorHeight), size: CGSize(width: params.width, height: separatorHeight))

                    strongSelf.textNode.frame = CGRect(origin: CGPoint(x: params.leftInset, y: 11.0), size: CGSize(width: contentWidth, height: textLayout.size.height))

                    while strongSelf.circleNodes.count < item.links.count {
                        let circleNode = ASButtonNode()
                        circleNode.displaysAsynchronously = false
                        circleNode.addTarget(strongSelf, action: #selector(strongSelf.circleTapped(_:)), forControlEvents: .touchUpInside)
                        strongSelf.addSubnode(circleNode)
                        strongSelf.circleNodes.append(circleNode)
                    }
                    let diameter: CGFloat = 44.0
                    let spacing: CGFloat = 14.0
                    let rowWidth = CGFloat(item.links.count) * diameter + CGFloat(max(0, item.links.count - 1)) * spacing
                    let rowX = params.leftInset + (contentWidth - rowWidth) / 2.0
                    let rowY = 11.0 + textLayout.size.height + 12.0
                    for (index, circleNode) in strongSelf.circleNodes.enumerated() {
                        if index < item.links.count {
                            let link = item.links[index]
                            circleNode.isHidden = false
                            circleNode.accessibilityLabel = link.label
                            circleNode.frame = CGRect(x: rowX + CGFloat(index) * (diameter + spacing), y: rowY, width: diameter, height: diameter)
                            circleNode.setImage(urgramSignatureCircleImage(symbol: link.symbol, diameter: diameter, fillColor: theme.list.itemAccentColor.withAlphaComponent(0.16), iconColor: theme.list.itemAccentColor), for: .normal)
                        } else {
                            circleNode.isHidden = true
                        }
                    }
                }
            })
        }
    }

    override func animateInsertion(_ currentTimestamp: Double, duration: Double, options: ListViewItemAnimationOptions) {
        self.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.4)
    }

    override func animateRemoved(_ currentTimestamp: Double, duration: Double) {
        self.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.15, removeOnCompletion: false)
    }
}

private func urgramSettingsControllerEntries(settings: UrgramSettings, isArabic: Bool, accountId: Int64, datacenterId: Int32, identityEntries: [UrgramIdentityControllerEntry], studioEntries: [UrgramStudioControllerEntry], archiveHidden: Bool, chatListFilters: [ChatListFilter]) -> [UrgramSettingsControllerEntry] {
    var entries: [UrgramSettingsControllerEntry] = []

    // URGRAM (build 20, Clean Edition): in the clean edition the bypass
    // sections/rows and every stored-but-unwired (dead) toggle are omitted
    // entirely; the full edition shows everything as before.
    // (build 40: the keyword filters are wired now — they moved OUT of
    // the dead set and show in both editions, in Chats.)
    let isClean = UrgramEdition.isClean

    // URGRAM (build 39, unified page): (a) developer signature.
    // (build 40: header card — name, subtitle, channel row.)
    // (build 43: ONE card, no header item above it.)
    // (build 45: name + «المطوّر» merged into the single .signature
    // entry — see the enum note.)
    entries.append(.signature)
    entries.append(.aboutDeveloper)

    // URGRAM: one tidy row into the dedicated Design page (preview +
    // all design controls live there). Quick toggles were removed at
    // the user's order; each feature lives in its own section below.
    entries.append(.designHeader)

    // Navigation-bar tabs: own section near the top so deleting
    // Profile / Activity / Calls is findable (user, 2026-12-31).
    entries.append(.navHeader)
    entries.append(.navShowCalls(settings.navShowCalls))
    entries.append(.navShowActivity(settings.navShowActivity))
    entries.append(.navShowProfile(settings.navShowProfile))
    entries.append(.navFooter)

    // (b) banner + identity — the full editor, inline (clean-legal,
    // shown in both editions).
    for entry in identityEntries {
        entries.append(.identity(entry))
    }

    // (c) appearance — the Studio, inline. Its home/ambience entries
    // are NOT taken from the studio builder: those features live in
    // the native (d)/(e) sections below, so hideStoriesBar and the
    // snow controls each appear exactly once on this page.
    // URGRAM: the old Studio design sections (preview, ready designs,
    // texts, links, bubbles, background, my designs) were removed at
    // the user's order — the Design page replaces them.
    _ = studioEntries

    // (d) main interface — hideStoriesBar's single home is here now.
    entries.append(.homeHeader)
    entries.append(.homeHideStoriesBar(settings.hideStoriesBar))
    entries.append(.homeHideEdit(settings.homeHideEditButton))
    entries.append(.homeHideCompose(settings.homeHideComposeButton))
    entries.append(.homeHideStory(settings.homeHideStoryButton))
    entries.append(.homeArchiveHidden(archiveHidden))
    entries.append(.openArchiveOnPull(settings.openArchiveOnPull))
    // URGRAM (build 43): chat-list display rows (both editions).
    entries.append(.threeLineChatPreview(settings.threeLineChatPreview))
    entries.append(.compactChatListLayout(settings.compactChatListLayout))
    entries.append(.hideSavedMessagesRow(settings.hideSavedMessagesRow))
    entries.append(.hideFolderUnreadCounts(settings.hideFolderUnreadCounts))
    entries.append(.disableGalleryCamera(settings.disableGalleryCamera))
    entries.append(.disableCameraPreview(settings.disableCameraPreview))
    // URGRAM (2026-12-31): moved from the Design page (see enum note).
    entries.append(.largeProfileAvatar(settings.largeProfileAvatar))
    entries.append(.hideSettingsSearchButton(settings.hideSettingsSearchButton))
    entries.append(.homeHideProxy(settings.hideProxyButton))
    entries.append(.hideOnlineMarker(settings.hideOnlineMarker))
    entries.append(.hideChatUnreadBadges(settings.hideChatUnreadBadges))
    entries.append(.hideMuteIcon(settings.hideMuteIcon))
    entries.append(.hidePinnedChatIcon(settings.hidePinnedChatIcon))
    entries.append(.hideMessageTime(settings.hideMessageTime))

    // (e) ambience — snow controls (the engine itself is unchanged).
    entries.append(.ambienceHeader)
    entries.append(.snowEnabled(settings.snowEnabled))
    entries.append(.snowIntensity(settings.snowIntensity))

    if !isClean {
        entries.append(.ghostHeader)
        entries.append(.ghostHideRead(settings.ghostHideRead))
        entries.append(.ghostHideTyping(settings.ghostHideTyping))
        entries.append(.ghostHideOnline(settings.ghostHideOnline))
        entries.append(.ghostHideStoryViews(settings.ghostHideStoryViews))
    }

    entries.append(.privacyHeader)
    if !isClean {
        entries.append(.secretChatScreenshotSilent(settings.secretChatScreenshotSilent))
    }
    entries.append(.hidePhoneInProfile(settings.hidePhoneInProfile))

    entries.append(.contentHeader)
    if !isClean {
        entries.append(.saveRestrictedBypass(settings.saveRestrictedBypass))
        entries.append(.keepDeletedMessages(settings.keepDeletedMessages))
        entries.append(.keepEditedMessages(settings.keepEditedMessages))
        entries.append(.openArchive)
    }
    entries.append(.openBookmarks)
    if !isClean {
        entries.append(.hideSponsored(settings.hideSponsored))
    }
    entries.append(.hideChannelForwardButton(settings.hideChannelForwardButton))

    // URGRAM (build 40): chats — the keyword filters are wired now and
    // shown in BOTH editions; templates / hidden chats / auto-archive
    // moved down to Utilities.
    // in this section: its bottom-tabs wiring was assessed and skipped
    // (see the build-40 report — the folder tabs live inside the
    // navigation-bar component; there is no bottom slot to gate).
    entries.append(.chatsHeader)
    entries.append(.disableStories(settings.disableStories))
    entries.append(.doubleTapEditOwnMessages(settings.doubleTapEditOwnMessages))
    entries.append(.mentionAll(settings.mentionAll))
    entries.append(.autoReplyEnabled(settings.autoReplyEnabled))
    entries.append(.autoReplyTemplate(settings.autoReplyText))
    if !isClean {
    }
    entries.append(.keywordFiltersEnabled(settings.keywordFiltersEnabled))
    if settings.keywordFiltersEnabled || !settings.keywordFilters.isEmpty {
        for (index, keyword) in settings.keywordFilters.prefix(20).enumerated() {
            entries.append(.keywordFilter(index, keyword))
        }
        entries.append(.addKeywordFilter)
    }
    // URGRAM (build 43): the startup-folder row's label resolves the
    // stored filter id against the live folder list; a stale id (the
    // folder was deleted) reads as Off, matching the consumer.
    let startupFolderLabel: String
    if settings.startupFolderId == 0 {
        startupFolderLabel = isArabic ? "إيقاف" : "Off"
    } else if let title = chatListFilters.compactMap({ filter -> String? in
        if case let .filter(id, title, _, _) = filter, id == settings.startupFolderId {
            return title.text
        }
        return nil
    }).first {
        startupFolderLabel = title
    } else {
        startupFolderLabel = isArabic ? "إيقاف" : "Off"
    }
    entries.append(.startupFolder(settings.startupFolderId, startupFolderLabel))
    entries.append(.deleteRemovedMemberMessages(settings.deleteRemovedMemberMessages))
    // URGRAM (build 41): message-display rows (both editions).
    entries.append(.showSecondsInTimestamps(settings.showSecondsInTimestamps))
    entries.append(.showOriginalForwardTime(settings.showOriginalForwardTime))
    entries.append(.hideReactions(settings.hideReactions))
    entries.append(.hideEditedLabel(settings.hideEditedLabel))
    entries.append(.hideViewCount(settings.hideViewCount))
    entries.append(.confirmBeforeUnpin(settings.confirmBeforeUnpin))
    entries.append(.disableSwipeToNextChannel(settings.disableSwipeToNextChannel))
    // URGRAM (build 43): message-behaviour rows (both editions).
    entries.append(.showMessageId(settings.showMessageId))
    entries.append(.hidePrivateActivityStatus(settings.hidePrivateActivityStatus))
    entries.append(.hideChannelBottomPanel(settings.hideChannelBottomPanel))
    entries.append(.hideVoiceRecordButton(settings.hideVoiceRecordButton))
    // URGRAM (build 46, D): export chat to file (both editions —
    // the profile row it replaces was shown in both too).
    entries.append(.exportChat)

    entries.append(.mediaHeader)
    entries.append(.defaultHDPhotos(settings.defaultHDPhotos))
    if !isClean {
        entries.append(.downloadBoost(settings.downloadBoost))
    entries.append(.downloadBoostStrength(settings.downloadBoostStrength))
    }
    entries.append(.stickerSize(settings.stickerSizePercent))
    // URGRAM (build 43): media rows (both editions).
    entries.append(.recentStickerLimit(settings.recentStickerLimit))
    entries.append(.showMediaMetadata(settings.showMediaMetadata))

    entries.append(.callsHeader)
    entries.append(.callConfirmation(settings.callConfirmation))
    entries.append(.forceTcpCalls(settings.forceTcpCalls))

    entries.append(.translationHeader)
    entries.append(.translateChats(settings.translateChats))
    if !isClean {
    }
    // URGRAM (build 43): translation-engine rows (both editions).
    entries.append(.translationProvider(settings.translationProvider))
    entries.append(.keepFormattingWhenTranslating(settings.keepFormattingWhenTranslating))
    entries.append(.translateBeforeSend(settings.translateBeforeSend))

    entries.append(.fontHeader)
    entries.append(.fontChoice(urgramFontChoiceLabel(settings, isArabic: isArabic)))

    entries.append(.proxyHeader)
    entries.append(.proxies)

    // URGRAM (build 40): utilities — mark-all-read, templates, hidden
    // chats, auto-archive, then the account/edition rows.
    entries.append(.actionsHeader)
    entries.append(.markAllRead)
    entries.append(.openTemplates(settings.replyTemplates.count))
    entries.append(.openHiddenChats(settings.hiddenPeerIds.count))
    entries.append(.autoArchive(settings.autoArchiveInactiveDays))
    entries.append(.accountInfo(accountId, datacenterId))
    if isClean {
        entries.append(.editionInfo)
    }
    // URGRAM (build 43): profile-info rows (both editions).
    entries.append(.showUserIdOnProfiles(settings.showUserIdOnProfiles))
    entries.append(.showDataCenterOnProfiles(settings.showDataCenterOnProfiles))
    entries.append(.showGroupIdOnProfiles(settings.showGroupIdOnProfiles))
    entries.append(.resetAllSettings)

    return entries
}

// URGRAM (font family names stay in Latin as proper names; only the
// System/Custom labels follow the app language.)
func urgramFontChoiceLabel(_ settings: UrgramSettings, isArabic: Bool) -> String {
    switch settings.fontChoice {
    case "tajawal":
        return "Tajawal"
    case "cairo":
        return "Cairo"
    case "plexArabic":
        return "IBM Plex Sans Arabic"
    case "custom":
        return settings.customFontName ?? (isArabic ? "مخصص" : "Custom")
    default:
        return isArabic ? "النظام" : "System"
    }
}

public func urgramSettingsController(context: AccountContext) -> ViewController {
    var pushImpl: ((ViewController) -> Void)?
    var presentImpl: ((UIViewController) -> Void)?

    let arguments = UrgramSettingsControllerArguments(
        update: { keyPath, value in
            UrgramSettingsStore.shared.update { settings in
                settings[keyPath: keyPath] = value
            }
            // URGRAM (item 5): the Translate Chats toggle drives Telegram's
            // own translation settings so the feature actually engages.
            if keyPath == \UrgramSettings.translateChats {
                let _ = updateTranslationSettingsInteractively(accountManager: context.sharedContext.accountManager, { current in
                    var updated = current
                    updated.showTranslate = value
                    updated.translateChats = value
                    return updated
                }).startStandalone()
            }
            // URGRAM (item 17): Force TCP mirrors into the experimental
            // settings flag the call stack actually reads.
            if keyPath == \UrgramSettings.forceTcpCalls {
                let _ = updateExperimentalUISettingsInteractively(accountManager: context.sharedContext.accountManager, { current in
                    var updated = current
                    updated.enableVoipTcp = value
                    return updated
                }).startStandalone()
            }
            // URGRAM (item 21): the media picker's HD-photo default is kept
            // in this legacy defaults key (TGMediaAssetsController); writing
            // it makes new photo sends start in HD.
            // URGRAM (XGram design): turning the design off restores the
            // stock appearance so flag and theme never desync.
            if keyPath == \UrgramSettings.xgramDesignEnabled && !value {
                urgramStudioResetAppearance(context: context)
            }
            if keyPath == \UrgramSettings.defaultHDPhotos {
                UserDefaults.standard.set(value, forKey: "TG_photoHighQuality_v0")
            }
        },
        openFonts: {
            pushImpl?(urgramFontSettingsController(context: context))
        },
        openProxies: {
            pushImpl?(urgramProxySettingsController(context: context))
        },
        openArchive: {
            pushImpl?(urgramArchiveController(context: context))
        },
        openBookmarks: {
            pushImpl?(urgramBookmarksController(context: context))
        },
        openTemplates: {
            pushImpl?(urgramTemplatesSettingsController(context: context))
        },
        openHiddenChats: {
            // URGRAM (hidden chats): Face ID / device-passcode gate before
            // the hidden-chats list is shown. If the device has no passcode
            // or biometrics configured there is nothing to gate with, so the
            // list opens directly.
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let laContext = LAContext()
            var laError: NSError?
            if laContext.canEvaluatePolicy(.deviceOwnerAuthentication, error: &laError) {
                laContext.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: isArabic ? "عرض المحادثات المخفية" : "View hidden chats") { success, _ in
                    Queue.mainQueue().async {
                        if success {
                            pushImpl?(urgramHiddenChatsController(context: context))
                        }
                    }
                }
            } else {
                pushImpl?(urgramHiddenChatsController(context: context))
            }
        },
        openChannel: {
            // URGRAM (build 39): developer channel link — opens the
            // channel; there is deliberately NO join gate in this build.
            context.sharedContext.applicationBindings.openUrl("https://t.me/ipafilesfor")
        },
        openUrl: { url in
            context.sharedContext.applicationBindings.openUrl(url)
        },
        pickAutoReplyTemplate: {
            // URGRAM (auto-reply): the reply text is picked from the
            // quick-reply templates, so there is one place to edit phrases.
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let templates = UrgramSettingsStore.shared.current.replyTemplates
            if templates.isEmpty {
                let alert = UIAlertController(title: isArabic ? "الرد التلقائي" : "Auto-Reply", message: isArabic ? "أضف عبارات أولًا من «ردود سريعة» في الأعلى، ثم اختر واحدة هنا." : "Add phrases under Quick Replies above first, then pick one here.", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: presentationData.strings.Common_OK, style: .default))
                presentImpl?(alert)
                return
            }
            let sheet = UIAlertController(title: isArabic ? "رسالة الرد التلقائي" : "Auto-Reply Message", message: nil, preferredStyle: .actionSheet)
            for template in templates {
                sheet.addAction(UIAlertAction(title: String(template.prefix(60)), style: .default, handler: { _ in
                    UrgramSettingsStore.shared.update { settings in
                        settings.autoReplyText = template
                    }
                }))
            }
            sheet.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel))
            presentImpl?(sheet)
        },
        cycleAutoArchive: {
            UrgramSettingsStore.shared.update { settings in
                switch settings.autoArchiveInactiveDays {
                case 30:
                    settings.autoArchiveInactiveDays = 90
                case 90:
                    settings.autoArchiveInactiveDays = 0
                default:
                    settings.autoArchiveInactiveDays = 30
                }
            }
        },
        markAllChatsAsRead: {
            // URGRAM (build 20 fix): upstream's engine markAllChatsAsRead()
            // only cleared chats the user had manually marked unread; the
            // interactive variant (the one Telegram's own UI uses) walks
            // every unread chat in the root list.
            let _ = (context.engine.messages.markAllChatsAsReadInteractively(items: [(groupId: .root, filterPredicate: nil)])
            |> deliverOnMainQueue).startStandalone()
        },
        keywordFilterAction: { index in
            // URGRAM (build 40): tap a keyword row → delete sheet (the
            // identity editor's link-row pattern, kept minimal).
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let keywords = UrgramSettingsStore.shared.current.keywordFilters
            guard index < keywords.count else {
                return
            }
            let sheet = UIAlertController(title: keywords[index], message: nil, preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(title: isArabic ? "حذف" : "Delete", style: .destructive, handler: { _ in
                UrgramSettingsStore.shared.update { settings in
                    if index < settings.keywordFilters.count {
                        settings.keywordFilters.remove(at: index)
                    }
                }
            }))
            sheet.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel))
            presentImpl?(sheet)
        },
        addKeywordFilter: {
            // URGRAM (build 40): add via alert prompt (the identity
            // editor's add-link pattern). The list is capped at 20 —
            // the chats block reserves stableIds 28...47 for keyword
            // rows, and the builder renders at most 20.
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            if UrgramSettingsStore.shared.current.keywordFilters.count >= 20 {
                let alert = UIAlertController(title: isArabic ? "فلاتر الكلمات" : "Keyword Filters", message: isArabic ? "وصلت إلى الحد الأقصى (20 كلمة)." : "You reached the maximum (20 keywords).", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: presentationData.strings.Common_OK, style: .default))
                presentImpl?(alert)
                return
            }
            let alert = UIAlertController(title: isArabic ? "إضافة كلمة" : "Add Keyword", message: isArabic ? "أي محادثة يحتوي اسمها على هذه الكلمة ستُخفى من القائمة." : "Any chat whose name contains this word will be hidden from the list.", preferredStyle: .alert)
            alert.addTextField(configurationHandler: { textField in
                textField.placeholder = isArabic ? "الكلمة" : "Keyword"
                textField.autocorrectionType = .no
                textField.autocapitalizationType = .none
            })
            alert.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel))
            alert.addAction(UIAlertAction(title: isArabic ? "حفظ" : "Save", style: .default, handler: { _ in
                let value = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !value.isEmpty {
                    UrgramSettingsStore.shared.update { settings in
                        if settings.keywordFilters.count < 20 && !settings.keywordFilters.contains(where: { $0.lowercased() == value.lowercased() }) {
                            settings.keywordFilters.append(value)
                        }
                    }
                }
            }))
            presentImpl?(alert)
        },
        cycleSnowIntensity: {
            // URGRAM (build 41, A1): cycle 0 → 1 → 2 → 0 through the
            // standard store update; the settings signal rebuilds this
            // page (the row label follows the stored value) and drives
            // the snow overlay, which reconfigures live.
            UrgramSettingsStore.shared.update { settings in
                settings.snowIntensity = (settings.snowIntensity + 1) % 3
            }
        },
        pickStartupFolder: {
            // URGRAM (build 43): pick from the live folder list
            // (engine updatedChatListFilters, one shot); Off clears.
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let _ = (context.engine.peers.updatedChatListFilters()
            |> take(1)
            |> deliverOnMainQueue).start(next: { filters in
                let sheet = UIAlertController(title: isArabic ? "فتح مجلد عند بدء التشغيل" : "Open Folder on Startup", message: nil, preferredStyle: .actionSheet)
                sheet.addAction(UIAlertAction(title: isArabic ? "إيقاف" : "Off", style: .default, handler: { _ in
                    UrgramSettingsStore.shared.update { settings in
                        settings.startupFolderId = 0
                    }
                }))
                for filter in filters {
                    if case let .filter(id, title, _, _) = filter {
                        sheet.addAction(UIAlertAction(title: title.text, style: .default, handler: { _ in
                            UrgramSettingsStore.shared.update { settings in
                                settings.startupFolderId = id
                            }
                        }))
                    }
                }
                sheet.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel))
                presentImpl?(sheet)
            })
        },
        cycleRecentStickerLimit: {
            // URGRAM (build 43): cycle the recent-stickers cap through
            // sensible values; 20 is upstream's hardcoded default.
            let values: [Int32] = [10, 20, 30, 50, 100]
            UrgramSettingsStore.shared.update { settings in
                if let index = values.firstIndex(of: settings.recentStickerLimit) {
                    settings.recentStickerLimit = values[(index + 1) % values.count]
                } else {
                    settings.recentStickerLimit = 20
                }
            }
        },
        cycleTranslationProvider: {
            // URGRAM (build 43): 0 automatic → 1 Telegram server →
            // 2 on-device → 0. Both engines are the tree's existing
            // non-AI ones (see ChatTranslation).
            UrgramSettingsStore.shared.update { settings in
                settings.translationProvider = (settings.translationProvider + 1) % 3
            }
        },
        exportChat: {
            // URGRAM (build 46, D): pick a chat with the tree's
            // standard peer-selection controller, then run the same
            // export routine the profile row used (moved into this
            // file). Secret chats are excluded by the picker filter,
            // exactly as the profile row excluded them by
            // construction; the share sheet is presented through
            // this page's presentImpl (same popover anchoring the
            // profile version applied by hand).
            let picker = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(context: context, filter: [.excludeDisabled, .excludeSecretChats]))
            picker.peerSelected = { [weak picker] peer, _ in
                picker?.dismiss()
                let presentationData = context.sharedContext.currentPresentationData.with { $0 }
                let title = peer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
                urgramExportChat(context: context, peerId: peer.id, peerTitle: title, present: { vc in
                    presentImpl?(vc)
                })
            }
            pushImpl?(picker)
        },
        openDesign: {
            pushImpl?(urgramDesignController(context: context))
        },
        resetAllSettings: {
            // URGRAM (2026-12-31): restore ALL Urgram settings to
            // their defaults, behind a confirmation. User-created
            // content is NOT a setting and survives: saved designs,
            // quick-reply templates, hidden chats, the identity
            // draft (bio/links), keyword filters, the auto-reply
            // text and the imported custom font. Every toggle,
            // choice and value returns to UrgramSettings
            // .defaultSettings, and the side effects some toggles
            // mirror outside the store (Telegram translation
            // settings, the VoIP TCP experimental flag, the HD-photo
            // defaults key) are reset with them so nothing stays
            // switched on behind a default-looking page. The theme
            // is rebuilt so design defaults apply immediately.
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let alert = UIAlertController(title: isArabic ? "استرجاع كل الإعدادات" : "Restore All Settings", message: isArabic ? "ترجع كل إعدادات Urgram لوضعها الافتراضي. تصاميمك المحفوظة وردودك السريعة ومحادثاتك المخفية وهويتك تبقى مثل ما هي." : "All Urgram settings return to their defaults. Your saved designs, quick replies, hidden chats and identity stay as they are.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: isArabic ? "استرجاع" : "Restore", style: .destructive, handler: { _ in
                let current = UrgramSettingsStore.shared.current
                var restored = UrgramSettings.defaultSettings
                restored.studioDesigns = current.studioDesigns
                restored.replyTemplates = current.replyTemplates
                restored.hiddenPeerIds = current.hiddenPeerIds
                restored.identityBio = current.identityBio
                restored.identityLinks = current.identityLinks
                restored.keywordFilters = current.keywordFilters
                restored.autoReplyText = current.autoReplyText
                restored.customFontName = current.customFontName
                restored.customFontFileName = current.customFontFileName
                UrgramSettingsStore.shared.update { settings in
                    settings = restored
                }
                let _ = updateTranslationSettingsInteractively(accountManager: context.sharedContext.accountManager, { current in
                    var updated = current
                    updated.showTranslate = false
                    updated.translateChats = false
                    return updated
                }).startStandalone()
                let _ = updateExperimentalUISettingsInteractively(accountManager: context.sharedContext.accountManager, { current in
                    var updated = current
                    updated.enableVoipTcp = false
                    return updated
                }).startStandalone()
                UserDefaults.standard.set(false, forKey: "TG_photoHighQuality_v0")
                let _ = updatePresentationThemeSettingsInteractively(accountManager: context.sharedContext.accountManager, { $0 }).start()
            }))
            alert.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel))
            presentImpl?(alert)
        }
    )

    // URGRAM (build 39): the Studio and the identity editor are inline
    // on this page now. Their state objects are created once per page
    // opening (exactly as their standalone controllers were) and their
    // arguments are exposed to the wrapped entries through the page's
    // arguments object. Push/present forward to this controller.
    let studioInline = UrgramStudioInlineState(context: context, push: { vc in
        pushImpl?(vc)
    }, present: { vc in
        presentImpl?(vc)
    })
    let identityInline = UrgramIdentityInlineState(context: context, present: { vc in
        presentImpl?(vc)
    }, push: { vc in
        pushImpl?(vc)
    })
    arguments.studioArguments = studioInline.arguments
    arguments.identityArguments = identityInline.arguments

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        UrgramSettingsStore.shared.settingsSignal,
        studioInline.draftPromise.get(),
        studioInline.presentationThemeSettingsSignal,
        studioInline.archiveHiddenSignal,
        identityInline.versionSignal,
        context.engine.peers.updatedChatListFilters()
    )
    |> deliverOnMainQueue
    |> map { presentationData, settings, draft, themeSettings, archiveHidden, _, chatListFilters -> (ItemListControllerState, (ItemListNodeState, Any)) in
        // The studio's color editor reads the latest theme settings
        // from this atomic (its standalone signal used to swap it).
        let _ = studioInline.themeSettingsValue.swap(themeSettings)
        var presentationData = presentationData
        let updatedTheme = presentationData.theme.withModalBlocksBackground()
        presentationData = presentationData.withUpdated(theme: updatedTheme)

        let identityEntries = identityInline.entries(settings: settings, presentationData: ItemListPresentationData(presentationData))
        let studioEntries = studioInline.entries(presentationData: presentationData, settings: settings, draft: draft, themeSettings: themeSettings, archiveHidden: archiveHidden)

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text("Urgram"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: urgramSettingsControllerEntries(settings: settings, isArabic: presentationData.strings.primaryComponent.languageCode.hasPrefix("ar"), accountId: context.account.peerId.toInt64(), datacenterId: Int32(context.account.network.datacenterId), identityEntries: identityEntries, studioEntries: studioEntries, archiveHidden: archiveHidden, chatListFilters: chatListFilters), style: .blocks, animateChanges: true)

        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    pushImpl = { [weak controller] c in
        controller?.push(c)
    }
    presentImpl = { [weak controller] vc in
        guard let controller = controller else {
            return
        }
        if let popover = vc.popoverPresentationController {
            popover.sourceView = controller.view
            popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.maxY - 40.0, width: 0.0, height: 0.0)
            popover.permittedArrowDirections = []
        }
        controller.present(vc, animated: true)
    }
    return controller
}
