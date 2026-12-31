import Foundation

// URGRAM (build 20, Clean Edition): which edition of the fork this build is.
// `true` ships now: the Clean Edition compiles the privacy-bypass features
// OUT of reach — `UrgramSettingsStore.mirrorToCoreHooks` forces every bypass
// hook to `false` and the Urgram settings screen omits their controls — while
// the full edition's code paths stay in the tree untouched behind this flag.
public enum UrgramEdition {
    public static let isClean: Bool = true
}

// URGRAM: TelegramCore cannot import TelegramUIPreferences (the dependency runs
// the other way), so Urgram feature flags that gate core operations are bridged
// through these plain statics. They are written exclusively by
// `UrgramSettingsStore` / the SharedAccountContext shared-data subscription
// (the same pattern upstream uses for `GlassBackgroundView.useCustomGlassImpl`)
// and read by the gated core operations. All values default to `false`
// (feature off), matching upstream behaviour until the user opts in.
public enum UrgramFeatureHooks {
    /// Item 1 (ghost mode): never push `messages.readHistory` /
    /// `channels.readHistory` / `messages.readMessageContents` to the server.
    public static var ghostHideRead: Bool = false
    /// Item 1 (ghost mode): never send `messages.setTyping`.
    public static var ghostHideTyping: Bool = false
    /// Item 1 (ghost mode): always report `account.updateStatus(offline: true)`.
    public static var ghostHideOnline: Bool = false
    /// Item 1 (ghost mode): never send `stories.readStories`.
    public static var ghostHideStoryViews: Bool = false
    /// Item 8: never fetch or insert sponsored messages in channels.
    public static var hideSponsored: Bool = false
    /// Item 2: drop the CopyProtected flag when messages are stored.
    public static var saveRestrictedBypass: Bool = false
    /// Item 3: keep a local archive copy of messages that get deleted/edited.
    public static var keepDeletedMessages: Bool = false
    /// Item 3 (edits): keep the pre-edit text of messages that get edited
    /// (read in StateReplay.applyEditMessage).
    public static var keepEditedMessages: Bool = false
    /// Item 20 (hard): never open the story viewer at all.
    public static var disableStories: Bool = false
    /// Item 24: do not send the screenshot service notification in secret chats.
    public static var secretChatScreenshotSilent: Bool = false
    // URGRAM (build 41, display & behaviour set): plain display toggles,
    // mirrored the same way; they are NOT privacy bypasses, so the Clean
    // Edition does not force them off.
    /// D1: in-chat message timestamps include seconds.
    public static var showSecondsInTimestamps: Bool = false
    /// D2: reaction rows/buttons on messages are not rendered.
    public static var hideReactions: Bool = false
    /// D3: unpinning a message asks for confirmation first.
    public static var confirmBeforeUnpin: Bool = false
    /// D4: sticker render size, percent (100 = upstream size).
    public static var stickerSizePercent: Int32 = 100
    /// D5: a forwarded message shows its ORIGINAL date.
    public static var showOriginalForwardTime: Bool = false
    /// D6: the swipe-at-list-end jump to the next channel/topic is disabled.
    public static var disableSwipeToNextChannel: Bool = false
    /// D7: the forward/share button beside channel posts is not rendered.
    public static var hideChannelForwardButton: Bool = false
    /// D8: pulling down past the top of the main chat list opens the Archive.
    public static var openArchiveOnPull: Bool = false
    // Build 43 — display & behaviour wave (the remaining Nagram set).
    // Display/behaviour only: NOT gated by UrgramEdition (both editions).
    public static var threeLineChatPreview: Bool = false
    public static var compactChatListLayout: Bool = false
    public static var hideSavedMessagesRow: Bool = false
    public static var startupFolderId: Int32 = 0
    public static var hideFolderUnreadCounts: Bool = false
    public static var disableGalleryCamera: Bool = false
    public static var disableCameraPreview: Bool = false
    public static var showMessageId: Bool = false
    public static var hidePrivateActivityStatus: Bool = false
    public static var hideChannelBottomPanel: Bool = false
    public static var hideVoiceRecordButton: Bool = false
    public static var deleteRemovedMemberMessages: Bool = false
    public static var recentStickerLimit: Int32 = 20
    public static var translationProvider: Int32 = 0
    public static var keepFormattingWhenTranslating: Bool = false
    public static var translateBeforeSend: Bool = false
    public static var showUserIdOnProfiles: Bool = false
    public static var showDataCenterOnProfiles: Bool = false
    public static var showMediaMetadata: Bool = false
    public static var showGroupIdOnProfiles: Bool = false
    // XGram design (2026-12-29): expressive dark design language.
    // Display-only; default ON at the user's order, mirrored from
    // UrgramSettings.xgramDesignEnabled.
    public static var xgramDesignEnabled: Bool = true
    // XGram user controls, mirrored from UrgramSettings.
    public static var xgramAccent: Int32 = 0
    public static var xgramBubbleRadius: Int32 = 20
    public static var xgramFrostedBars: Bool = true
    public static var xgramHolidayLook: Bool = false
    public static var xgramNavIconStyle: Int32 = 0
    public static var xgramSettingsCards: Bool = true
    public static var xgramLoadingShape: Int32 = 0
    public static var downloadBoost: Bool = false
    public static var downloadBoostStrength: Int32 = 2
    public static var appIconMode: Int32 = 0
    public static var navShowCalls: Bool = false
    public static var navShowActivity: Bool = true
    public static var navShowProfile: Bool = false
    public static var hideProxyButton: Bool = false
    public static var largeProfileAvatar: Bool = false
    public static var hideSettingsSearchButton: Bool = false
    // New-client display features (2026-12-31).
    public static var hideEditedLabel: Bool = false
    public static var hideViewCount: Bool = false
    public static var hideOnlineMarker: Bool = false
    // New-client display features (2026-12-31, second wave).
    public static var hideChatUnreadBadges: Bool = false
    public static var hideMuteIcon: Bool = false
    public static var hidePinnedChatIcon: Bool = false
    public static var hideMessageTime: Bool = false
}
