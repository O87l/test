import Foundation
import TelegramCore
import SwiftSignalKit

// URGRAM: settings model + store for all Urgram fork features.
// Storage follows the codebase's shared-data convention (same as
// TranslationSettings / ExperimentalUISettings): one Codable struct persisted
// through `AccountManager` shared data under
// `ApplicationSpecificSharedDataKeys.urgramSettings`, shared across accounts.
// `UrgramSettingsStore` is the single writer: it persists through shared data,
// keeps an in-memory value for synchronous readers, and mirrors the flags that
// gate TelegramCore operations into `UrgramFeatureHooks` (TelegramCore cannot
// import this module).
// URGRAM (build 20, Urgram Studio): one saved appearance design. Only
// parameters that map to real runtime theme fields are stored — see
// URGRAM.md "Build 20" for the verified mapping and what was excluded.
// Colors are ARGB values (same convention as PresentationThemeAccentColor
// presets), stored as Int32 bit patterns (build 29: Postbox's adapted
// Codable containers natively support only Bool / String / Double / Int32 /
// Int64 in keyed containers — a UInt32 field encodes as a generic object
// box whose decode throws, and one throwing field aborted the WHOLE
// settings decode, resetting every Urgram setting on relaunch). Convert
// with UInt32(bitPattern:) / Int32(bitPattern:) at color-construction
// sites. `bubbleColors` empty means "derive outgoing bubble colors from
// the accent color"; one entry is a solid fill; two entries are a gradient.
// URGRAM (Studio V2): the design also carries the other verified
// PresentationThemeSettings parameters — chat/list font sizes
// (PresentationFontSize raw values; -1 means "follow the system size",
// nil means the design does not touch font sizes), large emoji, bubble
// corner merging and the serif message font. All new fields are optional
// so build 20–23 design files keep decoding unchanged.
// URGRAM (build 29): fault-isolated field decoding. If one field of a
// stored blob fails to decode (e.g. a build ≤28 blob whose UInt32 / Int
// fields the Postbox adapted containers cannot read back), that field
// alone falls back to its default instead of aborting the whole decode —
// previously a single bad field made `PreferencesEntry.get` return nil
// and silently reset ALL Urgram settings on every relaunch.
private func urgramDecodeField<T>(_ body: () throws -> T?, fallback: T) -> T {
    do {
        if let value = try body() {
            return value
        }
    } catch {
    }
    return fallback
}

private func urgramDecodeOptionalField<T>(_ body: () throws -> T?) -> T? {
    do {
        return try body()
    } catch {
        return nil
    }
}

// URGRAM (build 29): one ARGB color field, stored as an Int32 bit pattern.
// Falls back to reading a legacy UInt32 value (build ≤28 .urgramtheme JSON
// files store plain unsigned numbers) and converting it, so old exported
// designs keep their colors.
private func urgramDecodeArgbField(_ container: KeyedDecodingContainer<StringCodingKey>, _ key: StringCodingKey) -> Int32? {
    // Each attempt is individually non-fatal: an Int32 read of a legacy
    // unsigned JSON number throws (out of range), and that must not skip
    // the UInt32 attempt.
    if let value = try? container.decodeIfPresent(Int32.self, forKey: key) {
        return value
    }
    if let legacyValue = try? container.decodeIfPresent(UInt32.self, forKey: key) {
        return Int32(bitPattern: legacyValue)
    }
    return nil
}

private func urgramDecodeArgbArrayField(_ container: KeyedDecodingContainer<StringCodingKey>, _ key: StringCodingKey) -> [Int32]? {
    if let values = try? container.decodeIfPresent([Int32].self, forKey: key) {
        return values
    }
    if let legacyValues = try? container.decodeIfPresent([UInt32].self, forKey: key) {
        return legacyValues.map { Int32(bitPattern: $0) }
    }
    return nil
}

public struct UrgramThemeDesign: Codable, Equatable {
    public var id: String
    public var name: String
    public var accentColor: Int32
    public var bubbleColors: [Int32]
    // 0 = keep the theme's default chat wallpaper, 1 = solid color, 2 = gradient
    public var wallpaperMode: Int32
    public var wallpaperColorA: Int32
    public var wallpaperColorB: Int32
    public var bubbleRadius: Int32
    public var chatFontSize: Int32?
    public var listFontSize: Int32?
    public var largeEmoji: Bool?
    public var mergeBubbleCorners: Bool?
    public var serifMessageFont: Bool?

    public init(
        id: String,
        name: String,
        accentColor: Int32,
        bubbleColors: [Int32],
        wallpaperMode: Int32,
        wallpaperColorA: Int32,
        wallpaperColorB: Int32,
        bubbleRadius: Int32,
        chatFontSize: Int32? = nil,
        listFontSize: Int32? = nil,
        largeEmoji: Bool? = nil,
        mergeBubbleCorners: Bool? = nil,
        serifMessageFont: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.accentColor = accentColor
        self.bubbleColors = bubbleColors
        self.wallpaperMode = wallpaperMode
        self.wallpaperColorA = wallpaperColorA
        self.wallpaperColorB = wallpaperColorB
        self.bubbleRadius = bubbleRadius
        self.chatFontSize = chatFontSize
        self.listFontSize = listFontSize
        self.largeEmoji = largeEmoji
        self.mergeBubbleCorners = mergeBubbleCorners
        self.serifMessageFont = serifMessageFont
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)

        // URGRAM (build 29): every field is fault-isolated — see
        // urgramDecodeField above.
        self.id = urgramDecodeField({ try container.decodeIfPresent(String.self, forKey: "id") }, fallback: "")
        self.name = urgramDecodeField({ try container.decodeIfPresent(String.self, forKey: "name") }, fallback: "")
        self.accentColor = urgramDecodeField({ urgramDecodeArgbField(container, "accentColor") }, fallback: Int32(bitPattern: 0xff2aabee))
        self.bubbleColors = urgramDecodeField({ urgramDecodeArgbArrayField(container, "bubbleColors") }, fallback: [])
        self.wallpaperMode = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "wallpaperMode") }, fallback: 0)
        self.wallpaperColorA = urgramDecodeField({ urgramDecodeArgbField(container, "wallpaperColorA") }, fallback: Int32(bitPattern: 0xff2aabee))
        self.wallpaperColorB = urgramDecodeField({ urgramDecodeArgbField(container, "wallpaperColorB") }, fallback: Int32(bitPattern: 0xff2aabee))
        self.bubbleRadius = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "bubbleRadius") }, fallback: 16)
        self.chatFontSize = urgramDecodeOptionalField({ try container.decodeIfPresent(Int32.self, forKey: "chatFontSize") })
        self.listFontSize = urgramDecodeOptionalField({ try container.decodeIfPresent(Int32.self, forKey: "listFontSize") })
        self.largeEmoji = urgramDecodeOptionalField({ try container.decodeIfPresent(Bool.self, forKey: "largeEmoji") })
        self.mergeBubbleCorners = urgramDecodeOptionalField({ try container.decodeIfPresent(Bool.self, forKey: "mergeBubbleCorners") })
        self.serifMessageFont = urgramDecodeOptionalField({ try container.decodeIfPresent(Bool.self, forKey: "serifMessageFont") })
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)

        try container.encode(self.id, forKey: "id")
        try container.encode(self.name, forKey: "name")
        try container.encode(self.accentColor, forKey: "accentColor")
        try container.encode(self.bubbleColors, forKey: "bubbleColors")
        try container.encode(self.wallpaperMode, forKey: "wallpaperMode")
        try container.encode(self.wallpaperColorA, forKey: "wallpaperColorA")
        try container.encode(self.wallpaperColorB, forKey: "wallpaperColorB")
        try container.encode(self.bubbleRadius, forKey: "bubbleRadius")
        try container.encodeIfPresent(self.chatFontSize, forKey: "chatFontSize")
        try container.encodeIfPresent(self.listFontSize, forKey: "listFontSize")
        try container.encodeIfPresent(self.largeEmoji, forKey: "largeEmoji")
        try container.encodeIfPresent(self.mergeBubbleCorners, forKey: "mergeBubbleCorners")
        try container.encodeIfPresent(self.serifMessageFont, forKey: "serifMessageFont")
    }
}

// URGRAM: one auto-reply cooldown stamp, the persisted (array) form of
// UrgramSettings.autoReplyLastSentAt — see the warning on that field:
// dictionaries must never be persisted through Postbox Codable.
public struct UrgramAutoReplyStamp: Codable, Equatable {
    public var peerKey: String
    public var sentAt: Double

    public init(peerKey: String, sentAt: Double) {
        self.peerKey = peerKey
        self.sentAt = sentAt
    }
}

public struct UrgramSettings: Codable, Equatable {
    // Ghost mode (item 1)
    public var ghostHideRead: Bool
    public var ghostHideTyping: Bool
    public var ghostHideOnline: Bool
    public var ghostHideStoryViews: Bool
    // Privacy extras (items 16, 24, 30)
    public var streamerMode: Bool
    public var secretChatScreenshotSilent: Bool
    public var hidePhoneInProfile: Bool
    // Content (items 2, 3, 8, 10)
    public var saveRestrictedBypass: Bool
    public var keepDeletedMessages: Bool
    public var keepEditedMessages: Bool
    public var hideSponsored: Bool
    public var keywordFiltersEnabled: Bool
    public var keywordFilters: [String]
    // Chats (items 12, 20, 27, 29, 31)
    public var sendWithEnter: Bool
    public var hideStoriesBar: Bool
    public var disableStories: Bool
    public var foldersAtBottom: Bool
    public var doubleTapEditOwnMessages: Bool
    public var mentionAll: Bool
    public var autoReplyEnabled: Bool
    public var autoReplyText: String
    // Media & downloads (items 11, 21, 24)
    public var defaultHDPhotos: Bool
    public var downloadBoost: Bool
    public var voiceNoiseSuppression: Bool
    // Calls (item 17)
    public var callConfirmation: Bool
    public var forceTcpCalls: Bool
    // Translation (item 5, regular engines only — no AI key by user's decision)
    public var translateChats: Bool
    public var translateOutgoingLongPress: Bool
    // Font (item 22): "system", "tajawal", "cairo", "plexArabic" or "custom"
    public var fontChoice: String
    public var customFontName: String?
    public var customFontFileName: String?
    // Urgram Studio (build 20): saved appearance designs + the applied one
    public var studioDesigns: [UrgramThemeDesign]
    public var studioActiveDesignId: String?
    // Clean Edition additions (build 20): quick-reply templates (inserted
    // into the chat input from the attachment menu) and the auto-archive
    // rule for inactive chats (0 = off, otherwise days of inactivity).
    public var replyTemplates: [String]
    // URGRAM (build 29): Int32, not Int — Postbox's adapted keyed Codable
    // containers have no Int overload (encode hits assertionFailure and
    // writes Int32; decode throws), which poisoned the whole settings
    // decode. Same for snowIntensity below.
    public var autoArchiveInactiveDays: Int32
    // Studio V2 (main interface): hide the main chat-list navigation bar's
    // Edit / Compose / Add-Story buttons. Gated at the button rebuild in
    // ChatListLocationContext.updateChatList (ChatListController.swift).
    public var homeHideEditButton: Bool
    public var homeHideComposeButton: Bool
    public var homeHideStoryButton: Bool
    // Hidden chats: peer ids (packed via PeerId.toInt64()) the user hid from
    // the main chat list. Filtered at ChatListNode's entry filtering and
    // managed from the lock-gated "Hidden Chats" screen in Urgram Settings.
    public var hiddenPeerIds: [Int64]
    // Auto-reply: last auto-reply send time per peer (key = packed peer id
    // as string, value = seconds since 1970). Enforces at most one
    // auto-reply per peer per 24 hours.
    // PERSISTED AS AN ARRAY of UrgramAutoReplyStamp, never as a dictionary:
    // Postbox's Adapted keyed decoding container implements allKeys as
    // preconditionFailure(), so Swift's Dictionary.init(from:) TRAPS the
    // moment any blob containing a dictionary field is read back (proven
    // by the on-device crash log Telegram-2026-11-15-110855.ips: seed ->
    // UrgramSettings.init(from:) -> Dictionary.init(from:) -> allKeys ->
    // EXC_BREAKPOINT). The in-memory type stays a dictionary; only the
    // persisted form is an array.
    public var autoReplyLastSentAt: [String: Double]
    // Ambience (snow): falling-snow overlay over the whole app window with
    // slowly accumulating snow caps. Intensity: 0 = light, 1 = medium,
    // 2 = heavy. Deliberately NOT part of UrgramThemeDesign: designs are
    // shareable color themes; this is a device-local ambience preference.
    public var snowEnabled: Bool
    public var snowIntensity: Int32
    // Profile identity registry: the user's own card draft (long bio +
    // social links), edited in «هويتي في أورغرام» and published to the
    // registry group from there. The banner image itself is not stored
    // here; publishing re-reads the current published record to keep it.
    public var identityBio: String
    public var identityLinks: [UrgramIdentityLink]
    // Display & behaviour (build 41, the Nagram set the user picked):
    // plain display toggles, safe in both editions. All default off /
    // neutral so upstream behaviour is unchanged until enabled.
    // D1: in-chat message timestamps include seconds (HH:mm:ss).
    public var showSecondsInTimestamps: Bool
    // D2: reaction rows/buttons on messages are not rendered.
    public var hideReactions: Bool
    // D3: unpinning a message asks for confirmation first.
    public var confirmBeforeUnpin: Bool
    // D4: sticker render size, percent (50–150, 100 = upstream size).
    public var stickerSizePercent: Int32
    // D5: a forwarded message shows its ORIGINAL date, not the forward date.
    public var showOriginalForwardTime: Bool
    // D6: the swipe-at-list-end jump to the next channel/topic is disabled.
    public var disableSwipeToNextChannel: Bool
    // D7: the forward/share button beside channel posts is not rendered.
    public var hideChannelForwardButton: Bool
    // D8: pulling down past the top of the main chat list opens the Archive.
    public var openArchiveOnPull: Bool
    // Display & behaviour (build 43, the remaining Nagram set): plain
    // display toggles, safe in both editions. All default off / neutral
    // so upstream behaviour is unchanged until enabled. Each flag is
    // wired at a real funnel — see the build-43 report for the map.
    // (1) chat-list message preview wraps to three lines.
    public var threeLineChatPreview: Bool
    // (2) compact chat-list rows: one preview line, smaller avatars.
    public var compactChatListLayout: Bool
    // (3) the Saved Messages row is hidden from the main chat list.
    public var hideSavedMessagesRow: Bool
    // (5) folder (ChatListFilter id) opened on startup; 0 = off.
    public var startupFolderId: Int32
    // (6) folder tabs show no unread counts.
    public var hideFolderUnreadCounts: Bool
    // (11) the media picker's in-gallery camera cell is not offered.
    public var disableGalleryCamera: Bool
    // (12) the picker camera cell shows no live preview feed.
    public var disableCameraPreview: Bool
    // (13) message date/status text carries the message id.
    public var showMessageId: Bool
    // (14) typing/recording activity is not shown for private chats
    // (chat header + chat-list rows).
    public var hidePrivateActivityStatus: Bool
    // (15) broadcast channels show no bottom (subscriber) panel.
    public var hideChannelBottomPanel: Bool
    // (16) the composer's voice-recording button is hidden.
    public var hideVoiceRecordButton: Bool
    // (17) removing a member (participants list) also deletes their
    // messages in supergroups.
    public var deleteRemovedMemberMessages: Bool
    // (19) local recent-stickers collection cap (upstream: 20).
    public var recentStickerLimit: Int32
    // (20) translation engine: 0 = automatic (upstream app-config),
    // 1 = Telegram server, 2 = on-device system translation.
    public var translationProvider: Int32
    // (21) keep formatting when translating: forces the server engine,
    // the only one that returns text entities.
    public var keepFormattingWhenTranslating: Bool
    // (22) outgoing text is translated before sending in chats whose
    // chat translation is enabled (to that chat's target language).
    public var translateBeforeSend: Bool
    // (23) user profiles show the account id.
    public var showUserIdOnProfiles: Bool
    // (25) user profiles show the data center of the profile photo.
    public var showDataCenterOnProfiles: Bool
    // (26) the media viewer footer shows media metadata.
    public var showMediaMetadata: Bool
    // (30) group/channel profiles show the peer id (the minimal,
    // honest form of "customize group profile items": one concrete
    // info row, toggleable).
    public var showGroupIdOnProfiles: Bool
    // XGram design (2026-12-29): expressive dark design language —
    // red accent compose/send, card chat list, glass bars. Default ON
    // at the user's order (design itself, judged inside the app).
    public var xgramDesignEnabled: Bool
    // XGram user controls (2026-12-29): accent palette index, bubble
    // radius, frosted bars, holiday look, navigation icon style
    // (0 = Lube filled, 1 = outline, 2 = Telegram original), settings
    // cards, download-boost strength.
    public var xgramAccent: Int32
    public var xgramBubbleRadius: Int32
    public var xgramFrostedBars: Bool
    public var xgramHolidayLook: Bool
    public var xgramNavIconStyle: Int32
    public var xgramSettingsCards: Bool
    public var xgramLoadingShape: Int32
    public var downloadBoostStrength: Int32
    // App icon: 0 = auto by system appearance (white plane in light,
    // dark plane in dark), 1 = white plane, 2 = dark plane.
    public var appIconMode: Int32
    // Navigation bar tabs the user may add/remove. Chats and Settings
    // are always present and have no toggle.
    public var navShowCalls: Bool
    public var navShowActivity: Bool
    public var navShowProfile: Bool
    public var hideProxyButton: Bool
    public var largeProfileAvatar: Bool
    public var hideSettingsSearchButton: Bool
    // New-client features (2026-12-31, from Nagram/AyuGram-style forks):
    // hide the "edited" label, hide channel view counts, hide the
    // online marker in the chat list. Display only, default off.
    public var hideEditedLabel: Bool
    public var hideViewCount: Bool
    public var hideOnlineMarker: Bool
    // New-client display features (2026-12-31, second wave): hide
    // chat-list unread badges / mute bell / pinned icon, and hide
    // the time inside message bubbles. Display only, default off.
    public var hideChatUnreadBadges: Bool
    public var hideMuteIcon: Bool
    public var hidePinnedChatIcon: Bool
    public var hideMessageTime: Bool

    public init(
        ghostHideRead: Bool,
        ghostHideTyping: Bool,
        ghostHideOnline: Bool,
        ghostHideStoryViews: Bool,
        streamerMode: Bool,
        secretChatScreenshotSilent: Bool,
        hidePhoneInProfile: Bool,
        saveRestrictedBypass: Bool,
        keepDeletedMessages: Bool,
        keepEditedMessages: Bool,
        hideSponsored: Bool,
        keywordFiltersEnabled: Bool,
        keywordFilters: [String],
        sendWithEnter: Bool,
        hideStoriesBar: Bool,
        disableStories: Bool,
        foldersAtBottom: Bool,
        doubleTapEditOwnMessages: Bool,
        mentionAll: Bool,
        autoReplyEnabled: Bool,
        autoReplyText: String,
        defaultHDPhotos: Bool,
        downloadBoost: Bool,
        voiceNoiseSuppression: Bool,
        callConfirmation: Bool,
        forceTcpCalls: Bool,
        translateChats: Bool,
        translateOutgoingLongPress: Bool,
        fontChoice: String,
        customFontName: String?,
        customFontFileName: String?,
        studioDesigns: [UrgramThemeDesign],
        studioActiveDesignId: String?,
        replyTemplates: [String],
        autoArchiveInactiveDays: Int32,
        homeHideEditButton: Bool,
        homeHideComposeButton: Bool,
        homeHideStoryButton: Bool,
        hiddenPeerIds: [Int64],
        autoReplyLastSentAt: [String: Double],
        snowEnabled: Bool,
        snowIntensity: Int32,
        identityBio: String,
        identityLinks: [UrgramIdentityLink],
        showSecondsInTimestamps: Bool,
        hideReactions: Bool,
        confirmBeforeUnpin: Bool,
        stickerSizePercent: Int32,
        showOriginalForwardTime: Bool,
        disableSwipeToNextChannel: Bool,
        hideChannelForwardButton: Bool,
        openArchiveOnPull: Bool,
        threeLineChatPreview: Bool,
        compactChatListLayout: Bool,
        hideSavedMessagesRow: Bool,
        startupFolderId: Int32,
        hideFolderUnreadCounts: Bool,
        disableGalleryCamera: Bool,
        disableCameraPreview: Bool,
        showMessageId: Bool,
        hidePrivateActivityStatus: Bool,
        hideChannelBottomPanel: Bool,
        hideVoiceRecordButton: Bool,
        deleteRemovedMemberMessages: Bool,
        recentStickerLimit: Int32,
        translationProvider: Int32,
        keepFormattingWhenTranslating: Bool,
        translateBeforeSend: Bool,
        showUserIdOnProfiles: Bool,
        showDataCenterOnProfiles: Bool,
        showMediaMetadata: Bool,
        showGroupIdOnProfiles: Bool,
        xgramDesignEnabled: Bool,
        xgramAccent: Int32 = 0,
        xgramBubbleRadius: Int32 = 20,
        xgramFrostedBars: Bool = true,
        xgramHolidayLook: Bool = false,
        xgramNavIconStyle: Int32 = 0,
        xgramSettingsCards: Bool = true,
        xgramLoadingShape: Int32 = 0,
        downloadBoostStrength: Int32 = 2,
        appIconMode: Int32 = 0,
        navShowCalls: Bool = false,
        navShowActivity: Bool = true,
        navShowProfile: Bool = false,
        hideProxyButton: Bool = false,
        largeProfileAvatar: Bool = false,
        hideSettingsSearchButton: Bool = false,
        hideEditedLabel: Bool = false,
        hideViewCount: Bool = false,
        hideOnlineMarker: Bool = false,
        hideChatUnreadBadges: Bool = false,
        hideMuteIcon: Bool = false,
        hidePinnedChatIcon: Bool = false,
        hideMessageTime: Bool = false
    ) {
        self.ghostHideRead = ghostHideRead
        self.ghostHideTyping = ghostHideTyping
        self.ghostHideOnline = ghostHideOnline
        self.ghostHideStoryViews = ghostHideStoryViews
        self.streamerMode = streamerMode
        self.secretChatScreenshotSilent = secretChatScreenshotSilent
        self.hidePhoneInProfile = hidePhoneInProfile
        self.saveRestrictedBypass = saveRestrictedBypass
        self.keepDeletedMessages = keepDeletedMessages
        self.keepEditedMessages = keepEditedMessages
        self.hideSponsored = hideSponsored
        self.keywordFiltersEnabled = keywordFiltersEnabled
        self.keywordFilters = keywordFilters
        self.sendWithEnter = sendWithEnter
        self.hideStoriesBar = hideStoriesBar
        self.disableStories = disableStories
        self.foldersAtBottom = foldersAtBottom
        self.doubleTapEditOwnMessages = doubleTapEditOwnMessages
        self.mentionAll = mentionAll
        self.autoReplyEnabled = autoReplyEnabled
        self.autoReplyText = autoReplyText
        self.defaultHDPhotos = defaultHDPhotos
        self.downloadBoost = downloadBoost
        self.voiceNoiseSuppression = voiceNoiseSuppression
        self.callConfirmation = callConfirmation
        self.forceTcpCalls = forceTcpCalls
        self.translateChats = translateChats
        self.translateOutgoingLongPress = translateOutgoingLongPress
        self.fontChoice = fontChoice
        self.customFontName = customFontName
        self.customFontFileName = customFontFileName
        self.studioDesigns = studioDesigns
        self.studioActiveDesignId = studioActiveDesignId
        self.replyTemplates = replyTemplates
        self.autoArchiveInactiveDays = autoArchiveInactiveDays
        self.homeHideEditButton = homeHideEditButton
        self.homeHideComposeButton = homeHideComposeButton
        self.homeHideStoryButton = homeHideStoryButton
        self.hiddenPeerIds = hiddenPeerIds
        self.autoReplyLastSentAt = autoReplyLastSentAt
        self.snowEnabled = snowEnabled
        self.snowIntensity = snowIntensity
        self.identityBio = identityBio
        self.identityLinks = identityLinks
        self.showSecondsInTimestamps = showSecondsInTimestamps
        self.hideReactions = hideReactions
        self.confirmBeforeUnpin = confirmBeforeUnpin
        self.stickerSizePercent = stickerSizePercent
        self.showOriginalForwardTime = showOriginalForwardTime
        self.disableSwipeToNextChannel = disableSwipeToNextChannel
        self.hideChannelForwardButton = hideChannelForwardButton
        self.openArchiveOnPull = openArchiveOnPull
        self.threeLineChatPreview = threeLineChatPreview
        self.compactChatListLayout = compactChatListLayout
        self.hideSavedMessagesRow = hideSavedMessagesRow
        self.startupFolderId = startupFolderId
        self.hideFolderUnreadCounts = hideFolderUnreadCounts
        self.disableGalleryCamera = disableGalleryCamera
        self.disableCameraPreview = disableCameraPreview
        self.showMessageId = showMessageId
        self.hidePrivateActivityStatus = hidePrivateActivityStatus
        self.hideChannelBottomPanel = hideChannelBottomPanel
        self.hideVoiceRecordButton = hideVoiceRecordButton
        self.deleteRemovedMemberMessages = deleteRemovedMemberMessages
        self.recentStickerLimit = recentStickerLimit
        self.translationProvider = translationProvider
        self.keepFormattingWhenTranslating = keepFormattingWhenTranslating
        self.translateBeforeSend = translateBeforeSend
        self.showUserIdOnProfiles = showUserIdOnProfiles
        self.showDataCenterOnProfiles = showDataCenterOnProfiles
        self.showMediaMetadata = showMediaMetadata
        self.showGroupIdOnProfiles = showGroupIdOnProfiles
        self.xgramDesignEnabled = xgramDesignEnabled
        self.xgramAccent = xgramAccent
        self.xgramBubbleRadius = xgramBubbleRadius
        self.xgramFrostedBars = xgramFrostedBars
        self.xgramHolidayLook = xgramHolidayLook
        self.xgramNavIconStyle = xgramNavIconStyle
        self.xgramSettingsCards = xgramSettingsCards
        self.xgramLoadingShape = xgramLoadingShape
        self.downloadBoostStrength = downloadBoostStrength
        self.appIconMode = appIconMode
        self.navShowCalls = navShowCalls
        self.navShowActivity = navShowActivity
        self.navShowProfile = navShowProfile
        self.hideProxyButton = hideProxyButton
        self.largeProfileAvatar = largeProfileAvatar
        self.hideSettingsSearchButton = hideSettingsSearchButton
        self.hideEditedLabel = hideEditedLabel
        self.hideViewCount = hideViewCount
        self.hideOnlineMarker = hideOnlineMarker
        self.hideChatUnreadBadges = hideChatUnreadBadges
        self.hideMuteIcon = hideMuteIcon
        self.hidePinnedChatIcon = hidePinnedChatIcon
        self.hideMessageTime = hideMessageTime
    }

    public static var defaultSettings: UrgramSettings {
        return UrgramSettings(
            ghostHideRead: false,
            ghostHideTyping: false,
            ghostHideOnline: false,
            ghostHideStoryViews: false,
            streamerMode: false,
            secretChatScreenshotSilent: false,
            hidePhoneInProfile: false,
            saveRestrictedBypass: false,
            keepDeletedMessages: false,
            keepEditedMessages: false,
            hideSponsored: false,
            keywordFiltersEnabled: false,
            keywordFilters: [],
            sendWithEnter: false,
            hideStoriesBar: false,
            disableStories: false,
            foldersAtBottom: false,
            doubleTapEditOwnMessages: false,
            mentionAll: false,
            autoReplyEnabled: false,
            autoReplyText: "",
            defaultHDPhotos: false,
            downloadBoost: false,
            voiceNoiseSuppression: false,
            callConfirmation: false,
            forceTcpCalls: false,
            translateChats: false,
            translateOutgoingLongPress: false,
            fontChoice: "system",
            customFontName: nil,
            customFontFileName: nil,
            studioDesigns: [],
            studioActiveDesignId: nil,
            replyTemplates: [],
            autoArchiveInactiveDays: 0,
            homeHideEditButton: false,
            homeHideComposeButton: false,
            homeHideStoryButton: false,
            hiddenPeerIds: [],
            autoReplyLastSentAt: [:],
            snowEnabled: false,
            snowIntensity: 0,
            identityBio: "",
            identityLinks: [],
            showSecondsInTimestamps: false,
            hideReactions: false,
            confirmBeforeUnpin: false,
            stickerSizePercent: 100,
            showOriginalForwardTime: false,
            disableSwipeToNextChannel: false,
            hideChannelForwardButton: false,
            openArchiveOnPull: false,
            threeLineChatPreview: false,
            compactChatListLayout: false,
            hideSavedMessagesRow: false,
            startupFolderId: 0,
            hideFolderUnreadCounts: false,
            disableGalleryCamera: false,
            disableCameraPreview: false,
            showMessageId: false,
            hidePrivateActivityStatus: false,
            hideChannelBottomPanel: false,
            hideVoiceRecordButton: false,
            deleteRemovedMemberMessages: false,
            recentStickerLimit: 20,
            translationProvider: 0,
            keepFormattingWhenTranslating: false,
            translateBeforeSend: false,
            showUserIdOnProfiles: false,
            showDataCenterOnProfiles: false,
            showMediaMetadata: false,
            showGroupIdOnProfiles: false,
            xgramDesignEnabled: true,
            xgramAccent: 0,
            xgramBubbleRadius: 20,
            xgramFrostedBars: true,
            xgramHolidayLook: false,
            xgramNavIconStyle: 0,
            xgramSettingsCards: true,
            xgramLoadingShape: 0,
            downloadBoostStrength: 2,
            appIconMode: 0,
            navShowCalls: false,
            navShowActivity: true,
            navShowProfile: false,
            hideProxyButton: false,
            largeProfileAvatar: false,
            hideSettingsSearchButton: false,
            hideEditedLabel: false,
            hideViewCount: false,
            hideOnlineMarker: false,
            hideChatUnreadBadges: false,
            hideMuteIcon: false,
            hidePinnedChatIcon: false,
            hideMessageTime: false
        )
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)

        // URGRAM (build 29): every field is fault-isolated — a field whose
        // stored form this build cannot read (notably the Int fields of
        // build ≤28 blobs, written as Int32 boxes with no matching keyed
        // decode) falls back to its default alone instead of aborting the
        // whole settings decode and resetting everything.
        self.ghostHideRead = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "ghostHideRead") }, fallback: false)
        self.ghostHideTyping = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "ghostHideTyping") }, fallback: false)
        self.ghostHideOnline = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "ghostHideOnline") }, fallback: false)
        self.ghostHideStoryViews = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "ghostHideStoryViews") }, fallback: false)
        self.streamerMode = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "streamerMode") }, fallback: false)
        self.secretChatScreenshotSilent = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "secretChatScreenshotSilent") }, fallback: false)
        self.hidePhoneInProfile = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hidePhoneInProfile") }, fallback: false)
        self.saveRestrictedBypass = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "saveRestrictedBypass") }, fallback: false)
        self.keepDeletedMessages = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "keepDeletedMessages") }, fallback: false)
        self.keepEditedMessages = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "keepEditedMessages") }, fallback: false)
        self.hideSponsored = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideSponsored") }, fallback: false)
        self.keywordFiltersEnabled = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "keywordFiltersEnabled") }, fallback: false)
        self.keywordFilters = urgramDecodeField({ try container.decodeIfPresent([String].self, forKey: "keywordFilters") }, fallback: [])
        self.sendWithEnter = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "sendWithEnter") }, fallback: false)
        self.hideStoriesBar = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideStoriesBar") }, fallback: false)
        self.disableStories = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "disableStories") }, fallback: false)
        self.foldersAtBottom = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "foldersAtBottom") }, fallback: false)
        self.doubleTapEditOwnMessages = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "doubleTapEditOwnMessages") }, fallback: false)
        self.mentionAll = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "mentionAll") }, fallback: false)
        self.autoReplyEnabled = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "autoReplyEnabled") }, fallback: false)
        self.autoReplyText = urgramDecodeField({ try container.decodeIfPresent(String.self, forKey: "autoReplyText") }, fallback: "")
        self.defaultHDPhotos = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "defaultHDPhotos") }, fallback: false)
        self.downloadBoost = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "downloadBoost") }, fallback: false)
        self.voiceNoiseSuppression = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "voiceNoiseSuppression") }, fallback: false)
        self.callConfirmation = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "callConfirmation") }, fallback: false)
        self.forceTcpCalls = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "forceTcpCalls") }, fallback: false)
        self.translateChats = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "translateChats") }, fallback: false)
        self.translateOutgoingLongPress = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "translateOutgoingLongPress") }, fallback: false)
        self.fontChoice = urgramDecodeField({ try container.decodeIfPresent(String.self, forKey: "fontChoice") }, fallback: "system")
        self.customFontName = urgramDecodeOptionalField({ try container.decodeIfPresent(String.self, forKey: "customFontName") })
        self.customFontFileName = urgramDecodeOptionalField({ try container.decodeIfPresent(String.self, forKey: "customFontFileName") })
        self.studioDesigns = urgramDecodeField({ try container.decodeIfPresent([UrgramThemeDesign].self, forKey: "studioDesigns") }, fallback: [])
        self.studioActiveDesignId = urgramDecodeOptionalField({ try container.decodeIfPresent(String.self, forKey: "studioActiveDesignId") })
        self.replyTemplates = urgramDecodeField({ try container.decodeIfPresent([String].self, forKey: "replyTemplates") }, fallback: [])
        self.autoArchiveInactiveDays = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "autoArchiveInactiveDays") }, fallback: 0)
        self.homeHideEditButton = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "homeHideEditButton") }, fallback: false)
        self.homeHideComposeButton = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "homeHideComposeButton") }, fallback: false)
        self.homeHideStoryButton = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "homeHideStoryButton") }, fallback: false)
        self.hiddenPeerIds = urgramDecodeField({ try container.decodeIfPresent([Int64].self, forKey: "hiddenPeerIds") }, fallback: [])
        self.autoReplyLastSentAt = Dictionary(uniqueKeysWithValues: urgramDecodeField({ try container.decodeIfPresent([UrgramAutoReplyStamp].self, forKey: "autoReplyLastSentAt") }, fallback: []).map { ($0.peerKey, $0.sentAt) })
        self.snowEnabled = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "snowEnabled") }, fallback: false)
        self.snowIntensity = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "snowIntensity") }, fallback: 0)
        self.identityBio = urgramDecodeField({ try container.decodeIfPresent(String.self, forKey: "identityBio") }, fallback: "")
        self.identityLinks = urgramDecodeField({ try container.decodeIfPresent([UrgramIdentityLink].self, forKey: "identityLinks") }, fallback: [])
        self.showSecondsInTimestamps = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "showSecondsInTimestamps") }, fallback: false)
        self.hideReactions = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideReactions") }, fallback: false)
        self.confirmBeforeUnpin = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "confirmBeforeUnpin") }, fallback: false)
        self.stickerSizePercent = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "stickerSizePercent") }, fallback: 100)
        self.showOriginalForwardTime = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "showOriginalForwardTime") }, fallback: false)
        self.disableSwipeToNextChannel = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "disableSwipeToNextChannel") }, fallback: false)
        self.hideChannelForwardButton = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideChannelForwardButton") }, fallback: false)
        self.openArchiveOnPull = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "openArchiveOnPull") }, fallback: false)
        self.threeLineChatPreview = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "threeLineChatPreview") }, fallback: false)
        self.compactChatListLayout = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "compactChatListLayout") }, fallback: false)
        self.hideSavedMessagesRow = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideSavedMessagesRow") }, fallback: false)
        self.startupFolderId = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "startupFolderId") }, fallback: 0)
        self.hideFolderUnreadCounts = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideFolderUnreadCounts") }, fallback: false)
        self.disableGalleryCamera = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "disableGalleryCamera") }, fallback: false)
        self.disableCameraPreview = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "disableCameraPreview") }, fallback: false)
        self.showMessageId = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "showMessageId") }, fallback: false)
        self.hidePrivateActivityStatus = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hidePrivateActivityStatus") }, fallback: false)
        self.hideChannelBottomPanel = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideChannelBottomPanel") }, fallback: false)
        self.hideVoiceRecordButton = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideVoiceRecordButton") }, fallback: false)
        self.deleteRemovedMemberMessages = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "deleteRemovedMemberMessages") }, fallback: false)
        self.recentStickerLimit = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "recentStickerLimit") }, fallback: 20)
        self.translationProvider = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "translationProvider") }, fallback: 0)
        self.keepFormattingWhenTranslating = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "keepFormattingWhenTranslating") }, fallback: false)
        self.translateBeforeSend = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "translateBeforeSend") }, fallback: false)
        self.showUserIdOnProfiles = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "showUserIdOnProfiles") }, fallback: false)
        self.showDataCenterOnProfiles = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "showDataCenterOnProfiles") }, fallback: false)
        self.showMediaMetadata = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "showMediaMetadata") }, fallback: false)
        self.showGroupIdOnProfiles = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "showGroupIdOnProfiles") }, fallback: false)
        self.xgramDesignEnabled = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "xgramDesignEnabled") }, fallback: true)
        self.xgramAccent = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "xgramAccent") }, fallback: 0)
        self.xgramBubbleRadius = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "xgramBubbleRadius") }, fallback: 20)
        self.xgramFrostedBars = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "xgramFrostedBars") }, fallback: true)
        self.xgramHolidayLook = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "xgramHolidayLook") }, fallback: false)
        self.xgramNavIconStyle = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "xgramNavIconStyle") }, fallback: 0)
        self.xgramSettingsCards = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "xgramSettingsCards") }, fallback: true)
        self.xgramLoadingShape = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "xgramLoadingShape") }, fallback: 0)
        self.downloadBoostStrength = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "downloadBoostStrength") }, fallback: 2)
        self.appIconMode = urgramDecodeField({ try container.decodeIfPresent(Int32.self, forKey: "appIconMode") }, fallback: 0)
        self.navShowCalls = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "navShowCalls") }, fallback: false)
        self.navShowActivity = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "navShowActivity") }, fallback: true)
        self.navShowProfile = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "navShowProfile") }, fallback: false)
        self.hideProxyButton = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideProxyButton") }, fallback: false)
        self.largeProfileAvatar = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "largeProfileAvatar") }, fallback: false)
        self.hideSettingsSearchButton = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideSettingsSearchButton") }, fallback: false)
        self.hideEditedLabel = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideEditedLabel") }, fallback: false)
        self.hideViewCount = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideViewCount") }, fallback: false)
        self.hideOnlineMarker = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideOnlineMarker") }, fallback: false)
        self.hideChatUnreadBadges = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideChatUnreadBadges") }, fallback: false)
        self.hideMuteIcon = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideMuteIcon") }, fallback: false)
        self.hidePinnedChatIcon = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hidePinnedChatIcon") }, fallback: false)
        self.hideMessageTime = urgramDecodeField({ try container.decodeIfPresent(Bool.self, forKey: "hideMessageTime") }, fallback: false)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)

        try container.encode(self.ghostHideRead, forKey: "ghostHideRead")
        try container.encode(self.ghostHideTyping, forKey: "ghostHideTyping")
        try container.encode(self.ghostHideOnline, forKey: "ghostHideOnline")
        try container.encode(self.ghostHideStoryViews, forKey: "ghostHideStoryViews")
        try container.encode(self.streamerMode, forKey: "streamerMode")
        try container.encode(self.secretChatScreenshotSilent, forKey: "secretChatScreenshotSilent")
        try container.encode(self.hidePhoneInProfile, forKey: "hidePhoneInProfile")
        try container.encode(self.saveRestrictedBypass, forKey: "saveRestrictedBypass")
        try container.encode(self.keepDeletedMessages, forKey: "keepDeletedMessages")
        try container.encode(self.keepEditedMessages, forKey: "keepEditedMessages")
        try container.encode(self.hideSponsored, forKey: "hideSponsored")
        try container.encode(self.keywordFiltersEnabled, forKey: "keywordFiltersEnabled")
        try container.encode(self.keywordFilters, forKey: "keywordFilters")
        try container.encode(self.sendWithEnter, forKey: "sendWithEnter")
        try container.encode(self.hideStoriesBar, forKey: "hideStoriesBar")
        try container.encode(self.disableStories, forKey: "disableStories")
        try container.encode(self.foldersAtBottom, forKey: "foldersAtBottom")
        try container.encode(self.doubleTapEditOwnMessages, forKey: "doubleTapEditOwnMessages")
        try container.encode(self.mentionAll, forKey: "mentionAll")
        try container.encode(self.autoReplyEnabled, forKey: "autoReplyEnabled")
        try container.encode(self.autoReplyText, forKey: "autoReplyText")
        try container.encode(self.defaultHDPhotos, forKey: "defaultHDPhotos")
        try container.encode(self.downloadBoost, forKey: "downloadBoost")
        try container.encode(self.voiceNoiseSuppression, forKey: "voiceNoiseSuppression")
        try container.encode(self.callConfirmation, forKey: "callConfirmation")
        try container.encode(self.forceTcpCalls, forKey: "forceTcpCalls")
        try container.encode(self.translateChats, forKey: "translateChats")
        try container.encode(self.translateOutgoingLongPress, forKey: "translateOutgoingLongPress")
        try container.encode(self.fontChoice, forKey: "fontChoice")
        try container.encodeIfPresent(self.customFontName, forKey: "customFontName")
        try container.encodeIfPresent(self.customFontFileName, forKey: "customFontFileName")
        try container.encode(self.studioDesigns, forKey: "studioDesigns")
        try container.encodeIfPresent(self.studioActiveDesignId, forKey: "studioActiveDesignId")
        try container.encode(self.replyTemplates, forKey: "replyTemplates")
        try container.encode(self.autoArchiveInactiveDays, forKey: "autoArchiveInactiveDays")
        try container.encode(self.homeHideEditButton, forKey: "homeHideEditButton")
        try container.encode(self.homeHideComposeButton, forKey: "homeHideComposeButton")
        try container.encode(self.homeHideStoryButton, forKey: "homeHideStoryButton")
        try container.encode(self.hiddenPeerIds, forKey: "hiddenPeerIds")
        try container.encode(self.autoReplyLastSentAt.map { UrgramAutoReplyStamp(peerKey: $0.key, sentAt: $0.value) }.sorted(by: { $0.peerKey < $1.peerKey }), forKey: "autoReplyLastSentAt")
        try container.encode(self.snowEnabled, forKey: "snowEnabled")
        try container.encode(self.snowIntensity, forKey: "snowIntensity")
        try container.encode(self.identityBio, forKey: "identityBio")
        try container.encode(self.identityLinks, forKey: "identityLinks")
        try container.encode(self.showSecondsInTimestamps, forKey: "showSecondsInTimestamps")
        try container.encode(self.hideReactions, forKey: "hideReactions")
        try container.encode(self.confirmBeforeUnpin, forKey: "confirmBeforeUnpin")
        try container.encode(self.stickerSizePercent, forKey: "stickerSizePercent")
        try container.encode(self.showOriginalForwardTime, forKey: "showOriginalForwardTime")
        try container.encode(self.disableSwipeToNextChannel, forKey: "disableSwipeToNextChannel")
        try container.encode(self.hideChannelForwardButton, forKey: "hideChannelForwardButton")
        try container.encode(self.openArchiveOnPull, forKey: "openArchiveOnPull")
        try container.encode(self.threeLineChatPreview, forKey: "threeLineChatPreview")
        try container.encode(self.compactChatListLayout, forKey: "compactChatListLayout")
        try container.encode(self.hideSavedMessagesRow, forKey: "hideSavedMessagesRow")
        try container.encode(self.startupFolderId, forKey: "startupFolderId")
        try container.encode(self.hideFolderUnreadCounts, forKey: "hideFolderUnreadCounts")
        try container.encode(self.disableGalleryCamera, forKey: "disableGalleryCamera")
        try container.encode(self.disableCameraPreview, forKey: "disableCameraPreview")
        try container.encode(self.showMessageId, forKey: "showMessageId")
        try container.encode(self.hidePrivateActivityStatus, forKey: "hidePrivateActivityStatus")
        try container.encode(self.hideChannelBottomPanel, forKey: "hideChannelBottomPanel")
        try container.encode(self.hideVoiceRecordButton, forKey: "hideVoiceRecordButton")
        try container.encode(self.deleteRemovedMemberMessages, forKey: "deleteRemovedMemberMessages")
        try container.encode(self.recentStickerLimit, forKey: "recentStickerLimit")
        try container.encode(self.translationProvider, forKey: "translationProvider")
        try container.encode(self.keepFormattingWhenTranslating, forKey: "keepFormattingWhenTranslating")
        try container.encode(self.translateBeforeSend, forKey: "translateBeforeSend")
        try container.encode(self.showUserIdOnProfiles, forKey: "showUserIdOnProfiles")
        try container.encode(self.showDataCenterOnProfiles, forKey: "showDataCenterOnProfiles")
        try container.encode(self.showMediaMetadata, forKey: "showMediaMetadata")
        try container.encode(self.showGroupIdOnProfiles, forKey: "showGroupIdOnProfiles")
        try container.encode(self.xgramDesignEnabled, forKey: "xgramDesignEnabled")
        try container.encode(self.xgramAccent, forKey: "xgramAccent")
        try container.encode(self.xgramBubbleRadius, forKey: "xgramBubbleRadius")
        try container.encode(self.xgramFrostedBars, forKey: "xgramFrostedBars")
        try container.encode(self.xgramHolidayLook, forKey: "xgramHolidayLook")
        try container.encode(self.xgramNavIconStyle, forKey: "xgramNavIconStyle")
        try container.encode(self.xgramSettingsCards, forKey: "xgramSettingsCards")
        try container.encode(self.xgramLoadingShape, forKey: "xgramLoadingShape")
        try container.encode(self.downloadBoostStrength, forKey: "downloadBoostStrength")
        try container.encode(self.appIconMode, forKey: "appIconMode")
        try container.encode(self.navShowCalls, forKey: "navShowCalls")
        try container.encode(self.navShowActivity, forKey: "navShowActivity")
        try container.encode(self.navShowProfile, forKey: "navShowProfile")
        try container.encode(self.hideProxyButton, forKey: "hideProxyButton")
        try container.encode(self.largeProfileAvatar, forKey: "largeProfileAvatar")
        try container.encode(self.hideSettingsSearchButton, forKey: "hideSettingsSearchButton")
        try container.encode(self.hideEditedLabel, forKey: "hideEditedLabel")
        try container.encode(self.hideViewCount, forKey: "hideViewCount")
        try container.encode(self.hideOnlineMarker, forKey: "hideOnlineMarker")
        try container.encode(self.hideChatUnreadBadges, forKey: "hideChatUnreadBadges")
        try container.encode(self.hideMuteIcon, forKey: "hideMuteIcon")
        try container.encode(self.hidePinnedChatIcon, forKey: "hidePinnedChatIcon")
        try container.encode(self.hideMessageTime, forKey: "hideMessageTime")
    }
}

// URGRAM
public func updateUrgramSettingsInteractively(accountManager: AccountManager<TelegramAccountManagerTypes>, _ f: @escaping (UrgramSettings) -> UrgramSettings) -> Signal<Void, NoError> {
    return accountManager.transaction { transaction -> Void in
        transaction.updateSharedData(ApplicationSpecificSharedDataKeys.urgramSettings, { entry in
            let currentSettings: UrgramSettings
            if let entry = entry?.get(UrgramSettings.self) {
                currentSettings = entry
            } else {
                currentSettings = UrgramSettings.defaultSettings
            }
            return SharedPreferencesEntry(f(currentSettings))
        })
    }
}

// URGRAM: single in-memory store. The settings screen reads/writes through it;
// SharedAccountContext seeds it from shared data at launch and keeps it in sync.
public final class UrgramSettingsStore {
    public static let shared = UrgramSettingsStore()

    private let value = Atomic<UrgramSettings>(value: UrgramSettings.defaultSettings)
    private let promise = ValuePromise<UrgramSettings>(UrgramSettings.defaultSettings, ignoreRepeated: true)
    private var accountManager: AccountManager<TelegramAccountManagerTypes>?
    private var updateDisposable: Disposable?

    public var current: UrgramSettings {
        return self.value.with { $0 }
    }

    public var settingsSignal: Signal<UrgramSettings, NoError> {
        return self.promise.get()
    }

    private init() {
    }

    // URGRAM: called once from SharedAccountContext.
    public func attach(accountManager: AccountManager<TelegramAccountManagerTypes>) {
        self.accountManager = accountManager
    }

    // URGRAM: called from the SharedAccountContext shared-data subscription.
    public func applyExternal(_ settings: UrgramSettings) {
        let _ = self.value.swap(settings)
        // Mirror into the hooks BEFORE emitting: presentation-data
        // rebuilds triggered by this signal read the hooks while
        // building the theme, so emitting first left colors one
        // change behind.
        UrgramSettingsStore.mirrorToCoreHooks(settings)
        self.promise.set(settings)
    }

    public func update(_ f: @escaping (inout UrgramSettings) -> Void) {
        var updated = self.current
        f(&updated)
        // URGRAM: a no-op update (e.g. a continuous slider tick that
        // rounds to the value already stored) must not emit or persist:
        // every emission rebuilds the presentation data for the whole
        // app, which made dragging the message-corners slider hang.
        guard updated != self.current else {
            return
        }
        self.applyExternal(updated)
        if let accountManager = self.accountManager {
            self.updateDisposable?.dispose()
            self.updateDisposable = updateUrgramSettingsInteractively(accountManager: accountManager, { _ in
                return updated
            }).start()
        }
    }

    // URGRAM
    public static func mirrorToCoreHooks(_ settings: UrgramSettings) {
        // URGRAM (build 20, Clean Edition): every privacy-bypass hook is
        // forced off at this single mirroring point when the clean edition
        // ships, whatever a previously stored settings value says. The
        // non-bypass hooks (disableStories) mirror normally in both editions.
        let bypassAllowed = !UrgramEdition.isClean
        UrgramFeatureHooks.ghostHideRead = bypassAllowed && settings.ghostHideRead
        UrgramFeatureHooks.ghostHideTyping = bypassAllowed && settings.ghostHideTyping
        UrgramFeatureHooks.ghostHideOnline = bypassAllowed && settings.ghostHideOnline
        UrgramFeatureHooks.ghostHideStoryViews = bypassAllowed && settings.ghostHideStoryViews
        UrgramFeatureHooks.hideSponsored = bypassAllowed && settings.hideSponsored
        UrgramFeatureHooks.saveRestrictedBypass = bypassAllowed && settings.saveRestrictedBypass
        UrgramFeatureHooks.keepDeletedMessages = bypassAllowed && settings.keepDeletedMessages
        UrgramFeatureHooks.keepEditedMessages = bypassAllowed && settings.keepEditedMessages
        UrgramFeatureHooks.disableStories = settings.disableStories
        UrgramFeatureHooks.secretChatScreenshotSilent = bypassAllowed && settings.secretChatScreenshotSilent
        // URGRAM (build 41): display & behaviour set mirrors unconditionally
        // (not bypasses; available in both editions).
        UrgramFeatureHooks.showSecondsInTimestamps = settings.showSecondsInTimestamps
        UrgramFeatureHooks.hideReactions = settings.hideReactions
        UrgramFeatureHooks.confirmBeforeUnpin = settings.confirmBeforeUnpin
        UrgramFeatureHooks.stickerSizePercent = settings.stickerSizePercent
        UrgramFeatureHooks.showOriginalForwardTime = settings.showOriginalForwardTime
        UrgramFeatureHooks.disableSwipeToNextChannel = settings.disableSwipeToNextChannel
        UrgramFeatureHooks.hideChannelForwardButton = settings.hideChannelForwardButton
        UrgramFeatureHooks.openArchiveOnPull = settings.openArchiveOnPull
        UrgramFeatureHooks.threeLineChatPreview = settings.threeLineChatPreview
        UrgramFeatureHooks.compactChatListLayout = settings.compactChatListLayout
        UrgramFeatureHooks.hideSavedMessagesRow = settings.hideSavedMessagesRow
        UrgramFeatureHooks.startupFolderId = settings.startupFolderId
        UrgramFeatureHooks.hideFolderUnreadCounts = settings.hideFolderUnreadCounts
        UrgramFeatureHooks.disableGalleryCamera = settings.disableGalleryCamera
        UrgramFeatureHooks.disableCameraPreview = settings.disableCameraPreview
        UrgramFeatureHooks.showMessageId = settings.showMessageId
        UrgramFeatureHooks.hidePrivateActivityStatus = settings.hidePrivateActivityStatus
        UrgramFeatureHooks.hideChannelBottomPanel = settings.hideChannelBottomPanel
        UrgramFeatureHooks.hideVoiceRecordButton = settings.hideVoiceRecordButton
        UrgramFeatureHooks.deleteRemovedMemberMessages = settings.deleteRemovedMemberMessages
        UrgramFeatureHooks.recentStickerLimit = settings.recentStickerLimit
        UrgramFeatureHooks.translationProvider = settings.translationProvider
        UrgramFeatureHooks.keepFormattingWhenTranslating = settings.keepFormattingWhenTranslating
        UrgramFeatureHooks.translateBeforeSend = settings.translateBeforeSend
        UrgramFeatureHooks.showUserIdOnProfiles = settings.showUserIdOnProfiles
        UrgramFeatureHooks.showDataCenterOnProfiles = settings.showDataCenterOnProfiles
        UrgramFeatureHooks.showMediaMetadata = settings.showMediaMetadata
        UrgramFeatureHooks.showGroupIdOnProfiles = settings.showGroupIdOnProfiles
        UrgramFeatureHooks.xgramDesignEnabled = settings.xgramDesignEnabled
        UrgramFeatureHooks.xgramAccent = settings.xgramAccent
        UrgramFeatureHooks.xgramBubbleRadius = settings.xgramBubbleRadius
        UrgramFeatureHooks.xgramFrostedBars = settings.xgramFrostedBars
        UrgramFeatureHooks.xgramHolidayLook = settings.xgramHolidayLook
        UrgramFeatureHooks.xgramNavIconStyle = settings.xgramNavIconStyle
        UrgramFeatureHooks.xgramSettingsCards = settings.xgramSettingsCards
        UrgramFeatureHooks.xgramLoadingShape = settings.xgramLoadingShape
        UrgramFeatureHooks.downloadBoost = settings.downloadBoost
        UrgramFeatureHooks.downloadBoostStrength = settings.downloadBoostStrength
        UrgramFeatureHooks.appIconMode = settings.appIconMode
        UrgramFeatureHooks.navShowCalls = settings.navShowCalls
        UrgramFeatureHooks.navShowActivity = settings.navShowActivity
        UrgramFeatureHooks.navShowProfile = settings.navShowProfile
        UrgramFeatureHooks.hideProxyButton = settings.hideProxyButton
        UrgramFeatureHooks.largeProfileAvatar = settings.largeProfileAvatar
        UrgramFeatureHooks.hideSettingsSearchButton = settings.hideSettingsSearchButton
        UrgramFeatureHooks.hideEditedLabel = settings.hideEditedLabel
        UrgramFeatureHooks.hideViewCount = settings.hideViewCount
        UrgramFeatureHooks.hideOnlineMarker = settings.hideOnlineMarker
        UrgramFeatureHooks.hideChatUnreadBadges = settings.hideChatUnreadBadges
        UrgramFeatureHooks.hideMuteIcon = settings.hideMuteIcon
        UrgramFeatureHooks.hidePinnedChatIcon = settings.hidePinnedChatIcon
        UrgramFeatureHooks.hideMessageTime = settings.hideMessageTime
    }
}
