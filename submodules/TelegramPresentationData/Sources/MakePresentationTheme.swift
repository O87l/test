import Foundation
import UIKit
import Postbox
import TelegramUIPreferences
import TelegramCore

/// Neutral: your own messages in quiet gray bubbles.
public func neutralOutgoingBubbleColor(dark: Bool) -> UInt32 {
    return dark ? 0x2f2f2f : 0xf4f4f4
}

/// Only the bubbles are gray: the night half keeps Telegram's blue accent instead of Night's white.
private let neutralNightAccentColor = UIColor(rgb: 0x3e88f7)

private func makeDefaultNeutralPresentationTheme(dark: Bool, extendingThemeReference: PresentationThemeReference?, serviceBackgroundColor: UIColor?, preview: Bool) -> PresentationTheme {
    let reference = extendingThemeReference ?? .builtin(dark ? .neutralNight : .neutral)
    let theme: PresentationTheme
    if dark {
        theme = customizeDefaultDarkPresentationTheme(theme: makeDefaultDarkPresentationTheme(extendingThemeReference: reference, preview: preview), editing: true, title: nil, accentColor: neutralNightAccentColor, backgroundColors: [], bubbleColors: [neutralOutgoingBubbleColor(dark: true)], animateBubbleColors: false, wallpaper: .color(0x000000))
    } else {
        theme = customizeDefaultDayTheme(theme: makeDefaultDayPresentationTheme(extendingThemeReference: reference, serviceBackgroundColor: serviceBackgroundColor, day: true, preview: preview), editing: true, title: nil, accentColor: nil, outgoingAccentColor: nil, backgroundColors: [], bubbleColors: [neutralOutgoingBubbleColor(dark: false)], animateBubbleColors: false, serviceBackgroundColor: serviceBackgroundColor)
    }
    return neutralizedOutgoingColors(theme)
}

/// Gives your own messages the colors the other side's have: tints derived from a gray bubble are too pale for text,
/// links and controls. The bubble itself keeps its own fill; read checks take the accent, as on Telegram's light bubbles.
func neutralizedOutgoingColors(_ theme: PresentationTheme) -> PresentationTheme {
    let message = theme.chat.message
    let incoming = message.incoming
    let outgoing = message.outgoing.withUpdated(primaryTextColor: incoming.primaryTextColor, secondaryTextColor: incoming.secondaryTextColor, linkTextColor: incoming.linkTextColor, linkHighlightColor: incoming.linkHighlightColor, scamColor: incoming.scamColor, textHighlightColor: incoming.textHighlightColor, accentTextColor: incoming.accentTextColor, accentControlColor: incoming.accentControlColor, accentControlDisabledColor: incoming.accentControlDisabledColor, mediaActiveControlColor: incoming.mediaActiveControlColor, mediaInactiveControlColor: incoming.mediaInactiveControlColor, pendingActivityColor: incoming.pendingActivityColor, fileTitleColor: incoming.fileTitleColor, fileDescriptionColor: incoming.fileDescriptionColor, fileDurationColor: incoming.fileDurationColor, mediaPlaceholderColor: incoming.mediaPlaceholderColor, polls: incoming.polls, textSelectionColor: incoming.textSelectionColor, textSelectionKnobColor: incoming.textSelectionKnobColor)
    return theme.withUpdated(chat: theme.chat.withUpdated(message: message.withUpdated(outgoing: outgoing, outgoingCheckColor: incoming.accentControlColor)))
}

public func makeDefaultPresentationTheme(reference: PresentationBuiltinThemeReference, extendingThemeReference: PresentationThemeReference? = nil, serviceBackgroundColor: UIColor?, preview: Bool = false) -> PresentationTheme {
    let theme: PresentationTheme
    switch reference {
        case .dayClassic:
            theme = makeDefaultDayPresentationTheme(extendingThemeReference: extendingThemeReference, serviceBackgroundColor: serviceBackgroundColor, day: false, preview: preview)
        case .day:
            theme = makeDefaultDayPresentationTheme(extendingThemeReference: extendingThemeReference, serviceBackgroundColor: serviceBackgroundColor, day: true, preview: preview)
        case .night:
            theme = makeDefaultDarkPresentationTheme(extendingThemeReference: extendingThemeReference, preview: preview)
        case .nightAccent:
            theme = makeDefaultDarkTintedPresentationTheme(extendingThemeReference: extendingThemeReference, preview: preview)
        case .neutral:
            theme = makeDefaultNeutralPresentationTheme(dark: false, extendingThemeReference: extendingThemeReference, serviceBackgroundColor: serviceBackgroundColor, preview: preview)
        case .neutralNight:
            theme = makeDefaultNeutralPresentationTheme(dark: true, extendingThemeReference: extendingThemeReference, serviceBackgroundColor: serviceBackgroundColor, preview: preview)
    }
    return theme
}

// URGRAM (XGram design): whole-app post-process. Build 6 only changed
// the chat list visibly because the dark/red look sat behind a manual
// "apply" tap and the chat interior was gated on an already-dark theme.
// Now the design toggle alone carries the look: dark card surfaces,
// crimson accent, red outgoing bubbles, dark-card incoming bubbles and
// date pills, a dark input panel with a crimson action button, and
// matching tab/navigation/list colors — one place, so chat, chat list,
// settings, profile and menus agree.
func urgramXGramChatTheme(_ theme: PresentationTheme) -> PresentationTheme {
    guard UrgramFeatureHooks.xgramDesignEnabled, theme.overallDarkAppearance else {
        return theme
    }
    let card: UIColor = UIColor(rgb: 0x171212)
    let textColor: UIColor = UIColor(rgb: 0xf4dedc)
    let subColor: UIColor = UIColor(rgb: 0xcdbbb9)
    let cardHighlighted: UIColor = UIColor(rgb: 0x231b1b)
    let page: UIColor = UIColor(rgb: 0x000000)
    // User-chosen accent palette (XGram controls): 0 crimson,
    // 1 green, 2 blue, 3 purple, 4 orange.
    // (accent, deep, light-on-dark) — the light variant drives the
    // selected tab, segmented control, section headers, switches and
    // the send button, so picking a color visibly changes the whole
    // interface, not only the outgoing bubbles.
    let accentPalette: [(UInt32, UInt32, UInt32)] = [(0x920019, 0x68000f, 0xffb3ae), (0x30d158, 0x1f9d4d, 0x7ee2a0), (0x0a84ff, 0x0060df, 0x64b5ff), (0xbf5af2, 0x8e2de2, 0xd8a7ff), (0xff9f0a, 0xe07b00, 0xffb340)]
    let accentPair = accentPalette[min(max(Int(UrgramFeatureHooks.xgramAccent), 0), accentPalette.count - 1)]
    let crimson: UIColor = UIColor(rgb: accentPair.0)
    let crimsonDeep: UIColor = UIColor(rgb: accentPair.1)
    let pink: UIColor = UIColor(rgb: accentPair.2)
    let onPink: UIColor = crimsonDeep
    let barAlpha: CGFloat = UrgramFeatureHooks.xgramFrostedBars ? 0.82 : 1.0
    // URGRAM: recolor the whole base theme with the chosen accent
    // first, so every derived color (links, controls, checks,
    // badges, menus, charts, notifications) follows it — not only
    // the parts overridden below.
    let theme = customizeDefaultDarkPresentationTheme(theme: theme, editing: true, title: nil, accentColor: crimson, backgroundColors: [], bubbleColors: [0xff000000 | accentPair.0, 0xff000000 | accentPair.1], animateBubbleColors: false, wallpaper: .color(0x000000))
    let chat = theme.chat
    let incomingBubble: PresentationThemeBubbleColor = chat.message.incoming.bubble.withUpdated(
        withWallpaper: chat.message.incoming.bubble.withWallpaper.withUpdated(fill: [card], highlightedFill: cardHighlighted, stroke: .clear),
        withoutWallpaper: chat.message.incoming.bubble.withoutWallpaper.withUpdated(fill: [card], highlightedFill: cardHighlighted, stroke: .clear))
    let incoming: PresentationThemePartedColors = chat.message.incoming.withUpdated(bubble: incomingBubble, accentTextColor: crimson, accentControlColor: crimson)
    let outgoingBubble: PresentationThemeBubbleColor = chat.message.outgoing.bubble.withUpdated(
        withWallpaper: chat.message.outgoing.bubble.withWallpaper.withUpdated(fill: [crimson, crimsonDeep], highlightedFill: crimsonDeep, stroke: .clear),
        withoutWallpaper: chat.message.outgoing.bubble.withoutWallpaper.withUpdated(fill: [crimson, crimsonDeep], highlightedFill: crimsonDeep, stroke: .clear))
    let outgoing: PresentationThemePartedColors = chat.message.outgoing.withUpdated(bubble: outgoingBubble, primaryTextColor: .white, secondaryTextColor: UIColor(rgb: 0xffffff, alpha: 0.75), linkTextColor: .white, accentTextColor: .white, accentControlColor: .white)
    let pill: UIColor = card
    let service: PresentationThemeServiceMessage = chat.serviceMessage.withUpdated(components: chat.serviceMessage.components.withUpdated(
        withDefaultWallpaper: chat.serviceMessage.components.withDefaultWallpaper.withUpdated(fill: pill, dateFillStatic: pill, dateFillFloating: card),
        withCustomWallpaper: chat.serviceMessage.components.withCustomWallpaper.withUpdated(fill: pill, dateFillStatic: pill, dateFillFloating: card)))
    let inputPanel: PresentationThemeChatInputPanel = chat.inputPanel.withUpdated(
        panelBackgroundColor: UIColor(rgb: 0x000000, alpha: barAlpha),
        panelBackgroundColorNoWallpaper: UIColor(rgb: 0x000000),
        panelSeparatorColor: UIColor(rgb: 0xffffff, alpha: 0.08),
        panelControlAccentColor: crimson,
        panelControlColor: UIColor(rgb: 0xffffff, alpha: 0.85),
        inputBackgroundColor: card,
        inputStrokeColor: UIColor.clear,
        inputPlaceholderColor: subColor,
        inputTextColor: textColor,
        inputControlColor: UIColor(rgb: 0xffffff, alpha: 0.6),
        actionControlFillColor: pink,
        actionControlForegroundColor: onPink,
        mediaRecordingControl: chat.inputPanel.mediaRecordingControl.withUpdated(buttonColor: crimson, activeIconColor: .white))
    let historyNavigation: PresentationThemeChatHistoryNavigation = chat.historyNavigation.withUpdated(fillColor: card, strokeColor: UIColor(rgb: 0xffffff, alpha: 0.1), foregroundColor: .white, badgeBackgroundColor: crimson, badgeStrokeColor: crimson, badgeTextColor: .white)
    let updatedChat: PresentationThemeChat = chat.withUpdated(message: chat.message.withUpdated(incoming: incoming, outgoing: outgoing, outgoingCheckColor: .white), serviceMessage: service, inputPanel: inputPanel, historyNavigation: historyNavigation)
    let tabBar: PresentationThemeRootTabBar = theme.rootController.tabBar.withUpdated(backgroundColor: card, separatorColor: UIColor.clear, iconColor: textColor, selectedIconColor: pink, textColor: subColor, selectedTextColor: pink, badgeBackgroundColor: crimson, badgeStrokeColor: crimson, badgeTextColor: .white)
    let navigationBar: PresentationThemeRootNavigationBar = theme.rootController.navigationBar.withUpdated(buttonColor: textColor, controlColor: textColor, accentTextColor: pink, blurredBackgroundColor: UIColor(rgb: 0x000000, alpha: barAlpha), opaqueBackgroundColor: UIColor(rgb: 0x000000), separatorColor: UIColor(rgb: 0xffffff, alpha: 0.08), badgeBackgroundColor: crimson, badgeStrokeColor: crimson, badgeTextColor: .white, segmentedForegroundColor: pink)
    let searchBar: PresentationThemeNavigationSearchBar = theme.rootController.navigationSearchBar.withUpdated(backgroundColor: UIColor(rgb: 0x000000), accentColor: crimson, inputFillColor: UIColor(rgb: 0x231b1b), inputTextColor: textColor)
    let rootController = PresentationThemeRootController(statusBarStyle: .white, tabBar: tabBar, navigationBar: navigationBar, navigationSearchBar: searchBar, keyboardColor: theme.rootController.keyboardColor)
    let list: PresentationThemeList = theme.list.withUpdated(blocksBackgroundColor: page, modalBlocksBackgroundColor: page, plainBackgroundColor: page, modalPlainBackgroundColor: page, itemPrimaryTextColor: textColor, itemSecondaryTextColor: subColor, itemAccentColor: crimson, itemBlocksBackgroundColor: UrgramFeatureHooks.xgramSettingsCards ? card : page, itemModalBlocksBackgroundColor: UrgramFeatureHooks.xgramSettingsCards ? card : page, itemHighlightedBackgroundColor: cardHighlighted, sectionHeaderTextColor: pink, itemSwitchColors: PresentationThemeSwitch(frameColor: pink, handleColor: onPink, contentColor: pink, positiveColor: pink, negativeColor: subColor))
    let chatList: PresentationThemeChatList = theme.chatList.withUpdated(backgroundColor: UIColor(rgb: 0x000000), itemBackgroundColor: UIColor(rgb: 0x000000), pinnedItemBackgroundColor: UIColor(rgb: 0x000000), itemHighlightedBackgroundColor: cardHighlighted, pinnedItemHighlightedBackgroundColor: UIColor(rgb: 0x171212), checkmarkColor: crimson, unreadBadgeActiveBackgroundColor: crimson, unreadBadgeActiveTextColor: .white, reactionBadgeActiveBackgroundColor: crimson, pinnedBadgeColor: crimson)
    return PresentationTheme(name: theme.name, index: theme.index, referenceTheme: theme.referenceTheme, overallDarkAppearance: true, intro: theme.intro, passcode: theme.passcode, rootController: rootController, list: list, chatList: chatList, chat: updatedChat, actionSheet: theme.actionSheet.withUpdated(opaqueItemBackgroundColor: crimson, itemBackgroundColor: crimson, opaqueItemHighlightedBackgroundColor: crimsonDeep, itemHighlightedBackgroundColor: crimsonDeep, standardActionTextColor: textColor, primaryTextColor: textColor, secondaryTextColor: subColor, controlAccentColor: pink),
        contextMenu: theme.contextMenu.withUpdated(backgroundColor: card, itemBackgroundColor: card, itemHighlightedBackgroundColor: cardHighlighted, primaryColor: textColor, secondaryColor: subColor), inAppNotification: theme.inAppNotification, chart: theme.chart, preview: theme.preview)
}

public func customizePresentationTheme(_ theme: PresentationTheme, editing: Bool, title: String? = nil, accentColor: UIColor?, outgoingAccentColor: UIColor?, backgroundColors: [UInt32], bubbleColors: [UInt32], animateBubbleColors: Bool?, wallpaper: TelegramWallpaper? = nil, baseColor: PresentationThemeBaseColor? = nil) -> PresentationTheme {
    // URGRAM (XGram design): the toggle alone applies the look — a light
    // base theme is rebuilt on the Night base with the crimson accent,
    // red bubbles and the deep-navy gradient wallpaper. Cloud/gift chat
    // themes (editing == false) are left alone.
    if UrgramFeatureHooks.xgramDesignEnabled && editing && !theme.overallDarkAppearance {
        let darkTheme = makeDefaultDarkPresentationTheme(extendingThemeReference: nil, preview: theme.preview)
        let xgramWallpaper: TelegramWallpaper = wallpaper ?? .color(0x000000)
        let accentPalette: [(UInt32, UInt32)] = [(0x920019, 0x68000f), (0x30d158, 0x1f9d4d), (0x0a84ff, 0x0060df), (0xbf5af2, 0x8e2de2), (0xff9f0a, 0xe07b00)]
        let accentPair = accentPalette[min(max(Int(UrgramFeatureHooks.xgramAccent), 0), accentPalette.count - 1)]
        return urgramXGramChatTheme(customizeDefaultDarkPresentationTheme(theme: darkTheme, editing: true, title: title, accentColor: UIColor(rgb: accentPair.0), backgroundColors: [], bubbleColors: [0xff000000 | accentPair.0, 0xff000000 | accentPair.1], animateBubbleColors: false, wallpaper: xgramWallpaper, baseColor: baseColor))
    }
    if accentColor == nil && bubbleColors.isEmpty && backgroundColors.isEmpty && wallpaper == nil {
        return urgramXGramChatTheme(theme)
    }
    switch theme.referenceTheme {
        case .day, .dayClassic, .neutral:
            return urgramXGramChatTheme(customizeDefaultDayTheme(theme: theme, editing: editing, title: title, accentColor: accentColor, outgoingAccentColor: outgoingAccentColor, backgroundColors: backgroundColors, bubbleColors: bubbleColors, animateBubbleColors: animateBubbleColors ?? false, wallpaper: wallpaper, serviceBackgroundColor: nil))
        case .night, .neutralNight:
            return urgramXGramChatTheme(customizeDefaultDarkPresentationTheme(theme: theme, editing: editing, title: title, accentColor: accentColor, backgroundColors: backgroundColors, bubbleColors: bubbleColors, animateBubbleColors: animateBubbleColors ?? false, wallpaper: wallpaper, baseColor: baseColor))
        case .nightAccent:
            return urgramXGramChatTheme(customizeDefaultDarkTintedPresentationTheme(theme: theme, editing: editing, title: title, accentColor: accentColor, backgroundColors: backgroundColors, bubbleColors: bubbleColors, animateBubbleColors: animateBubbleColors ?? false, wallpaper: wallpaper, baseColor: baseColor))
    }
}

public func makePresentationTheme(settings: TelegramThemeSettings, title: String? = nil, serviceBackgroundColor: UIColor? = nil) -> PresentationTheme? {
    let defaultTheme = makeDefaultPresentationTheme(reference: PresentationBuiltinThemeReference(baseTheme: settings.baseTheme), extendingThemeReference: nil, serviceBackgroundColor: serviceBackgroundColor, preview: false)
    return customizePresentationTheme(defaultTheme, editing: true, title: title, accentColor: UIColor(argb: settings.accentColor), outgoingAccentColor: settings.outgoingAccentColor.flatMap { UIColor(argb: $0) }, backgroundColors: [], bubbleColors: settings.messageColors, animateBubbleColors: settings.animateMessageColors, wallpaper: settings.wallpaper)
}

public func makePresentationTheme(cloudTheme: TelegramTheme, dark: Bool = false) -> PresentationTheme? {
    let settings: TelegramThemeSettings?
    if let exactSettings = cloudTheme.settings?.first(where: { dark ? ($0.baseTheme == .night || $0.baseTheme == .tinted) : ($0.baseTheme == .classic || $0.baseTheme == .day) }) {
        settings = exactSettings
    } else if let firstSettings = cloudTheme.settings?.first {
        settings = firstSettings
    } else {
        settings = nil
    }
    guard let settings else {
        return nil
    }
    let defaultTheme = makeDefaultPresentationTheme(reference: PresentationBuiltinThemeReference(baseTheme: settings.baseTheme), extendingThemeReference: .cloud(PresentationCloudTheme(theme: cloudTheme, resolvedWallpaper: nil, creatorAccountId: nil)), serviceBackgroundColor: nil, preview: false)
    return customizePresentationTheme(defaultTheme, editing: true, accentColor: UIColor(argb: settings.accentColor), outgoingAccentColor: settings.outgoingAccentColor.flatMap { UIColor(argb: $0) }, backgroundColors: [], bubbleColors: settings.messageColors, animateBubbleColors: settings.animateMessageColors, wallpaper: settings.wallpaper)
}

public func makePresentationTheme(chatTheme: ChatTheme, dark: Bool = false) -> PresentationTheme? {
    guard case let .gift(_, themeSettings) = chatTheme else {
        return nil
    }
    let settings: TelegramThemeSettings?
    if let exactSettings = themeSettings.first(where: { dark ? ($0.baseTheme == .night || $0.baseTheme == .tinted) : ($0.baseTheme == .classic || $0.baseTheme == .day) }) {
        settings = exactSettings
    } else if let firstSettings = themeSettings.first {
        settings = firstSettings
    } else {
        settings = nil
    }
    guard let settings else {
        return nil
    }
    let defaultTheme = makeDefaultPresentationTheme(reference: PresentationBuiltinThemeReference(baseTheme: settings.baseTheme), serviceBackgroundColor: nil, preview: false)
    let theme = customizePresentationTheme(defaultTheme, editing: false, accentColor: UIColor(rgb: settings.accentColor), outgoingAccentColor: settings.outgoingAccentColor.flatMap { UIColor(rgb: $0) }, backgroundColors: [], bubbleColors: settings.messageColors, animateBubbleColors: settings.animateMessageColors, wallpaper: settings.wallpaper)
    if case let .gift(starGiftValue, _) = chatTheme {
        theme.starGift = starGiftValue
    }
    return theme
}

public func makePresentationTheme(cloudTheme: TelegramTheme, baseTheme: TelegramBaseTheme? = nil) -> PresentationTheme? {
    let settings: TelegramThemeSettings?
    if let exactSettings = cloudTheme.settings?.first(where: { $0.baseTheme == baseTheme }) {
        settings = exactSettings
    } else if let firstSettings = cloudTheme.settings?.first {
        settings = firstSettings
    } else {
        settings = nil
    }
    guard let settings = settings else {
        return nil
    }
    let defaultTheme = makeDefaultPresentationTheme(reference: PresentationBuiltinThemeReference(baseTheme: settings.baseTheme), extendingThemeReference: nil, serviceBackgroundColor: nil, preview: false)
    return customizePresentationTheme(defaultTheme, editing: true, accentColor: UIColor(argb: settings.accentColor), outgoingAccentColor: settings.outgoingAccentColor.flatMap { UIColor(argb: $0) }, backgroundColors: [], bubbleColors: settings.messageColors, animateBubbleColors: settings.animateMessageColors, wallpaper: settings.wallpaper)
}

public func makePresentationTheme(mediaBox: MediaBox, themeReference: PresentationThemeReference, baseTheme: TelegramBaseTheme? = nil, extendingThemeReference: PresentationThemeReference? = nil, accentColor: UIColor? = nil, outgoingAccentColor: UIColor? = nil, backgroundColors: [UInt32] = [], bubbleColors: [UInt32] = [], animateBubbleColors: Bool? = nil, wallpaper: TelegramWallpaper? = nil, baseColor: PresentationThemeBaseColor? = nil, serviceBackgroundColor: UIColor? = nil, preview: Bool = false) -> PresentationTheme? {
    var accentColor = accentColor
    if accentColor == .clear {
        accentColor = nil
    }
    let theme: PresentationTheme
    switch themeReference {
        case let .builtin(reference):
            let defaultTheme = makeDefaultPresentationTheme(reference: reference, extendingThemeReference: extendingThemeReference, serviceBackgroundColor: serviceBackgroundColor, preview: preview)
            // Neutral keeps its gray bubbles under a picked accent, which would otherwise color them.
            if reference.isNeutral && bubbleColors.isEmpty && accentColor != nil {
                let customizedTheme = customizePresentationTheme(defaultTheme, editing: true, accentColor: accentColor, outgoingAccentColor: outgoingAccentColor, backgroundColors: backgroundColors, bubbleColors: [neutralOutgoingBubbleColor(dark: reference == .neutralNight)], animateBubbleColors: animateBubbleColors, wallpaper: wallpaper ?? (reference == .neutralNight ? .color(0x000000) : nil), baseColor: baseColor)
                theme = neutralizedOutgoingColors(customizedTheme)
            } else {
                theme = customizePresentationTheme(defaultTheme, editing: true, accentColor: accentColor, outgoingAccentColor: outgoingAccentColor, backgroundColors: backgroundColors, bubbleColors: bubbleColors, animateBubbleColors: animateBubbleColors, wallpaper: wallpaper, baseColor: baseColor)
            }
        case let .local(info):
            if let path = mediaBox.completedResourcePath(info.resource), let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedRead), let loadedTheme = makePresentationTheme(data: data, themeReference: themeReference, resolvedWallpaper: info.resolvedWallpaper) {
                theme = customizePresentationTheme(loadedTheme, editing: false, accentColor: accentColor, outgoingAccentColor: outgoingAccentColor, backgroundColors: backgroundColors, bubbleColors: bubbleColors, animateBubbleColors: animateBubbleColors, wallpaper: wallpaper)
            } else {
                return nil
            }
        case let .cloud(info):
            let settings: TelegramThemeSettings?
            if let exactSettings = info.theme.settings?.first(where: { $0.baseTheme == baseTheme }) {
                settings = exactSettings
            } else if let firstSettings = info.theme.settings?.first {
                settings = firstSettings
            } else {
                settings = nil
            }
            if let settings = settings {
                if let loadedTheme = makePresentationTheme(mediaBox: mediaBox, themeReference: .builtin(PresentationBuiltinThemeReference(baseTheme: settings.baseTheme)), extendingThemeReference: themeReference, accentColor: accentColor ?? UIColor(argb: settings.accentColor), outgoingAccentColor: outgoingAccentColor ?? settings.outgoingAccentColor.flatMap { UIColor(argb: $0) }, backgroundColors: [], bubbleColors: bubbleColors.isEmpty ? settings.messageColors : bubbleColors, animateBubbleColors: animateBubbleColors ?? settings.animateMessageColors, wallpaper: wallpaper ?? settings.wallpaper, serviceBackgroundColor: serviceBackgroundColor, preview: preview) {
                    theme = loadedTheme
                } else {
                    return nil
                }
            } else if let file = info.theme.file, let path = mediaBox.completedResourcePath(file.resource), let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedRead), let loadedTheme = makePresentationTheme(data: data, themeReference: themeReference, resolvedWallpaper: info.resolvedWallpaper) {
                theme = customizePresentationTheme(loadedTheme, editing: false, accentColor: accentColor, outgoingAccentColor: outgoingAccentColor, backgroundColors: backgroundColors, bubbleColors: bubbleColors, animateBubbleColors: animateBubbleColors, wallpaper: wallpaper)
            } else {
                return nil
            }
    }
    return theme
}

/// The theme with bubble mode off, built once from the mode's own theme choice and recoloured for the plain page. Both
/// presentation-data entry points call it, so the first frame and every later update show the same theme.
public func makeBubblelessPresentationTheme(mediaBox: MediaBox, themeSettings: PresentationThemeSettings, autoNightModeTriggered: Bool) -> PresentationTheme {
    let reference: PresentationThemeReference
    var preferredBaseTheme: TelegramBaseTheme?
    if autoNightModeTriggered {
        reference = themeSettings.currentModeAutomaticThemeSwitchSetting.theme
        if let baseTheme = themeSettings.themePreferredBaseTheme[reference.index], [.night, .tinted].contains(baseTheme) {
            preferredBaseTheme = baseTheme
        } else {
            preferredBaseTheme = .night
        }
    } else {
        reference = themeSettings.currentModeTheme
        if let baseTheme = themeSettings.themePreferredBaseTheme[reference.index], [.classic, .day].contains(baseTheme) {
            preferredBaseTheme = baseTheme
        }
    }
    
    let storedColors = themeSettings.themeSpecificAccentColors[reference.index]
    var colors = storedColors
    // As with bubbles, Night at night without colours of its own takes Telegram's blue.
    if autoNightModeTriggered && reference == .builtin(.night) && colors == nil {
        colors = PresentationThemeAccentColor(baseColor: .blue)
    }
    if let current = colors, current.baseColor == .theme {
        colors = nil
    }
    
    // Outgoing bubbles: the theme's own bubble colours; a builtin theme without colours of its own is light green
    // rather than the colour its wallpaper was made for; Neutral keeps its gray.
    let bubbleColors: [UInt32]
    var wallpaper = colors?.wallpaper
    if let colors, !colors.customBubbleColors.isEmpty {
        bubbleColors = colors.customBubbleColors
    } else if case let .builtin(builtin) = reference, !builtin.isNeutral, storedColors == nil || storedColors?.baseColor == .theme {
        bubbleColors = bubblelessDefaultOutgoingBubbleColors(dark: builtin == .night || builtin == .nightAccent)
        wallpaper = nil
    } else {
        bubbleColors = []
    }
    
    // The recolouring replaces every service colour the plain page shows, so no service colour is derived from a
    // wallpaper here.
    let theme = makePresentationTheme(mediaBox: mediaBox, themeReference: reference, baseTheme: preferredBaseTheme, accentColor: colors?.colorFor(baseTheme: preferredBaseTheme ?? .day), bubbleColors: bubbleColors, wallpaper: wallpaper, baseColor: colors?.baseColor, serviceBackgroundColor: nil) ?? defaultPresentationTheme
    return bubblelessPresentationTheme(theme)
}
