import Foundation
import UIKit
import UniformTypeIdentifiers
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
import ItemListPeerActionItem
import ComponentFlow
import SliderComponent

// URGRAM (build 20): Urgram Studio — design the app's appearance with a live
// preview, save named designs, share a design as a .urgramtheme file and
// import designs shared by others.
//
// Every control here maps to a VERIFIED runtime theme parameter (see
// URGRAM.md "Build 20"):
// - accent color / outgoing bubble colors / chat wallpaper go through
//   PresentationThemeSettings.themeSpecificAccentColors +
//   themeSpecificChatWallpapers, applied with
//   updatePresentationThemeSettingsInteractively — the exact mechanism
//   Telegram's own accent-color flow uses, so the whole app re-themes live.
// - bubble corner radius writes PresentationChatBubbleSettings.mainRadius
//   (auxiliaryRadius = mainRadius / 2, same as BubbleSettingsController).
// Incoming bubble color, message text colors, chat-list / navigation-bar
// backgrounds, "glass intensity" and chat-list density have NO such runtime
// parameter and are deliberately NOT offered.
// URGRAM (Studio V2): also exposed, through the same apply path —
// PresentationThemeSettings.fontSize / listsFontSize (+ useSystemFont),
// largeEmoji, PresentationChatBubbleSettings.mergeBubbleCorners and
// serifMessageFont; one-tap preset designs; and a "Main Interface" section
// whose switches write real preferences directly (stories-bar visibility via
// UrgramSettings.hideStoriesBar, archived-row visibility via
// ChatArchiveSettings.isHiddenByDefault, and the chat-list navigation
// buttons gated in ChatListLocationContext.updateChatList). Glass
// intensity and floating-bar corner shape were re-verified for Studio V2:
// the glass effect is UIKit's fixed UIGlassEffect and the floating bars'
// corner radii are hard-coded per call site — no settings-reachable value
// exists, so neither is offered.

func urgramStudioHexString(_ argb: UInt32) -> String {
    return String(format: "#%06X", argb & 0x00ffffff)
}

func urgramStudioSwatchImage(_ argb: UInt32, diameter: CGFloat = 29.0) -> UIImage? {
    let color = UIColor(argb: argb)
    return generateImage(CGSize(width: diameter, height: diameter), contextGenerator: { size, context in
        context.clear(CGRect(origin: CGPoint(), size: size))
        context.setFillColor(color.cgColor)
        context.fillEllipse(in: CGRect(origin: CGPoint(), size: size))
        context.setStrokeColor(UIColor.black.withAlphaComponent(0.12).cgColor)
        context.setLineWidth(1.0 / UIScreenScale + 0.5)
        context.strokeEllipse(in: CGRect(origin: CGPoint(), size: size).insetBy(dx: 0.5, dy: 0.5))
    })
}

func urgramStudioWallpaper(for design: UrgramThemeDesign) -> TelegramWallpaper? {
    // URGRAM (build 29): design colors are stored as Int32 bit patterns;
    // TelegramWallpaper wants the UInt32 ARGB value.
    switch design.wallpaperMode {
    case 1:
        return .color(UInt32(bitPattern: design.wallpaperColorA))
    case 2:
        return .gradient(TelegramWallpaper.Gradient(id: nil, colors: [UInt32(bitPattern: design.wallpaperColorA), UInt32(bitPattern: design.wallpaperColorB)], settings: WallpaperSettings()))
    default:
        return nil
    }
}

// URGRAM: applies a design through the verified theme path, mirroring
// ThemeSettingsController's accent-apply block step for step (general theme
// reference, validity check via makePresentationTheme, accent entry with the
// wallpaper embedded, colored-index wallpaper entry for builtin themes).
// A photo/file chat wallpaper the user set themselves is not clobbered.
func urgramStudioApplyDesign(context: AccountContext, design: UrgramThemeDesign) {
    let wallpaper = urgramStudioWallpaper(for: design)
    let accentEntry = PresentationThemeAccentColor(index: -1, baseColor: .custom, accentColor: UInt32(bitPattern: design.accentColor), bubbleColors: design.bubbleColors.map { UInt32(bitPattern: $0) }, wallpaper: wallpaper)
    let _ = updatePresentationThemeSettingsInteractively(accountManager: context.sharedContext.accountManager, { current in
        let autoNightModeTriggered = context.sharedContext.currentPresentationData.with { $0 }.autoNightModeTriggered
        var currentTheme = current.currentModeTheme
        if autoNightModeTriggered {
            currentTheme = current.currentModeAutomaticThemeSwitchSetting.theme
        }

        let generalThemeReference: PresentationThemeReference
        if design.id == "preset-xgram" {
            // URGRAM (XGram design): the look is a dark design — apply
            // it on the Night base so chat list, tab glass and headers
            // go dark with the crimson accent.
            generalThemeReference = .builtin(.night)
        } else if case let .cloud(theme) = currentTheme, let settings = theme.theme.settings?.first {
            generalThemeReference = .builtin(PresentationBuiltinThemeReference(baseTheme: settings.baseTheme))
        } else {
            generalThemeReference = currentTheme
        }

        guard let _ = makePresentationTheme(mediaBox: context.sharedContext.accountManager.mediaBox, themeReference: generalThemeReference, accentColor: accentEntry.color, wallpaper: wallpaper, baseColor: accentEntry.baseColor) else {
            return current
        }

        var updatedTheme = current.currentModeTheme
        var updatedAutomaticThemeSwitchSetting = current.currentModeAutomaticThemeSwitchSetting
        if autoNightModeTriggered {
            updatedAutomaticThemeSwitchSetting.theme = generalThemeReference
        } else {
            updatedTheme = generalThemeReference
        }

        var updated = current
        updated.currentModeTheme = updatedTheme
        updated.currentModeAutomaticThemeSwitchSetting = updatedAutomaticThemeSwitchSetting
        updated.themeSpecificAccentColors[generalThemeReference.index] = accentEntry.withUpdatedWallpaper(wallpaper)
        if case .builtin = generalThemeReference {
            let coloredIndex = coloredThemeIndex(reference: generalThemeReference, accentColor: accentEntry)
            if let existingWallpaper = current.themeSpecificChatWallpapers[coloredIndex] {
                if existingWallpaper.isColorOrGradient || existingWallpaper.isPattern || existingWallpaper.isBuiltin {
                    updated.themeSpecificChatWallpapers[coloredIndex] = wallpaper
                }
            } else {
                updated.themeSpecificChatWallpapers[coloredIndex] = wallpaper
            }
        }
        updated.chatBubbleSettings.mainRadius = design.bubbleRadius
        updated.chatBubbleSettings.auxiliaryRadius = design.bubbleRadius / 2
        // URGRAM (Studio V2): the remaining verified PresentationThemeSettings
        // parameters. Font sizes share the single useSystemFont switch in the
        // runtime (PresentationData.resolveFontSize), so a design stores both
        // sizes; -1 means "follow the system size". Fields left nil by older
        // (build 20–23) designs do not touch the current values.
        if let chatFontSize = design.chatFontSize {
            if chatFontSize < 0 {
                updated.useSystemFont = true
            } else if let fontSize = PresentationFontSize(rawValue: chatFontSize) {
                updated.fontSize = fontSize
                updated.useSystemFont = false
            }
        }
        if let listFontSize = design.listFontSize {
            if listFontSize < 0 {
                updated.useSystemFont = true
            } else if let fontSize = PresentationFontSize(rawValue: listFontSize) {
                updated.listsFontSize = fontSize
                updated.useSystemFont = false
            }
        }
        if let largeEmoji = design.largeEmoji {
            updated.largeEmoji = largeEmoji
        }
        if let mergeBubbleCorners = design.mergeBubbleCorners {
            updated.chatBubbleSettings.mergeBubbleCorners = mergeBubbleCorners
        }
        if let serifMessageFont = design.serifMessageFont {
            updated.chatBubbleSettings.serifMessageFont = serifMessageFont
        }
        return updated
    }).startStandalone()

    UrgramSettingsStore.shared.update { settings in
        settings.studioActiveDesignId = design.id.isEmpty ? nil : design.id
    }
}

// URGRAM: removes the Studio's accent/wallpaper entries for the current
// theme and restores the default bubble radius (16/8, the codebase default).
func urgramStudioResetAppearance(context: AccountContext) {
    let _ = updatePresentationThemeSettingsInteractively(accountManager: context.sharedContext.accountManager, { current in
        var currentTheme = current.currentModeTheme
        if context.sharedContext.currentPresentationData.with({ $0 }).autoNightModeTriggered {
            currentTheme = current.currentModeAutomaticThemeSwitchSetting.theme
        }

        let generalThemeReference: PresentationThemeReference
        if case let .cloud(theme) = currentTheme, let settings = theme.theme.settings?.first {
            generalThemeReference = .builtin(PresentationBuiltinThemeReference(baseTheme: settings.baseTheme))
        } else {
            generalThemeReference = currentTheme
        }

        var updated = current
        updated.themeSpecificAccentColors[generalThemeReference.index] = nil
        if case .builtin = generalThemeReference {
            updated.themeSpecificChatWallpapers[coloredThemeIndex(reference: generalThemeReference, accentColor: nil)] = nil
            updated.themeSpecificChatWallpapers[generalThemeReference.index] = nil
        }
        updated.chatBubbleSettings.mainRadius = 16
        updated.chatBubbleSettings.auxiliaryRadius = 8
        // URGRAM (Studio V2): restore the remaining parameters to the
        // PresentationThemeSettings.defaultSettings values.
        updated.useSystemFont = true
        updated.fontSize = .regular
        updated.listsFontSize = .regular
        updated.largeEmoji = true
        updated.chatBubbleSettings.mergeBubbleCorners = true
        updated.chatBubbleSettings.serifMessageFont = false
        return updated
    }).startStandalone()

    UrgramSettingsStore.shared.update { settings in
        settings.studioActiveDesignId = nil
    }
}

// URGRAM (build 44): the accent colour is picked from an inline
// strip of circles (the same strip component as the ready designs),
// not by pushing the colour editor. Ten curated colours; tapping one
// applies it live through the studio apply path, and the «لون مخصص»
// row under the strip still opens the full editor for fine-tuning.
private let urgramStudioAccentPalette: [Int32] = [
    Int32(bitPattern: 0xff2aabee),
    Int32(bitPattern: 0xff00c2e8),
    Int32(bitPattern: 0xff00b894),
    Int32(bitPattern: 0xff4dcc5e),
    Int32(bitPattern: 0xffffd60a),
    Int32(bitPattern: 0xffff9500),
    Int32(bitPattern: 0xfff55783),
    Int32(bitPattern: 0xffff3b30),
    Int32(bitPattern: 0xff7b2ff7),
    Int32(bitPattern: 0xff5e5ce6)
]

// URGRAM (Studio V2): ready-made designs, applied in one tap through the
// same apply path as saved designs. Values are ordinary UrgramThemeDesign
// values (ARGB colors; wallpaper mode 1 = solid, 2 = gradient).
private struct UrgramStudioPreset {
    let design: UrgramThemeDesign
    let en: String
    let ar: String
}

// URGRAM (XGram design, 2026-12-29): the XGram v0.30.0 look as a
// one-tap design — crimson accent, deep-navy gradient chat wallpaper,
// generous 20pt bubble radius with merged corners. Applied through
// the same verified theme path as every Studio design.
let urgramXGramDesign = UrgramThemeDesign(id: "preset-xgram", name: "Urgram", accentColor: Int32(bitPattern: 0xffff3b30), bubbleColors: [Int32(bitPattern: 0xffff5a4e), Int32(bitPattern: 0xffe02b20)], wallpaperMode: 2, wallpaperColorA: Int32(bitPattern: 0xff0b0e1a), wallpaperColorB: Int32(bitPattern: 0xff1b1b21), bubbleRadius: 20, largeEmoji: true, mergeBubbleCorners: true)

private let urgramStudioPresets: [UrgramStudioPreset] = [
    UrgramStudioPreset(design: urgramXGramDesign, en: "Urgram", ar: "Urgram"),
    UrgramStudioPreset(design: UrgramThemeDesign(id: "preset-ocean", name: "Ocean", accentColor: Int32(bitPattern: 0xff0077b6), bubbleColors: [Int32(bitPattern: 0xff00b4d8), Int32(bitPattern: 0xff0077b6)], wallpaperMode: 2, wallpaperColorA: Int32(bitPattern: 0xff03045e), wallpaperColorB: Int32(bitPattern: 0xff0077b6), bubbleRadius: 18), en: "Ocean", ar: "المحيط"),
    UrgramStudioPreset(design: UrgramThemeDesign(id: "preset-sunset", name: "Sunset", accentColor: Int32(bitPattern: 0xffff7b54), bubbleColors: [Int32(bitPattern: 0xffffb26b), Int32(bitPattern: 0xffff7b54)], wallpaperMode: 2, wallpaperColorA: Int32(bitPattern: 0xff2d4059), wallpaperColorB: Int32(bitPattern: 0xffff7b54), bubbleRadius: 16), en: "Sunset", ar: "الغروب"),
    UrgramStudioPreset(design: UrgramThemeDesign(id: "preset-forest", name: "Forest", accentColor: Int32(bitPattern: 0xff2e933c), bubbleColors: [Int32(bitPattern: 0xff6bcb77), Int32(bitPattern: 0xff2e933c)], wallpaperMode: 2, wallpaperColorA: Int32(bitPattern: 0xff0b3d2e), wallpaperColorB: Int32(bitPattern: 0xff2e933c), bubbleRadius: 14), en: "Forest", ar: "الغابة"),
    UrgramStudioPreset(design: UrgramThemeDesign(id: "preset-rose", name: "Rose", accentColor: Int32(bitPattern: 0xffe75480), bubbleColors: [Int32(bitPattern: 0xffff9fb2), Int32(bitPattern: 0xffe75480)], wallpaperMode: 2, wallpaperColorA: Int32(bitPattern: 0xff3a1c40), wallpaperColorB: Int32(bitPattern: 0xffe75480), bubbleRadius: 20), en: "Rose", ar: "الورد"),
    UrgramStudioPreset(design: UrgramThemeDesign(id: "preset-midnight", name: "Midnight", accentColor: Int32(bitPattern: 0xff5e5ce6), bubbleColors: [Int32(bitPattern: 0xff4a4a8a), Int32(bitPattern: 0xff2c2c54)], wallpaperMode: 2, wallpaperColorA: Int32(bitPattern: 0xff0f0f1e), wallpaperColorB: Int32(bitPattern: 0xff23233a), bubbleRadius: 12, mergeBubbleCorners: true), en: "Midnight", ar: "منتصف الليل"),
    UrgramStudioPreset(design: UrgramThemeDesign(id: "preset-sand", name: "Sand", accentColor: Int32(bitPattern: 0xffb08968), bubbleColors: [Int32(bitPattern: 0xffddbea9), Int32(bitPattern: 0xffb08968)], wallpaperMode: 1, wallpaperColorA: Int32(bitPattern: 0xffede0d4), wallpaperColorB: Int32(bitPattern: 0xffede0d4), bubbleRadius: 16), en: "Sand", ar: "الرمال")
]

// URGRAM (Studio V2): display name for a stored font-size raw value
// (-1 = follow the system size, otherwise a PresentationFontSize raw value).
func urgramStudioFontSizeName(_ rawValue: Int32, isArabic: Bool) -> String {
    switch rawValue {
    case -1:
        return isArabic ? "حجم النظام" : "System Size"
    case 0:
        return isArabic ? "صغير جدًا" : "Extra Small"
    case 1:
        return isArabic ? "صغير" : "Small"
    case 2:
        return isArabic ? "عادي" : "Regular"
    case 6:
        return isArabic ? "متوسط" : "Medium"
    case 3:
        return isArabic ? "كبير" : "Large"
    case 4:
        return isArabic ? "كبير جدًا" : "Extra Large"
    case 5:
        return isArabic ? "الأكبر" : "Largest"
    default:
        return isArabic ? "عادي" : "Regular"
    }
}

// URGRAM (Studio V2): tap-to-cycle order for the font-size rows.
func urgramStudioNextFontSizeRaw(_ rawValue: Int32) -> Int32 {
    let order: [Int32] = [-1, 0, 1, 2, 6, 3, 4, 5]
    if let index = order.firstIndex(of: rawValue), index + 1 < order.count {
        return order[index + 1]
    }
    return order[0]
}

// URGRAM (ambience — snow): display name for a snow intensity value
// (0 = light, 1 = medium, 2 = heavy).
func urgramStudioSnowIntensityName(_ value: Int32, isArabic: Bool) -> String {
    switch value {
    case 2:
        return isArabic ? "كثيف" : "Heavy"
    case 1:
        return isArabic ? "متوسط" : "Medium"
    default:
        return isArabic ? "خفيف" : "Light"
    }
}

// URGRAM: a titled continuous slider row, adapted from
// ThemeSettingsBrightnessItem (same node/block-background handling) with a
// text label instead of the min/max icons.
final class UrgramStudioSliderItem: ListViewItem, ItemListItem {
    let systemStyle: ItemListSystemStyle
    let theme: PresentationTheme
    let title: String
    let value: CGFloat
    let sectionId: ItemListSectionId
    let updated: (CGFloat) -> Void

    init(systemStyle: ItemListSystemStyle = .legacy, theme: PresentationTheme, title: String, value: CGFloat, sectionId: ItemListSectionId, updated: @escaping (CGFloat) -> Void) {
        self.systemStyle = systemStyle
        self.theme = theme
        self.title = title
        self.value = value
        self.sectionId = sectionId
        self.updated = updated
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = UrgramStudioSliderItemNode()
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
            if let nodeValue = node() as? UrgramStudioSliderItemNode {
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
}

final class UrgramStudioSliderItemNode: ListViewItemNode {
    private let backgroundNode: ASDisplayNode
    private let topStripeNode: ASDisplayNode
    private let bottomStripeNode: ASDisplayNode
    private let maskNode: ASImageNode

    private let titleNode: ASTextNode
    private let slider = ComponentView<Empty>()

    private var item: UrgramStudioSliderItem?
    private var layoutParams: ListViewItemLayoutParams?

    init() {
        self.backgroundNode = ASDisplayNode()
        self.backgroundNode.isLayerBacked = true

        self.topStripeNode = ASDisplayNode()
        self.topStripeNode.isLayerBacked = true

        self.bottomStripeNode = ASDisplayNode()
        self.bottomStripeNode.isLayerBacked = true

        self.maskNode = ASImageNode()

        self.titleNode = ASTextNode()
        self.titleNode.displaysAsynchronously = false
        self.titleNode.maximumNumberOfLines = 1
        self.titleNode.truncationMode = .byTruncatingTail

        super.init(layerBacked: false)

        self.addSubnode(self.titleNode)
    }

    func asyncLayout() -> (_ item: UrgramStudioSliderItem, _ params: ListViewItemLayoutParams, _ neighbors: ItemListNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        return { [weak self] item, params, neighbors in
            let contentSize: CGSize
            let insets: UIEdgeInsets
            let separatorHeight = UIScreenPixel
            let separatorRightInset: CGFloat = item.systemStyle == .glass ? 16.0 : 0.0

            contentSize = CGSize(width: params.width, height: 52.0)
            insets = itemListNeighborsGroupedInsets(neighbors, params)

            let layout = ListViewItemNodeLayout(contentSize: contentSize, insets: insets)
            let layoutSize = layout.size

            return (layout, { [weak self] in
                if let strongSelf = self {
                    strongSelf.item = item
                    strongSelf.layoutParams = params

                    strongSelf.backgroundNode.backgroundColor = item.theme.list.itemBlocksBackgroundColor
                    strongSelf.topStripeNode.backgroundColor = item.theme.list.itemBlocksSeparatorColor
                    strongSelf.bottomStripeNode.backgroundColor = item.theme.list.itemBlocksSeparatorColor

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
                    let bottomStripeInset: CGFloat
                    let bottomStripeOffset: CGFloat
                    switch neighbors.bottom {
                        case .sameSection(false):
                            bottomStripeInset = params.leftInset + 16.0
                            bottomStripeOffset = -separatorHeight
                            strongSelf.bottomStripeNode.isHidden = false
                        default:
                            bottomStripeInset = 0.0
                            bottomStripeOffset = 0.0
                            hasBottomCorners = true
                            strongSelf.bottomStripeNode.isHidden = hasCorners
                    }

                    strongSelf.maskNode.image = hasCorners ? PresentationResourcesItemList.cornersImage(item.theme, top: hasTopCorners, bottom: hasBottomCorners, glass: item.systemStyle == .glass) : nil

                    strongSelf.backgroundNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: contentSize.height + min(insets.top, separatorHeight) + min(insets.bottom, separatorHeight)))
                    strongSelf.maskNode.frame = strongSelf.backgroundNode.frame.inset(by: UIEdgeInsets(top: 0.0, left: params.leftInset, bottom: 0.0, right: params.rightInset))
                    strongSelf.topStripeNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: layoutSize.width, height: separatorHeight))
                    strongSelf.bottomStripeNode.frame = CGRect(origin: CGPoint(x: bottomStripeInset, y: contentSize.height + bottomStripeOffset), size: CGSize(width: layoutSize.width - bottomStripeInset - params.rightInset - separatorRightInset, height: separatorHeight))

                    strongSelf.titleNode.attributedText = NSAttributedString(string: item.title, font: Font.regular(15.0), textColor: item.theme.list.itemPrimaryTextColor)
                    strongSelf.titleNode.frame = CGRect(origin: CGPoint(x: params.leftInset + 16.0, y: 16.0), size: CGSize(width: 92.0, height: 20.0))

                    let sliderX = params.leftInset + 16.0 + 92.0 + 8.0
                    let sliderSize = strongSelf.slider.update(
                        transition: .immediate,
                        component: AnyComponent(
                            SliderComponent(
                                content: .continuous(.init(
                                    value: item.value,
                                    minValue: nil,
                                    range: 0.0 ... 1.0,
                                    valueUpdated: { [weak self] value in
                                        self?.item?.updated(value)
                                    }
                                )),
                                useNative: true,
                                trackBackgroundColor: item.theme.list.itemSwitchColors.frameColor,
                                trackForegroundColor: item.theme.list.itemAccentColor
                            )
                        ),
                        environment: {},
                        containerSize: CGSize(width: params.width - sliderX - params.rightInset - 16.0, height: 44.0)
                    )
                    if let sliderView = strongSelf.slider.view {
                        if sliderView.superview == nil {
                            strongSelf.view.addSubview(sliderView)
                        }
                        sliderView.frame = CGRect(origin: CGPoint(x: sliderX, y: 4.0), size: sliderSize)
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

// URGRAM: a fake chat-list row rendered from the PREVIEW theme's real
// chat-list colors (title / message / date / unread badge / avatar accent),
// so the accent color's effect on the chat list is visible in the preview.
final class UrgramStudioChatListPreviewItem: ListViewItem, ItemListItem {
    let systemStyle: ItemListSystemStyle
    let theme: PresentationTheme
    let titleText: String
    let messageText: String
    let sectionId: ItemListSectionId

    init(systemStyle: ItemListSystemStyle = .legacy, theme: PresentationTheme, titleText: String, messageText: String, sectionId: ItemListSectionId) {
        self.systemStyle = systemStyle
        self.theme = theme
        self.titleText = titleText
        self.messageText = messageText
        self.sectionId = sectionId
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = UrgramStudioChatListPreviewItemNode()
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
            if let nodeValue = node() as? UrgramStudioChatListPreviewItemNode {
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
}

final class UrgramStudioChatListPreviewItemNode: ListViewItemNode {
    private let backgroundNode: ASDisplayNode
    private let topStripeNode: ASDisplayNode
    private let bottomStripeNode: ASDisplayNode
    private let maskNode: ASImageNode

    private let avatarNode: ASImageNode
    private let initialNode: ASTextNode
    private let titleNode: ASTextNode
    private let messageNode: ASTextNode
    private let timeNode: ASTextNode
    private let badgeNode: ASImageNode
    private let badgeTextNode: ASTextNode

    private var item: UrgramStudioChatListPreviewItem?
    private var layoutParams: ListViewItemLayoutParams?

    init() {
        self.backgroundNode = ASDisplayNode()
        self.backgroundNode.isLayerBacked = true

        self.topStripeNode = ASDisplayNode()
        self.topStripeNode.isLayerBacked = true

        self.bottomStripeNode = ASDisplayNode()
        self.bottomStripeNode.isLayerBacked = true

        self.maskNode = ASImageNode()

        self.avatarNode = ASImageNode()
        self.avatarNode.displaysAsynchronously = false
        self.avatarNode.displayWithoutProcessing = true

        self.initialNode = ASTextNode()
        self.initialNode.displaysAsynchronously = false
        self.initialNode.maximumNumberOfLines = 1

        self.titleNode = ASTextNode()
        self.titleNode.displaysAsynchronously = false
        self.titleNode.maximumNumberOfLines = 1
        self.titleNode.truncationMode = .byTruncatingTail

        self.messageNode = ASTextNode()
        self.messageNode.displaysAsynchronously = false
        self.messageNode.maximumNumberOfLines = 1
        self.messageNode.truncationMode = .byTruncatingTail

        self.timeNode = ASTextNode()
        self.timeNode.displaysAsynchronously = false
        self.timeNode.maximumNumberOfLines = 1

        self.badgeNode = ASImageNode()
        self.badgeNode.displaysAsynchronously = false
        self.badgeNode.displayWithoutProcessing = true

        self.badgeTextNode = ASTextNode()
        self.badgeTextNode.displaysAsynchronously = false
        self.badgeTextNode.maximumNumberOfLines = 1

        super.init(layerBacked: false)

        self.addSubnode(self.avatarNode)
        self.addSubnode(self.initialNode)
        self.addSubnode(self.titleNode)
        self.addSubnode(self.messageNode)
        self.addSubnode(self.timeNode)
        self.addSubnode(self.badgeNode)
        self.addSubnode(self.badgeTextNode)
    }

    func asyncLayout() -> (_ item: UrgramStudioChatListPreviewItem, _ params: ListViewItemLayoutParams, _ neighbors: ItemListNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        return { [weak self] item, params, neighbors in
            let contentSize: CGSize
            let insets: UIEdgeInsets
            let separatorHeight = UIScreenPixel
            let separatorRightInset: CGFloat = item.systemStyle == .glass ? 16.0 : 0.0

            contentSize = CGSize(width: params.width, height: 66.0)
            insets = itemListNeighborsGroupedInsets(neighbors, params)

            let layout = ListViewItemNodeLayout(contentSize: contentSize, insets: insets)
            let layoutSize = layout.size

            return (layout, { [weak self] in
                if let strongSelf = self {
                    strongSelf.item = item
                    strongSelf.layoutParams = params

                    strongSelf.backgroundNode.backgroundColor = item.theme.chatList.itemBackgroundColor
                    strongSelf.topStripeNode.backgroundColor = item.theme.list.itemBlocksSeparatorColor
                    strongSelf.bottomStripeNode.backgroundColor = item.theme.list.itemBlocksSeparatorColor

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
                    let bottomStripeInset: CGFloat
                    let bottomStripeOffset: CGFloat
                    switch neighbors.bottom {
                        case .sameSection(false):
                            bottomStripeInset = params.leftInset + 16.0
                            bottomStripeOffset = -separatorHeight
                            strongSelf.bottomStripeNode.isHidden = false
                        default:
                            bottomStripeInset = 0.0
                            bottomStripeOffset = 0.0
                            hasBottomCorners = true
                            strongSelf.bottomStripeNode.isHidden = hasCorners
                    }

                    strongSelf.maskNode.image = hasCorners ? PresentationResourcesItemList.cornersImage(item.theme, top: hasTopCorners, bottom: hasBottomCorners, glass: item.systemStyle == .glass) : nil

                    strongSelf.backgroundNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: contentSize.height + min(insets.top, separatorHeight) + min(insets.bottom, separatorHeight)))
                    strongSelf.maskNode.frame = strongSelf.backgroundNode.frame.inset(by: UIEdgeInsets(top: 0.0, left: params.leftInset, bottom: 0.0, right: params.rightInset))
                    strongSelf.topStripeNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: layoutSize.width, height: separatorHeight))
                    strongSelf.bottomStripeNode.frame = CGRect(origin: CGPoint(x: bottomStripeInset, y: contentSize.height + bottomStripeOffset), size: CGSize(width: layoutSize.width - bottomStripeInset - params.rightInset - separatorRightInset, height: separatorHeight))

                    let contentLeft = params.leftInset + 14.0
                    let contentRight = params.width - params.rightInset - 14.0
                    let avatarSize: CGFloat = 46.0
                    let avatarFrame = CGRect(origin: CGPoint(x: contentLeft, y: (contentSize.height - avatarSize) / 2.0), size: CGSize(width: avatarSize, height: avatarSize))
                    strongSelf.avatarNode.image = generateImage(avatarFrame.size, contextGenerator: { size, context in
                        context.clear(CGRect(origin: CGPoint(), size: size))
                        context.setFillColor(item.theme.list.itemAccentColor.cgColor)
                        context.fillEllipse(in: CGRect(origin: CGPoint(), size: size))
                    })
                    strongSelf.avatarNode.frame = avatarFrame
                    strongSelf.initialNode.attributedText = NSAttributedString(string: "U", font: Font.semibold(19.0), textColor: .white, paragraphAlignment: .center)
                    strongSelf.initialNode.frame = CGRect(origin: CGPoint(x: avatarFrame.minX, y: avatarFrame.minY + 12.0), size: CGSize(width: avatarFrame.width, height: 24.0))

                    let textLeft = avatarFrame.maxX + 11.0
                    let timeWidth: CGFloat = 44.0
                    strongSelf.titleNode.attributedText = NSAttributedString(string: item.titleText, font: Font.semibold(16.0), textColor: item.theme.chatList.titleColor)
                    strongSelf.titleNode.frame = CGRect(origin: CGPoint(x: textLeft, y: 11.0), size: CGSize(width: contentRight - timeWidth - 6.0 - textLeft, height: 20.0))
                    strongSelf.messageNode.attributedText = NSAttributedString(string: item.messageText, font: Font.regular(14.0), textColor: item.theme.chatList.messageTextColor)
                    strongSelf.messageNode.frame = CGRect(origin: CGPoint(x: textLeft, y: 35.0), size: CGSize(width: contentRight - 30.0 - textLeft, height: 18.0))
                    strongSelf.timeNode.attributedText = NSAttributedString(string: "12:30", font: Font.regular(13.0), textColor: item.theme.chatList.dateTextColor, paragraphAlignment: .right)
                    strongSelf.timeNode.frame = CGRect(origin: CGPoint(x: contentRight - timeWidth, y: 12.0), size: CGSize(width: timeWidth, height: 17.0))

                    let badgeSize = CGSize(width: 20.0, height: 18.0)
                    let badgeFrame = CGRect(origin: CGPoint(x: contentRight - badgeSize.width, y: 36.0), size: badgeSize)
                    strongSelf.badgeNode.image = generateImage(badgeSize, contextGenerator: { size, context in
                        context.clear(CGRect(origin: CGPoint(), size: size))
                        context.setFillColor(item.theme.chatList.unreadBadgeActiveBackgroundColor.cgColor)
                        let path = CGPath(roundedRect: CGRect(origin: CGPoint(), size: size), cornerWidth: size.height / 2.0, cornerHeight: size.height / 2.0, transform: nil)
                        context.addPath(path)
                        context.fillPath()
                    })
                    strongSelf.badgeNode.frame = badgeFrame
                    strongSelf.badgeTextNode.attributedText = NSAttributedString(string: "3", font: Font.semibold(12.0), textColor: item.theme.chatList.unreadBadgeActiveTextColor, paragraphAlignment: .center)
                    strongSelf.badgeTextNode.frame = CGRect(origin: CGPoint(x: badgeFrame.minX, y: badgeFrame.minY + 2.0), size: CGSize(width: badgeFrame.width, height: 15.0))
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

// URGRAM (build 43): the ready designs as ONE horizontal strip of
// colour circles — a thin rectangular row, colours only, no names or
// captions (the user's hand-drawn layout; the six tall rows are gone).
// The tree's own horizontal colour component (ThemeSettingsAccentColorItem)
// is a full rotated ListView bound to the theme accent-editing flow —
// it cannot apply a UrgramThemeDesign preset — so the strip is this
// small dedicated item, patterned on the two custom items above.
// Tapping a circle applies that preset immediately (the entry wires
// it to the same applyPreset path the rows used); the applied
// preset's circle is ringed with the theme accent colour.
final class UrgramStudioPresetsStripItem: ListViewItem, ItemListItem {
    let systemStyle: ItemListSystemStyle
    let theme: PresentationTheme
    let colors: [Int32]
    let selectedIndex: Int
    let sectionId: ItemListSectionId
    let action: (Int) -> Void

    init(systemStyle: ItemListSystemStyle = .legacy, theme: PresentationTheme, colors: [Int32], selectedIndex: Int, sectionId: ItemListSectionId, action: @escaping (Int) -> Void) {
        self.systemStyle = systemStyle
        self.theme = theme
        self.colors = colors
        self.selectedIndex = selectedIndex
        self.sectionId = sectionId
        self.action = action
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = UrgramStudioPresetsStripItemNode()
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
            if let nodeValue = node() as? UrgramStudioPresetsStripItemNode {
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
}

private func urgramStudioPresetCircleImage(argb: Int32, selected: Bool, ringColor: UIColor) -> UIImage? {
    let diameter: CGFloat = selected ? 34.0 : 30.0
    return generateImage(CGSize(width: diameter, height: diameter), contextGenerator: { size, context in
        context.clear(CGRect(origin: CGPoint(), size: size))
        if selected {
            context.setStrokeColor(ringColor.cgColor)
            context.setLineWidth(2.5)
            context.strokeEllipse(in: CGRect(origin: CGPoint(), size: size).insetBy(dx: 1.5, dy: 1.5))
            context.setFillColor(UIColor(argb: UInt32(bitPattern: argb)).cgColor)
            context.fillEllipse(in: CGRect(origin: CGPoint(), size: size).insetBy(dx: 5.0, dy: 5.0))
        } else {
            context.setFillColor(UIColor(argb: UInt32(bitPattern: argb)).cgColor)
            context.fillEllipse(in: CGRect(origin: CGPoint(), size: size))
            context.setStrokeColor(UIColor.black.withAlphaComponent(0.12).cgColor)
            context.setLineWidth(1.0 / UIScreenScale + 0.5)
            context.strokeEllipse(in: CGRect(origin: CGPoint(), size: size).insetBy(dx: 0.5, dy: 0.5))
        }
    })
}

final class UrgramStudioPresetsStripItemNode: ListViewItemNode {
    private let backgroundNode: ASDisplayNode
    private let topStripeNode: ASDisplayNode
    private let bottomStripeNode: ASDisplayNode
    private let maskNode: ASImageNode

    private var circleNodes: [ASButtonNode] = []

    private var item: UrgramStudioPresetsStripItem?

    init() {
        self.backgroundNode = ASDisplayNode()
        self.backgroundNode.isLayerBacked = true

        self.topStripeNode = ASDisplayNode()
        self.topStripeNode.isLayerBacked = true

        self.bottomStripeNode = ASDisplayNode()
        self.bottomStripeNode.isLayerBacked = true

        self.maskNode = ASImageNode()

        super.init(layerBacked: false)
    }

    @objc private func circleTapped(_ node: ASButtonNode) {
        guard let item = self.item, let index = self.circleNodes.firstIndex(where: { $0 === node }), index < item.colors.count else {
            return
        }
        item.action(index)
    }

    func asyncLayout() -> (_ item: UrgramStudioPresetsStripItem, _ params: ListViewItemLayoutParams, _ neighbors: ItemListNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        return { [weak self] item, params, neighbors in
            let contentSize: CGSize
            let insets: UIEdgeInsets
            let separatorHeight = UIScreenPixel
            let separatorRightInset: CGFloat = item.systemStyle == .glass ? 16.0 : 0.0

            contentSize = CGSize(width: params.width, height: 52.0)
            insets = itemListNeighborsGroupedInsets(neighbors, params)

            let layout = ListViewItemNodeLayout(contentSize: contentSize, insets: insets)
            let layoutSize = layout.size

            return (layout, { [weak self] in
                if let strongSelf = self {
                    strongSelf.item = item

                    strongSelf.backgroundNode.backgroundColor = item.theme.list.itemBlocksBackgroundColor
                    strongSelf.topStripeNode.backgroundColor = item.theme.list.itemBlocksSeparatorColor
                    strongSelf.bottomStripeNode.backgroundColor = item.theme.list.itemBlocksSeparatorColor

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
                    let bottomStripeInset: CGFloat
                    let bottomStripeOffset: CGFloat
                    switch neighbors.bottom {
                        case .sameSection(false):
                            bottomStripeInset = params.leftInset + 16.0
                            bottomStripeOffset = -separatorHeight
                            strongSelf.bottomStripeNode.isHidden = false
                        default:
                            bottomStripeInset = 0.0
                            bottomStripeOffset = 0.0
                            hasBottomCorners = true
                            strongSelf.bottomStripeNode.isHidden = hasCorners
                    }

                    strongSelf.maskNode.image = hasCorners ? PresentationResourcesItemList.cornersImage(item.theme, top: hasTopCorners, bottom: hasBottomCorners, glass: item.systemStyle == .glass) : nil

                    strongSelf.backgroundNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: contentSize.height + min(insets.top, separatorHeight) + min(insets.bottom, separatorHeight)))
                    strongSelf.maskNode.frame = strongSelf.backgroundNode.frame.inset(by: UIEdgeInsets(top: 0.0, left: params.leftInset, bottom: 0.0, right: params.rightInset))
                    strongSelf.topStripeNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: layoutSize.width, height: separatorHeight))
                    strongSelf.bottomStripeNode.frame = CGRect(origin: CGPoint(x: bottomStripeInset, y: contentSize.height + bottomStripeOffset), size: CGSize(width: layoutSize.width - bottomStripeInset - params.rightInset - separatorRightInset, height: separatorHeight))

                    while strongSelf.circleNodes.count < item.colors.count {
                        let circleNode = ASButtonNode()
                        circleNode.displaysAsynchronously = false
                        circleNode.addTarget(strongSelf, action: #selector(strongSelf.circleTapped(_:)), forControlEvents: .touchUpInside)
                        strongSelf.addSubnode(circleNode)
                        strongSelf.circleNodes.append(circleNode)
                    }
                    let contentWidth = params.width - params.leftInset - params.rightInset
                    let sidePadding: CGFloat = 16.0
                    let slotWidth = item.colors.isEmpty ? 0.0 : (contentWidth - sidePadding * 2.0) / CGFloat(item.colors.count)
                    for (index, circleNode) in strongSelf.circleNodes.enumerated() {
                        if index < item.colors.count {
                            circleNode.isHidden = false
                            let selected = index == item.selectedIndex
                            let diameter: CGFloat = selected ? 34.0 : 30.0
                            let centerX = params.leftInset + sidePadding + slotWidth * (CGFloat(index) + 0.5)
                            circleNode.frame = CGRect(x: centerX - diameter / 2.0, y: (contentSize.height - diameter) / 2.0, width: diameter, height: diameter)
                            circleNode.setImage(urgramStudioPresetCircleImage(argb: item.colors[index], selected: selected, ringColor: item.theme.list.itemAccentColor), for: .normal)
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

// MARK: - Studio screen

struct UrgramStudioDraft: Equatable {
    var parameters: UrgramThemeDesign
    // The saved design the draft was loaded from; cleared by any edit.
    var sourceDesignId: String?
}

enum UrgramStudioColorTarget {
    case accent
    case bubble1
    case bubble2
    case wallpaperA
    case wallpaperB
}

final class UrgramStudioControllerArguments {
    let context: AccountContext
    let updateDraft: ((inout UrgramThemeDesign) -> Void) -> Void
    let openColorEditor: (UrgramStudioColorTarget) -> Void
    // URGRAM (build 44): a tap on the inline accent strip.
    let selectAccentColor: (Int) -> Void
    // URGRAM (build 44): the merged apply+save row (was applyDraft +
    // saveDraft as two rows).
    let applyAndSaveDraft: () -> Void
    let resetAppearance: () -> Void
    let designAction: (UrgramThemeDesign) -> Void
    let importDesign: () -> Void
    // URGRAM (Studio V2)
    let applyPreset: (UrgramThemeDesign) -> Void
    let cycleFontSize: (Bool) -> Void
    let updateHomeFlag: (WritableKeyPath<UrgramSettings, Bool>, Bool) -> Void
    let setArchiveHidden: (Bool) -> Void
    let cycleSnowIntensity: () -> Void

    init(context: AccountContext, updateDraft: @escaping ((inout UrgramThemeDesign) -> Void) -> Void, openColorEditor: @escaping (UrgramStudioColorTarget) -> Void, selectAccentColor: @escaping (Int) -> Void, applyAndSaveDraft: @escaping () -> Void, resetAppearance: @escaping () -> Void, designAction: @escaping (UrgramThemeDesign) -> Void, importDesign: @escaping () -> Void, applyPreset: @escaping (UrgramThemeDesign) -> Void, cycleFontSize: @escaping (Bool) -> Void, updateHomeFlag: @escaping (WritableKeyPath<UrgramSettings, Bool>, Bool) -> Void, setArchiveHidden: @escaping (Bool) -> Void, cycleSnowIntensity: @escaping () -> Void) {
        self.context = context
        self.updateDraft = updateDraft
        self.openColorEditor = openColorEditor
        self.selectAccentColor = selectAccentColor
        self.applyAndSaveDraft = applyAndSaveDraft
        self.resetAppearance = resetAppearance
        self.designAction = designAction
        self.importDesign = importDesign
        self.applyPreset = applyPreset
        self.cycleFontSize = cycleFontSize
        self.updateHomeFlag = updateHomeFlag
        self.setArchiveHidden = setArchiveHidden
        self.cycleSnowIntensity = cycleSnowIntensity
    }
}

private enum UrgramStudioSection: Int32 {
    case preview
    case presets
    case interface
    // URGRAM (build 43): texts and bubbles swapped — the user's
    // hand-drawn layout puts the font-size / emoji / serif rows
    // directly under the accent colour, before the bubble controls,
    // and section order must stay monotonic with stableId order on
    // the unified page (the build-40 audit invariant).
    case texts
    case bubbles
    case background
    case actions
    case home
    case ambience
    case designs
}

enum UrgramStudioControllerEntry: ItemListNodeEntry {
    case previewHeader
    case chatPreview(PresentationTheme, TelegramWallpaper, PresentationChatBubbleCorners, PresentationFontSize, PresentationStrings, PresentationDateTimeFormat, PresentationPersonNameOrder, [ChatPreviewMessageItem])
    case chatListPreview(PresentationTheme, String, String)

    case presetsHeader
    // URGRAM (build 43): the six preset rows are ONE horizontal strip
    // of colour circles now (the user's sketch): payload = the preset
    // accent colours + the applied preset's index (-1 = none).
    case presetsStrip([Int32], Int)

    case interfaceHeader
    // URGRAM (build 44): the accent row is an inline strip of colour
    // circles now (payload = palette colours + the selected index,
    // -1 = the current accent is a custom colour), and the full
    // colour editor stays reachable via the «لون مخصص» row under it.
    case accentStrip([Int32], Int)
    case customColor(Int32)

    case textsHeader
    case chatFontSize(Int32)
    case listFontSize(Int32)
    case largeEmoji(Bool)
    case serifFont(Bool)

    case bubblesHeader
    case bubbleDerived(Bool)
    case bubbleColor1(Int32)
    case bubbleGradient(Bool)
    case bubbleColor2(Int32)
    case radius(Int32)
    case mergeCorners(Bool)

    case backgroundHeader
    case wallpaperDefault(Bool)
    case wallpaperSolid(Bool)
    case wallpaperGradient(Bool)
    case wallpaperColorA(Int32, Int32)
    case wallpaperColorB(Int32)

    // URGRAM (build 44): ONE actions card — apply+save merged into a
    // single row, import moved into the same card under it, and the
    // reset row relabelled «حذف التصميم». No «...» in any label.
    case applySaveAction
    case resetAction

    case homeHeader
    case homeHideStories(Bool)
    case homeArchiveHidden(Bool)
    case homeHideEdit(Bool)
    case homeHideCompose(Bool)
    case homeHideStory(Bool)

    case ambienceHeader
    case snowEnabled(Bool)
    case snowIntensity(Int32)

    case designsHeader
    case importAction
    case design(UrgramThemeDesign, Bool, Int)

    var section: ItemListSectionId {
        switch self {
        case .previewHeader, .chatPreview, .chatListPreview:
            return 40 + UrgramStudioSection.preview.rawValue
        case .presetsHeader, .presetsStrip:
            return 40 + UrgramStudioSection.presets.rawValue
        case .interfaceHeader, .accentStrip, .customColor:
            return 40 + UrgramStudioSection.interface.rawValue
        case .textsHeader, .chatFontSize, .listFontSize, .largeEmoji, .serifFont:
            return 40 + UrgramStudioSection.texts.rawValue
        case .bubblesHeader, .bubbleDerived, .bubbleColor1, .bubbleGradient, .bubbleColor2, .radius, .mergeCorners:
            return 40 + UrgramStudioSection.bubbles.rawValue
        case .backgroundHeader, .wallpaperDefault, .wallpaperSolid, .wallpaperGradient, .wallpaperColorA, .wallpaperColorB:
            return 40 + UrgramStudioSection.background.rawValue
        case .applySaveAction, .importAction, .resetAction:
            return 40 + UrgramStudioSection.actions.rawValue
        case .homeHeader, .homeHideStories, .homeArchiveHidden, .homeHideEdit, .homeHideCompose, .homeHideStory:
            return 40 + UrgramStudioSection.home.rawValue
        case .ambienceHeader, .snowEnabled, .snowIntensity:
            return 40 + UrgramStudioSection.ambience.rawValue
        case .designsHeader, .design:
            return 40 + UrgramStudioSection.designs.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        case .previewHeader: return 0
        case .chatPreview: return 1
        case .chatListPreview: return 2
        case .presetsHeader: return 10
        // URGRAM (build 43): one strip entry replaces the six preset
        // rows (which held 11...16 under the build-40 audit comment —
        // the enum stays monotonic in (section, stableId)).
        case .presetsStrip: return 11
        case .interfaceHeader: return 20
        case .accentStrip: return 21
        case .customColor: return 22
        // URGRAM (build 43): texts block moved above bubbles (sketch
        // order); its stableIds move with it to stay monotonic.
        case .textsHeader: return 30
        case .chatFontSize: return 31
        case .listFontSize: return 32
        case .largeEmoji: return 33
        case .serifFont: return 34
        case .bubblesHeader: return 40
        case .bubbleDerived: return 41
        case .bubbleColor1: return 42
        case .bubbleGradient: return 43
        case .bubbleColor2: return 44
        case .radius: return 45
        case .mergeCorners: return 46
        case .backgroundHeader: return 50
        case .wallpaperDefault: return 51
        case .wallpaperSolid: return 52
        case .wallpaperGradient: return 53
        case .wallpaperColorA: return 54
        case .wallpaperColorB: return 55
        case .applySaveAction: return 60
        case .importAction: return 61
        case .resetAction: return 62
        case .homeHeader: return 70
        case .homeHideStories: return 71
        case .homeArchiveHidden: return 72
        case .homeHideEdit: return 73
        case .homeHideCompose: return 74
        case .homeHideStory: return 75
        case .ambienceHeader: return 77
        case .snowEnabled: return 78
        case .snowIntensity: return 79
        case .designsHeader: return 90
        case let .design(_, _, index):
            return 1000 + Int32(index)
        }
    }

    static func <(lhs: UrgramStudioControllerEntry, rhs: UrgramStudioControllerEntry) -> Bool {
        if lhs.section != rhs.section {
            return lhs.section < rhs.section
        }
        return lhs.stableId < rhs.stableId
    }

    static func ==(lhs: UrgramStudioControllerEntry, rhs: UrgramStudioControllerEntry) -> Bool {
        switch lhs {
        case .previewHeader:
            if case .previewHeader = rhs { return true } else { return false }
        case let .chatPreview(lhsTheme, lhsWallpaper, lhsCorners, lhsFontSize, lhsStrings, lhsFormat, lhsOrder, lhsItems):
            if case let .chatPreview(rhsTheme, rhsWallpaper, rhsCorners, rhsFontSize, rhsStrings, rhsFormat, rhsOrder, rhsItems) = rhs, lhsTheme === rhsTheme, lhsWallpaper == rhsWallpaper, lhsCorners == rhsCorners, lhsFontSize == rhsFontSize, lhsStrings === rhsStrings, lhsFormat == rhsFormat, lhsOrder == rhsOrder, lhsItems == rhsItems { return true } else { return false }
        case let .chatListPreview(lhsTheme, lhsTitle, lhsMessage):
            if case let .chatListPreview(rhsTheme, rhsTitle, rhsMessage) = rhs, lhsTheme === rhsTheme, lhsTitle == rhsTitle, lhsMessage == rhsMessage { return true } else { return false }
        case .presetsHeader:
            if case .presetsHeader = rhs { return true } else { return false }
        case let .presetsStrip(lhsColors, lhsSelected):
            if case let .presetsStrip(rhsColors, rhsSelected) = rhs, lhsColors == rhsColors, lhsSelected == rhsSelected { return true } else { return false }
        case .interfaceHeader:
            if case .interfaceHeader = rhs { return true } else { return false }
        case let .accentStrip(lhsColors, lhsSelected):
            if case let .accentStrip(rhsColors, rhsSelected) = rhs, lhsColors == rhsColors, lhsSelected == rhsSelected { return true } else { return false }
        case let .customColor(lhsValue):
            if case let .customColor(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case .bubblesHeader:
            if case .bubblesHeader = rhs { return true } else { return false }
        case let .bubbleDerived(lhsValue):
            if case let .bubbleDerived(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .bubbleColor1(lhsValue):
            if case let .bubbleColor1(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .bubbleGradient(lhsValue):
            if case let .bubbleGradient(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .bubbleColor2(lhsValue):
            if case let .bubbleColor2(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .radius(lhsValue):
            if case let .radius(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .mergeCorners(lhsValue):
            if case let .mergeCorners(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case .textsHeader:
            if case .textsHeader = rhs { return true } else { return false }
        case let .chatFontSize(lhsValue):
            if case let .chatFontSize(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .listFontSize(lhsValue):
            if case let .listFontSize(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .largeEmoji(lhsValue):
            if case let .largeEmoji(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .serifFont(lhsValue):
            if case let .serifFont(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case .backgroundHeader:
            if case .backgroundHeader = rhs { return true } else { return false }
        case let .wallpaperDefault(lhsValue):
            if case let .wallpaperDefault(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .wallpaperSolid(lhsValue):
            if case let .wallpaperSolid(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .wallpaperGradient(lhsValue):
            if case let .wallpaperGradient(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .wallpaperColorA(lhsValue, lhsMode):
            if case let .wallpaperColorA(rhsValue, rhsMode) = rhs, lhsValue == rhsValue, lhsMode == rhsMode { return true } else { return false }
        case let .wallpaperColorB(lhsValue):
            if case let .wallpaperColorB(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case .applySaveAction:
            if case .applySaveAction = rhs { return true } else { return false }
        case .resetAction:
            if case .resetAction = rhs { return true } else { return false }
        case .homeHeader:
            if case .homeHeader = rhs { return true } else { return false }
        case let .homeHideStories(lhsValue):
            if case let .homeHideStories(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .homeArchiveHidden(lhsValue):
            if case let .homeArchiveHidden(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .homeHideEdit(lhsValue):
            if case let .homeHideEdit(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .homeHideCompose(lhsValue):
            if case let .homeHideCompose(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .homeHideStory(lhsValue):
            if case let .homeHideStory(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case .ambienceHeader:
            if case .ambienceHeader = rhs { return true } else { return false }
        case let .snowEnabled(lhsValue):
            if case let .snowEnabled(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case let .snowIntensity(lhsValue):
            if case let .snowIntensity(rhsValue) = rhs, lhsValue == rhsValue { return true } else { return false }
        case .designsHeader:
            if case .designsHeader = rhs { return true } else { return false }
        case .importAction:
            if case .importAction = rhs { return true } else { return false }
        case let .design(lhsDesign, lhsActive, lhsIndex):
            if case let .design(rhsDesign, rhsActive, rhsIndex) = rhs, lhsDesign == rhsDesign, lhsActive == rhsActive, lhsIndex == rhsIndex { return true } else { return false }
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! UrgramStudioControllerArguments
        let isArabic = urgramIsArabicLanguage(presentationData)
        switch self {
        case .previewHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Preview", "المعاينة"), sectionId: self.section)
        case let .chatPreview(theme, wallpaper, corners, fontSize, strings, dateTimeFormat, nameDisplayOrder, items):
            return ThemeSettingsChatPreviewItem(context: arguments.context, systemStyle: .glass, theme: theme, componentTheme: theme, strings: strings, sectionId: self.section, fontSize: fontSize, chatBubbleCorners: corners, wallpaper: wallpaper, dateTimeFormat: dateTimeFormat, nameDisplayOrder: nameDisplayOrder, messageItems: items)
        case let .chatListPreview(theme, title, message):
            return UrgramStudioChatListPreviewItem(systemStyle: .glass, theme: theme, titleText: title, messageText: message, sectionId: self.section)
        case .presetsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Ready Designs", "تصاميم جاهزة"), sectionId: self.section)
        case let .presetsStrip(colors, selectedIndex):
            // URGRAM (build 43): one horizontal strip of colour circles;
            // a tap applies that preset through the same path the six
            // rows used.
            return UrgramStudioPresetsStripItem(systemStyle: .glass, theme: presentationData.theme, colors: colors, selectedIndex: selectedIndex, sectionId: self.section, action: { index in
                if index >= 0 && index < urgramStudioPresets.count {
                    arguments.applyPreset(urgramStudioPresets[index].design)
                }
            })
        case .interfaceHeader:
            // URGRAM (build 44): the section holds only the accent
            // strip + custom-colour row, so the header carries the
            // sketch's own label.
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Accent Color", "لون التمييز"), sectionId: self.section)
        case let .accentStrip(colors, selectedIndex):
            // URGRAM (build 44): the accent strip — same component as
            // the ready-designs strip; a tap applies that accent live.
            return UrgramStudioPresetsStripItem(systemStyle: .glass, theme: presentationData.theme, colors: colors, selectedIndex: selectedIndex, sectionId: self.section, action: { index in
                arguments.selectAccentColor(index)
            })
        case let .customColor(value):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Custom Color", "لون مخصص"), label: urgramStudioHexString(UInt32(bitPattern: value)), sectionId: self.section, style: .blocks, action: {
                arguments.openColorEditor(.accent)
            })
        case .bubblesHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Bubbles", "الفقاعات"), sectionId: self.section)
        case let .bubbleDerived(checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Bubbles from Accent Color", "الفقاعات من لون التمييز"), style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.updateDraft { parameters in
                    if parameters.bubbleColors.isEmpty {
                        parameters.bubbleColors = [parameters.accentColor]
                    } else {
                        parameters.bubbleColors = []
                    }
                }
            })
        case let .bubbleColor1(value):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Outgoing Bubble Color", "لون فقاعة الرسائل الصادرة"), label: urgramStudioHexString(UInt32(bitPattern: value)), sectionId: self.section, style: .blocks, action: {
                arguments.openColorEditor(.bubble1)
            })
        case let .bubbleGradient(checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Bubble Gradient", "تدرّج الفقاعة"), style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.updateDraft { parameters in
                    if parameters.bubbleColors.count > 1 {
                        parameters.bubbleColors = [parameters.bubbleColors[0]]
                    } else if parameters.bubbleColors.count == 1 {
                        parameters.bubbleColors = [parameters.bubbleColors[0], parameters.bubbleColors[0]]
                    }
                }
            })
        case let .bubbleColor2(value):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Outgoing Bubble Color 2", "لون فقاعة الرسائل الصادرة الثاني"), label: urgramStudioHexString(UInt32(bitPattern: value)), sectionId: self.section, style: .blocks, action: {
                arguments.openColorEditor(.bubble2)
            })
        case .backgroundHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Background", "الخلفية"), sectionId: self.section)
        case let .wallpaperDefault(checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Chat Background: Theme Default", "خلفية المحادثة: افتراضي السمة"), style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.updateDraft { $0.wallpaperMode = 0 }
            })
        case let .wallpaperSolid(checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Chat Background: Solid Color", "خلفية المحادثة: لون واحد"), style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.updateDraft { $0.wallpaperMode = 1 }
            })
        case let .wallpaperGradient(checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Chat Background: Gradient", "خلفية المحادثة: تدرّج"), style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.updateDraft { $0.wallpaperMode = 2 }
            })
        case let .wallpaperColorA(value, mode):
            return ItemListDisclosureItem(presentationData: presentationData, title: mode == 2 ? urgramText(presentationData, "Background Color 1", "لون الخلفية الأول") : urgramText(presentationData, "Background Color", "لون الخلفية"), label: urgramStudioHexString(UInt32(bitPattern: value)), sectionId: self.section, style: .blocks, action: {
                arguments.openColorEditor(.wallpaperA)
            })
        case let .wallpaperColorB(value):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Background Color 2", "لون الخلفية الثاني"), label: urgramStudioHexString(UInt32(bitPattern: value)), sectionId: self.section, style: .blocks, action: {
                arguments.openColorEditor(.wallpaperB)
            })
        case let .radius(value):
            let displayValue = min(16, max(8, Int(value)))
            let snappedValue = displayValue - (displayValue % 2)
            return BubbleSettingsRadiusItem(theme: presentationData.theme, value: snappedValue, enabled: true, disableLeadingInset: false, displayIcons: true, disableDecorations: false, force: false, sectionId: self.section, updated: { newValue in
                arguments.updateDraft { $0.bubbleRadius = Int32(newValue) }
            })
        case let .mergeCorners(checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Merge Bubble Corners", "دمج زوايا الفقاعات المتتالية"), style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.updateDraft { $0.mergeBubbleCorners = !(checked) }
            })
        case .textsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Text & Links", "النصوص والروابط"), sectionId: self.section)
        case let .chatFontSize(rawValue):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Chat Text Size", "حجم نص المحادثات"), label: urgramStudioFontSizeName(rawValue, isArabic: isArabic), sectionId: self.section, style: .blocks, action: {
                arguments.cycleFontSize(true)
            })
        case let .listFontSize(rawValue):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "List Text Size", "حجم نص القوائم"), label: urgramStudioFontSizeName(rawValue, isArabic: isArabic), sectionId: self.section, style: .blocks, action: {
                arguments.cycleFontSize(false)
            })
        case let .largeEmoji(checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Large Emoji", "إيموجي كبيرة"), style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.updateDraft { $0.largeEmoji = !(checked) }
            })
        case let .serifFont(checked):
            return ItemListCheckboxItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Serif Message Font", "خط رسائل مزخرف (Serif)"), style: .left, checked: checked, zeroSeparatorInsets: false, sectionId: self.section, action: {
                arguments.updateDraft { $0.serifMessageFont = !(checked) }
            })
        case .applySaveAction:
            return ItemListActionItem(presentationData: presentationData, title: urgramText(presentationData, "Apply & Save Design", "تطبيق وحفظ التصميم"), kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.applyAndSaveDraft()
            })
        case .resetAction:
            // URGRAM (build 44): the user's label for the
            // reset-appearance action — behaviour unchanged.
            return ItemListActionItem(presentationData: presentationData, title: urgramText(presentationData, "Delete Design", "حذف التصميم"), kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.resetAppearance()
            })
        case .homeHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Main Interface", "الواجهة الرئيسية"), sectionId: self.section)
        case let .homeHideStories(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide Stories Bar", "إخفاء شريط القصص"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateHomeFlag(\.hideStoriesBar, value)
            })
        case let .homeArchiveHidden(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide Archived Chats Row", "إخفاء صف المحادثات المؤرشفة"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.setArchiveHidden(value)
            })
        case let .homeHideEdit(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide Edit Button", "إخفاء زر التحرير"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateHomeFlag(\.homeHideEditButton, value)
            })
        case let .homeHideCompose(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide New Message Button", "إخفاء زر رسالة جديدة"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateHomeFlag(\.homeHideComposeButton, value)
            })
        case let .homeHideStory(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide Add Story Button", "إخفاء زر إضافة قصة"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateHomeFlag(\.homeHideStoryButton, value)
            })
        case .ambienceHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Ambience", "أجواء"), sectionId: self.section)
        case let .snowEnabled(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Snowfall ❄️", "تساقط الثلج ❄️"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                arguments.updateHomeFlag(\.snowEnabled, value)
            })
        case let .snowIntensity(value):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Snow Intensity", "كثافة الثلج"), label: urgramStudioSnowIntensityName(value, isArabic: isArabic), sectionId: self.section, style: .blocks, action: {
                arguments.cycleSnowIntensity()
            })
        case .designsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "My Designs", "تصاميمي"), sectionId: self.section)
        case .importAction:
            return ItemListActionItem(presentationData: presentationData, title: urgramText(presentationData, "Import Design", "استيراد تصميم"), kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.importDesign()
            })
        case let .design(design, isActive, _):
            let title = design.name + (isActive ? (isArabic ? " • مفعّل" : " • Active") : "")
            return ItemListPeerActionItem(presentationData: presentationData, systemStyle: .glass, icon: urgramStudioSwatchImage(UInt32(bitPattern: design.accentColor)), title: title, sectionId: self.section, height: .generic, color: .accent, editing: false, action: {
                arguments.designAction(design)
            })
        }
    }
}

func urgramStudioControllerEntries(presentationData: PresentationData, settings: UrgramSettings, draft: UrgramStudioDraft, themeSettings: PresentationThemeSettings, archiveHidden: Bool) -> [UrgramStudioControllerEntry] {
    let parameters = draft.parameters
    let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")

    let draftWallpaper = urgramStudioWallpaper(for: parameters)
    let previewTheme = customizePresentationTheme(presentationData.theme, editing: false, accentColor: UIColor(argb: UInt32(bitPattern: parameters.accentColor)), outgoingAccentColor: nil, backgroundColors: [], bubbleColors: parameters.bubbleColors.map { UInt32(bitPattern: $0) & 0x00ffffff }, animateBubbleColors: nil, wallpaper: draftWallpaper, baseColor: .custom)
    // URGRAM (Studio V2): the preview reflects the draft's own values for the
    // new parameters, falling back to the live presentation data.
    let previewCorners = PresentationChatBubbleCorners(mainRadius: CGFloat(parameters.bubbleRadius), auxiliaryRadius: CGFloat(parameters.bubbleRadius / 2), mergeBubbleCorners: parameters.mergeBubbleCorners ?? presentationData.chatBubbleCorners.mergeBubbleCorners, hasTails: presentationData.chatBubbleCorners.hasTails, bubbleMode: presentationData.chatBubbleCorners.bubbleMode, serifMessageText: parameters.serifMessageFont ?? presentationData.chatBubbleCorners.serifMessageText)
    let previewWallpaper = draftWallpaper ?? presentationData.chatWallpaper
    let previewFontSize: PresentationFontSize
    if let rawChatFontSize = parameters.chatFontSize, rawChatFontSize >= 0, let fontSize = PresentationFontSize(rawValue: rawChatFontSize) {
        previewFontSize = fontSize
    } else {
        previewFontSize = presentationData.chatFontSize
    }
    let effectiveChatFontRaw: Int32 = parameters.chatFontSize ?? (themeSettings.useSystemFont ? -1 : themeSettings.fontSize.rawValue)
    let effectiveListFontRaw: Int32 = parameters.listFontSize ?? (themeSettings.useSystemFont ? -1 : themeSettings.listsFontSize.rawValue)

    var entries: [UrgramStudioControllerEntry] = []

    // URGRAM (build 43): the head of the Studio follows the user's
    // hand-drawn layout, in his exact order: (1) the preview — kept at
    // its current compact size, NOT enlarged; (2) the ready designs as
    // ONE horizontal strip of colour circles; (3) accent colour;
    // (4) chat font size; (5) list font size; (6) large emoji;
    // (7) serif font. Everything after that keeps its previous
    // relative order (bubbles, background, actions, designs).
    entries.append(.previewHeader)
    entries.append(.chatPreview(previewTheme, previewWallpaper, previewCorners, previewFontSize, presentationData.strings, presentationData.dateTimeFormat, presentationData.nameDisplayOrder, [
        // URGRAM (build 43): the sample contact is the developer
        // himself and the outgoing line names Ur, the historic city —
        // not «أيمن» / Dubai (the stock preview strings). The incoming
        // lines stay on the stock strings («صباح الخير! 👋» /
        // «ما الوقت الآن؟» in Arabic), as ordered.
        ChatPreviewMessageItem(outgoing: false, reply: (isArabic ? "عبدالباسط خضير" : "Abdulbasit Khudair", presentationData.strings.Appearance_PreviewReplyText), text: presentationData.strings.Appearance_PreviewIncomingText, nameColor: .preset(.blue), backgroundEmojiId: nil),
        ChatPreviewMessageItem(outgoing: true, reply: nil, text: isArabic ? "الوقت صباح هنا في أور 😎" : "It's morning here in Ur 😎", nameColor: .preset(.blue), backgroundEmojiId: nil)
    ]))
    entries.append(.chatListPreview(previewTheme, isArabic ? "أورغرام" : "Urgram", isArabic ? "جرّب تصميمك الجديد 🎨" : "Try your new design 🎨"))

    entries.append(.presetsHeader)
    // The applied preset is the one whose design (with the id cleared,
    // exactly as applyPreset stores it) equals the current draft.
    let selectedPresetIndex = urgramStudioPresets.firstIndex(where: { preset in
        var design = preset.design
        design.id = ""
        return design == parameters
    }) ?? -1
    entries.append(.presetsStrip(urgramStudioPresets.map { $0.design.accentColor }, selectedPresetIndex))

    entries.append(.interfaceHeader)
    // URGRAM (build 44): accent as an inline strip (selected = the
    // palette colour equal to the draft accent, else -1) + the
    // custom-colour row that opens the full editor.
    entries.append(.accentStrip(urgramStudioAccentPalette, urgramStudioAccentPalette.firstIndex(of: parameters.accentColor) ?? -1))
    entries.append(.customColor(parameters.accentColor))

    entries.append(.textsHeader)
    entries.append(.chatFontSize(effectiveChatFontRaw))
    entries.append(.listFontSize(effectiveListFontRaw))
    entries.append(.largeEmoji(parameters.largeEmoji ?? themeSettings.largeEmoji))
    entries.append(.serifFont(parameters.serifMessageFont ?? themeSettings.chatBubbleSettings.serifMessageFont))

    entries.append(.bubblesHeader)
    entries.append(.bubbleDerived(parameters.bubbleColors.isEmpty))
    if !parameters.bubbleColors.isEmpty {
        entries.append(.bubbleColor1(parameters.bubbleColors[0]))
        entries.append(.bubbleGradient(parameters.bubbleColors.count > 1))
        if parameters.bubbleColors.count > 1 {
            entries.append(.bubbleColor2(parameters.bubbleColors[1]))
        }
    }
    entries.append(.radius(parameters.bubbleRadius))
    entries.append(.mergeCorners(parameters.mergeBubbleCorners ?? themeSettings.chatBubbleSettings.mergeBubbleCorners))

    entries.append(.backgroundHeader)
    entries.append(.wallpaperDefault(parameters.wallpaperMode == 0))
    entries.append(.wallpaperSolid(parameters.wallpaperMode == 1))
    entries.append(.wallpaperGradient(parameters.wallpaperMode == 2))
    if parameters.wallpaperMode == 1 {
        entries.append(.wallpaperColorA(parameters.wallpaperColorA, parameters.wallpaperMode))
    } else if parameters.wallpaperMode == 2 {
        entries.append(.wallpaperColorA(parameters.wallpaperColorA, parameters.wallpaperMode))
        entries.append(.wallpaperColorB(parameters.wallpaperColorB))
    }

    // URGRAM (build 44): ONE actions card — apply & save merged,
    // import directly under it, delete (reset) last.
    entries.append(.applySaveAction)
    entries.append(.importAction)
    entries.append(.resetAction)

    // URGRAM (build 39): the home (main-interface) and ambience (snow)
    // entries are deliberately NOT built here anymore — on the unified
    // page those controls are native entries of the settings controller
    // (sections "Main Interface" / "Ambience"), so each appears exactly
    // once. The cases remain in the entry enum/item for completeness
    // but are never constructed.

    entries.append(.designsHeader)
    if !settings.studioDesigns.isEmpty {
        for (index, design) in settings.studioDesigns.enumerated() {
            entries.append(.design(design, settings.studioActiveDesignId == design.id, index))
        }
    }

    return entries
}

// URGRAM: writes the design as a JSON .urgramtheme file and offers it
// through the system share sheet, so it can be sent in any chat or app.
private func urgramStudioExportDesign(_ design: UrgramThemeDesign, present: @escaping (UIViewController) -> Void) {
    guard let data = try? JSONEncoder().encode(design) else {
        return
    }
    let invalidCharacters = CharacterSet(charactersIn: "/\\:?%*|\"<>")
    let safeName = design.name.components(separatedBy: invalidCharacters).joined(separator: "-").trimmingCharacters(in: .whitespaces)
    let fileName = (safeName.isEmpty ? "UrgramDesign" : safeName) + ".urgramtheme"
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(fileName)
    guard (try? data.write(to: url, options: .atomic)) != nil else {
        return
    }
    let activityController = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    present(activityController)
}

private func urgramStudioSanitizedImportedDesign(_ design: UrgramThemeDesign, fallbackName: String) -> UrgramThemeDesign {
    var design = design
    design.id = UUID().uuidString
    if design.name.trimmingCharacters(in: .whitespaces).isEmpty {
        design.name = fallbackName
    }
    design.bubbleColors = Array(design.bubbleColors.prefix(2))
    design.wallpaperMode = min(2, max(0, design.wallpaperMode))
    design.bubbleRadius = min(24, max(4, design.bubbleRadius))
    // URGRAM (Studio V2): font sizes are -1 (system) or a valid
    // PresentationFontSize raw value (0...6); anything else is dropped so a
    // malformed file cannot write an invalid size.
    if let chatFontSize = design.chatFontSize, chatFontSize < -1 || chatFontSize > 6 {
        design.chatFontSize = nil
    }
    if let listFontSize = design.listFontSize, listFontSize < -1 || listFontSize > 6 {
        design.listFontSize = nil
    }
    return design
}

// URGRAM: retains the import document-picker delegate while it is on screen.
private final class UrgramStudioImportPickerDelegate: NSObject, UIDocumentPickerDelegate {
    let completion: (URL?) -> Void

    init(completion: @escaping (URL?) -> Void) {
        self.completion = completion
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        UrgramStudioImportPickerDelegate.active = nil
        self.completion(urls.first)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        UrgramStudioImportPickerDelegate.active = nil
        self.completion(nil)
    }

    static var active: UrgramStudioImportPickerDelegate?
}

// URGRAM (build 39): the Studio no longer has its own screen — the
// unified Urgram settings page renders its entries inline. This state
// object owns everything the standalone controller used to own (draft,
// arguments, theme/archive signals); the page supplies the push/present
// closures. The standalone urgramStudioController(context:) entry point
// is gone.
final class UrgramStudioInlineState {
    let arguments: UrgramStudioControllerArguments
    let draftPromise: ValuePromise<UrgramStudioDraft>
    let themeSettingsValue: Atomic<PresentationThemeSettings>
    let presentationThemeSettingsSignal: Signal<PresentationThemeSettings, NoError>
    let archiveHiddenSignal: Signal<Bool, NoError>

    init(context: AccountContext, push: @escaping (ViewController) -> Void, present: @escaping (UIViewController) -> Void) {
    let pushImpl: ((ViewController) -> Void)? = push
    let presentImpl: ((UIViewController) -> Void)? = present

    let initialSettings = UrgramSettingsStore.shared.current
    let initialPresentationData = context.sharedContext.currentPresentationData.with { $0 }
    let initialDraft: UrgramStudioDraft
    if let activeId = initialSettings.studioActiveDesignId, let activeDesign = initialSettings.studioDesigns.first(where: { $0.id == activeId }) {
        initialDraft = UrgramStudioDraft(parameters: activeDesign, sourceDesignId: activeDesign.id)
    } else {
        initialDraft = UrgramStudioDraft(parameters: UrgramThemeDesign(
            id: "",
            name: "",
            accentColor: Int32(bitPattern: initialPresentationData.theme.list.itemAccentColor.argb),
            bubbleColors: [],
            wallpaperMode: 0,
            wallpaperColorA: Int32(bitPattern: 0xff2aabee),
            wallpaperColorB: Int32(bitPattern: 0xff7b2ff7),
            bubbleRadius: Int32(initialPresentationData.chatBubbleCorners.mainRadius)
        ), sourceDesignId: nil)
    }
    let draftValue = Atomic<UrgramStudioDraft>(value: initialDraft)
    let draftPromise = ValuePromise<UrgramStudioDraft>(initialDraft, ignoreRepeated: true)
    // URGRAM (Studio V2): latest persisted theme settings, kept in sync by
    // the state signal below; the font-size cycle reads the effective
    // fallback (system vs stored size) from it.
    let themeSettingsValue = Atomic<PresentationThemeSettings>(value: PresentationThemeSettings.defaultSettings)

    let arguments = UrgramStudioControllerArguments(
        context: context,
        updateDraft: { mutate in
            var draft = draftValue.with { $0 }
            mutate(&draft.parameters)
            draft.sourceDesignId = nil
            draft.parameters.id = ""
            let _ = draftValue.swap(draft)
            draftPromise.set(draft)
        },
        openColorEditor: { target in
            let draft = draftValue.with { $0 }
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let title: String
            let initialColor: UInt32
            let applyColor: (inout UrgramThemeDesign, UInt32) -> Void
            // URGRAM (build 29): the color editor works in UInt32 ARGB; the
            // design stores Int32 bit patterns — convert at this boundary.
            switch target {
            case .accent:
                title = isArabic ? "لون التمييز" : "Accent Color"
                initialColor = UInt32(bitPattern: draft.parameters.accentColor)
                applyColor = { parameters, color in parameters.accentColor = Int32(bitPattern: color) }
            case .bubble1:
                title = isArabic ? "لون فقاعة الرسائل الصادرة" : "Outgoing Bubble Color"
                initialColor = UInt32(bitPattern: draft.parameters.bubbleColors.first ?? draft.parameters.accentColor)
                applyColor = { parameters, color in
                    if parameters.bubbleColors.isEmpty {
                        parameters.bubbleColors = [Int32(bitPattern: color)]
                    } else {
                        parameters.bubbleColors[0] = Int32(bitPattern: color)
                    }
                }
            case .bubble2:
                title = isArabic ? "لون فقاعة الرسائل الصادرة الثاني" : "Outgoing Bubble Color 2"
                initialColor = UInt32(bitPattern: draft.parameters.bubbleColors.count > 1 ? draft.parameters.bubbleColors[1] : draft.parameters.accentColor)
                applyColor = { parameters, color in
                    if parameters.bubbleColors.count > 1 {
                        parameters.bubbleColors[1] = Int32(bitPattern: color)
                    } else if parameters.bubbleColors.count == 1 {
                        parameters.bubbleColors.append(Int32(bitPattern: color))
                    }
                }
            case .wallpaperA:
                title = isArabic ? "لون الخلفية" : "Background Color"
                initialColor = UInt32(bitPattern: draft.parameters.wallpaperColorA)
                applyColor = { parameters, color in parameters.wallpaperColorA = Int32(bitPattern: color) }
            case .wallpaperB:
                title = isArabic ? "لون الخلفية الثاني" : "Background Color 2"
                initialColor = UInt32(bitPattern: draft.parameters.wallpaperColorB)
                applyColor = { parameters, color in parameters.wallpaperColorB = Int32(bitPattern: color) }
            }
            pushImpl?(urgramStudioColorController(context: context, title: title, initialColor: initialColor, updated: { color in
                var updatedDraft = draftValue.with { $0 }
                applyColor(&updatedDraft.parameters, color)
                updatedDraft.sourceDesignId = nil
                updatedDraft.parameters.id = ""
                let _ = draftValue.swap(updatedDraft)
                draftPromise.set(updatedDraft)
            }))
        },
        selectAccentColor: { index in
            // URGRAM (build 44): set the draft's accent from the strip
            // palette, then run the same live apply as «تطبيق
            // التصميم» — the whole app re-themes on the tap.
            guard index >= 0 && index < urgramStudioAccentPalette.count else {
                return
            }
            var draft = draftValue.with { $0 }
            draft.parameters.accentColor = urgramStudioAccentPalette[index]
            draft.sourceDesignId = nil
            draft.parameters.id = ""
            let _ = draftValue.swap(draft)
            draftPromise.set(draft)
            var design = draft.parameters
            design.id = ""
            urgramStudioApplyDesign(context: context, design: design)
        },
        applyAndSaveDraft: {
            // URGRAM (build 44): the merged row — the old save flow's
            // name prompt first; on Save the design is appended to
            // the saved designs AND applied live in the same action
            // (the old «تطبيق التصميم» step). Cancelling the prompt
            // does neither, exactly as the old save row behaved.
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let draft = draftValue.with { $0 }
            let alert = UIAlertController(title: isArabic ? "تطبيق وحفظ التصميم" : "Apply & Save Design", message: isArabic ? "اختر اسمًا لهذا التصميم." : "Choose a name for this design.", preferredStyle: .alert)
            alert.addTextField { textField in
                textField.text = draft.parameters.name.isEmpty ? (isArabic ? "تصميمي" : "My Design") : draft.parameters.name
                textField.autocapitalizationType = .words
            }
            alert.addAction(UIAlertAction(title: isArabic ? "إلغاء" : "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: isArabic ? "حفظ" : "Save", style: .default, handler: { _ in
                let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
                var design = draft.parameters
                design.id = UUID().uuidString
                design.name = name.isEmpty ? (isArabic ? "تصميمي" : "My Design") : name
                UrgramSettingsStore.shared.update { settings in
                    settings.studioDesigns.append(design)
                }
                let savedDraft = UrgramStudioDraft(parameters: design, sourceDesignId: design.id)
                let _ = draftValue.swap(savedDraft)
                draftPromise.set(savedDraft)
                urgramStudioApplyDesign(context: context, design: design)
            }))
            presentImpl?(alert)
        },
        resetAppearance: {
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let alert = UIAlertController(title: isArabic ? "حذف التصميم" : "Delete Design", message: isArabic ? "سيتم حذف لون التمييز وخلفية المحادثة ونصف قطر الفقاعات التي ضبطها الاستوديو والرجوع إلى مظهر السمة الافتراضي." : "This removes the Studio's accent color, chat background and bubble radius, returning to the theme's default look.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: isArabic ? "إلغاء" : "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: isArabic ? "حذف" : "Delete", style: .destructive, handler: { _ in
                urgramStudioResetAppearance(context: context)
                let resetDraft = UrgramStudioDraft(parameters: UrgramThemeDesign(
                    id: "",
                    name: "",
                    accentColor: Int32(bitPattern: PresentationThemeBaseColor.blue.color.argb),
                    bubbleColors: [],
                    wallpaperMode: 0,
                    wallpaperColorA: Int32(bitPattern: 0xff2aabee),
                    wallpaperColorB: Int32(bitPattern: 0xff7b2ff7),
                    bubbleRadius: 16
                ), sourceDesignId: nil)
                let _ = draftValue.swap(resetDraft)
                draftPromise.set(resetDraft)
            }))
            presentImpl?(alert)
        },
        designAction: { design in
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let sheet = UIAlertController(title: design.name, message: nil, preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(title: isArabic ? "تطبيق" : "Apply", style: .default, handler: { _ in
                urgramStudioApplyDesign(context: context, design: design)
                let loadedDraft = UrgramStudioDraft(parameters: design, sourceDesignId: design.id)
                let _ = draftValue.swap(loadedDraft)
                draftPromise.set(loadedDraft)
            }))
            sheet.addAction(UIAlertAction(title: isArabic ? "إعادة تسمية" : "Rename", style: .default, handler: { _ in
                let alert = UIAlertController(title: isArabic ? "إعادة تسمية" : "Rename", message: nil, preferredStyle: .alert)
                alert.addTextField { textField in
                    textField.text = design.name
                    textField.autocapitalizationType = .words
                }
                alert.addAction(UIAlertAction(title: isArabic ? "إلغاء" : "Cancel", style: .cancel))
                alert.addAction(UIAlertAction(title: isArabic ? "حفظ" : "Save", style: .default, handler: { _ in
                    let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
                    guard !name.isEmpty else {
                        return
                    }
                    UrgramSettingsStore.shared.update { settings in
                        if let index = settings.studioDesigns.firstIndex(where: { $0.id == design.id }) {
                            settings.studioDesigns[index].name = name
                        }
                    }
                }))
                presentImpl?(alert)
            }))
            sheet.addAction(UIAlertAction(title: isArabic ? "مشاركة (تصدير ملف)" : "Share (Export File)", style: .default, handler: { _ in
                if let presentImpl = presentImpl {
                    urgramStudioExportDesign(design, present: presentImpl)
                }
            }))
            sheet.addAction(UIAlertAction(title: isArabic ? "حذف" : "Delete", style: .destructive, handler: { _ in
                UrgramSettingsStore.shared.update { settings in
                    settings.studioDesigns.removeAll(where: { $0.id == design.id })
                    if settings.studioActiveDesignId == design.id {
                        settings.studioActiveDesignId = nil
                    }
                }
            }))
            sheet.addAction(UIAlertAction(title: isArabic ? "إلغاء" : "Cancel", style: .cancel))
            presentImpl?(sheet)
        },
        importDesign: {
            guard let presentImpl = presentImpl else {
                return
            }
            // Same rule as the font picker (build 15 fix): no UTType filter —
            // a sideloaded app declares no .urgramtheme type, so filtering
            // would grey the files out. Parse and validate after the pick.
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data])
            let delegate = UrgramStudioImportPickerDelegate(completion: { url in
                guard let url = url else {
                    return
                }
                let scoped = url.startAccessingSecurityScopedResource()
                let data = try? Data(contentsOf: url)
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
                guard let data = data, let parsed = try? JSONDecoder().decode(UrgramThemeDesign.self, from: data) else {
                    return
                }
                let design = urgramStudioSanitizedImportedDesign(parsed, fallbackName: url.deletingPathExtension().lastPathComponent)
                UrgramSettingsStore.shared.update { settings in
                    settings.studioDesigns.append(design)
                }
                // Import applies in one tap.
                urgramStudioApplyDesign(context: context, design: design)
                let loadedDraft = UrgramStudioDraft(parameters: design, sourceDesignId: design.id)
                let _ = draftValue.swap(loadedDraft)
                draftPromise.set(loadedDraft)
            })
            UrgramStudioImportPickerDelegate.active = delegate
            picker.delegate = delegate
            presentImpl(picker)
        },
        applyPreset: { presetDesign in
            // Presets are not saved designs: clear the id so the apply path
            // does not record a non-existent design as the active one.
            var design = presetDesign
            design.id = ""
            urgramStudioApplyDesign(context: context, design: design)
            let loadedDraft = UrgramStudioDraft(parameters: design, sourceDesignId: nil)
            let _ = draftValue.swap(loadedDraft)
            draftPromise.set(loadedDraft)
        },
        cycleFontSize: { isChat in
            var draft = draftValue.with { $0 }
            let themeSettings = themeSettingsValue.with { $0 }
            let currentChatRaw: Int32 = draft.parameters.chatFontSize ?? (themeSettings.useSystemFont ? -1 : themeSettings.fontSize.rawValue)
            let currentListRaw: Int32 = draft.parameters.listFontSize ?? (themeSettings.useSystemFont ? -1 : themeSettings.listsFontSize.rawValue)
            // Font sizes share the runtime's single useSystemFont switch, so
            // cycling one size pins the other at its current effective value.
            if isChat {
                draft.parameters.chatFontSize = urgramStudioNextFontSizeRaw(currentChatRaw)
                if draft.parameters.listFontSize == nil {
                    draft.parameters.listFontSize = currentListRaw
                }
            } else {
                draft.parameters.listFontSize = urgramStudioNextFontSizeRaw(currentListRaw)
                if draft.parameters.chatFontSize == nil {
                    draft.parameters.chatFontSize = currentChatRaw
                }
            }
            draft.sourceDesignId = nil
            draft.parameters.id = ""
            let _ = draftValue.swap(draft)
            draftPromise.set(draft)
        },
        updateHomeFlag: { keyPath, value in
            UrgramSettingsStore.shared.update { settings in
                settings[keyPath: keyPath] = value
            }
        },
        setArchiveHidden: { value in
            let _ = updateChatArchiveSettings(engine: context.engine, { current in
                return ChatArchiveSettings(isHiddenByDefault: value, hiddenPsaPeerId: current.hiddenPsaPeerId)
            }).start()
        },
        cycleSnowIntensity: {
            UrgramSettingsStore.shared.update { settings in
                settings.snowIntensity = (settings.snowIntensity + 1) % 3
            }
        }
    )

    let presentationThemeSettingsSignal = context.sharedContext.accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.presentationThemeSettings])
    |> map { values -> PresentationThemeSettings in
        return values.entries[ApplicationSpecificSharedDataKeys.presentationThemeSettings]?.get(PresentationThemeSettings.self) ?? PresentationThemeSettings.defaultSettings
    }
    let archiveHiddenSignal = context.engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.ApplicationSpecificPreference(key: ApplicationSpecificPreferencesKeys.chatArchiveSettings))
    |> map { entry -> Bool in
        return entry?.get(ChatArchiveSettings.self)?.isHiddenByDefault ?? false
    }

    self.arguments = arguments
    self.draftPromise = draftPromise
    self.themeSettingsValue = themeSettingsValue
    self.presentationThemeSettingsSignal = presentationThemeSettingsSignal
    self.archiveHiddenSignal = archiveHiddenSignal
    }

    func entries(presentationData: PresentationData, settings: UrgramSettings, draft: UrgramStudioDraft, themeSettings: PresentationThemeSettings, archiveHidden: Bool) -> [UrgramStudioControllerEntry] {
        return urgramStudioControllerEntries(presentationData: presentationData, settings: settings, draft: draft, themeSettings: themeSettings, archiveHidden: archiveHidden)
    }
}

// MARK: - Color editor

private struct UrgramStudioPaletteColor {
    let argb: UInt32
    let en: String
    let ar: String
}

private let urgramStudioPalette: [UrgramStudioPaletteColor] = [
    UrgramStudioPaletteColor(argb: 0xff2aabee, en: "Blue", ar: "أزرق"),
    UrgramStudioPaletteColor(argb: 0xff00c2e8, en: "Cyan", ar: "سماوي"),
    UrgramStudioPaletteColor(argb: 0xff00b894, en: "Teal", ar: "فيروزي"),
    UrgramStudioPaletteColor(argb: 0xff4dcc5e, en: "Green", ar: "أخضر"),
    UrgramStudioPaletteColor(argb: 0xffffd60a, en: "Yellow", ar: "أصفر"),
    UrgramStudioPaletteColor(argb: 0xffff9500, en: "Orange", ar: "برتقالي"),
    UrgramStudioPaletteColor(argb: 0xfff55783, en: "Pink", ar: "وردي"),
    UrgramStudioPaletteColor(argb: 0xffff3b30, en: "Red", ar: "أحمر"),
    UrgramStudioPaletteColor(argb: 0xff7b2ff7, en: "Purple", ar: "بنفسجي"),
    UrgramStudioPaletteColor(argb: 0xff5e5ce6, en: "Violet", ar: "أرجواني"),
    UrgramStudioPaletteColor(argb: 0xffa2845e, en: "Brown", ar: "بني"),
    UrgramStudioPaletteColor(argb: 0xff8e8e93, en: "Gray", ar: "رمادي"),
    UrgramStudioPaletteColor(argb: 0xff000000, en: "Black", ar: "أسود"),
    UrgramStudioPaletteColor(argb: 0xffffffff, en: "White", ar: "أبيض")
]

private enum UrgramStudioColorComponent {
    case hue
    case saturation
    case brightness
}

// URGRAM (build 44): organized shade strips at the top of the colour
// editor — one row per hue family (reds, oranges, yellows, greens,
// blues, purples) plus a neutrals row, six shades each from deep to
// pale, generated in HSB so the ramps are even. Tapping a shade sets
// the colour in place (the editor stays open for slider fine-tuning,
// unlike the named presets below which pick-and-dismiss).
private func urgramStudioShadeColor(hue: CGFloat, saturation: CGFloat, brightness: CGFloat) -> UInt32 {
    return UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1.0).argb
}

private let urgramStudioShadeFamilies: [[UInt32]] = {
    let hueFamilies: [CGFloat] = [0.0, 0.07, 0.13, 0.35, 0.58, 0.76]
    let steps: [(CGFloat, CGFloat)] = [(0.85, 0.30), (0.80, 0.48), (0.85, 0.66), (0.92, 0.82), (1.0, 0.97), (0.45, 0.95)]
    var families: [[UInt32]] = hueFamilies.map { hue in
        steps.map { urgramStudioShadeColor(hue: hue, saturation: $0.0, brightness: $0.1) }
    }
    families.append([0.05, 0.22, 0.40, 0.58, 0.76, 0.94].map { urgramStudioShadeColor(hue: 0.0, saturation: 0.0, brightness: $0) })
    return families
}()

private final class UrgramStudioColorControllerArguments {
    let selectPreset: (Int) -> Void
    let selectShade: (UInt32) -> Void
    let updateComponent: (UrgramStudioColorComponent, CGFloat) -> Void

    init(selectPreset: @escaping (Int) -> Void, selectShade: @escaping (UInt32) -> Void, updateComponent: @escaping (UrgramStudioColorComponent, CGFloat) -> Void) {
        self.selectPreset = selectPreset
        self.selectShade = selectShade
        self.updateComponent = updateComponent
    }
}

private enum UrgramStudioColorSection: Int32 {
    case shades
    case current
    case presets
    case custom
}

private enum UrgramStudioColorControllerEntry: ItemListNodeEntry {
    case shadesHeader
    case shadeStrip(Int, Int)
    case currentHeader
    case currentSwatch(UInt32)
    case presetsHeader
    case preset(Int)
    case customHeader
    case hue(CGFloat)
    case saturation(CGFloat)
    case brightness(CGFloat)

    var section: ItemListSectionId {
        switch self {
        case .shadesHeader, .shadeStrip:
            return UrgramStudioColorSection.shades.rawValue
        case .currentHeader, .currentSwatch:
            return UrgramStudioColorSection.current.rawValue
        case .presetsHeader, .preset:
            return UrgramStudioColorSection.presets.rawValue
        case .customHeader, .hue, .saturation, .brightness:
            return UrgramStudioColorSection.custom.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        case .shadesHeader: return -20
        case let .shadeStrip(family, _): return -19 + Int32(family)
        case .currentHeader: return 0
        case .currentSwatch: return 1
        case .presetsHeader: return 10
        case let .preset(index): return 20 + Int32(index)
        case .customHeader: return 40
        case .hue: return 41
        case .saturation: return 42
        case .brightness: return 43
        }
    }

    static func <(lhs: UrgramStudioColorControllerEntry, rhs: UrgramStudioColorControllerEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! UrgramStudioColorControllerArguments
        let isArabic = urgramIsArabicLanguage(presentationData)
        switch self {
        case .shadesHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Color Shades", "درجات الألوان"), sectionId: self.section)
        case let .shadeStrip(family, selectedIndex):
            let shades = urgramStudioShadeFamilies[family]
            return UrgramStudioPresetsStripItem(systemStyle: .glass, theme: presentationData.theme, colors: shades.map { Int32(bitPattern: $0) }, selectedIndex: selectedIndex, sectionId: self.section, action: { index in
                if index >= 0 && index < shades.count {
                    arguments.selectShade(shades[index])
                }
            })
        case .currentHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Current Color", "اللون الحالي"), sectionId: self.section)
        case let .currentSwatch(value):
            return ItemListPeerActionItem(presentationData: presentationData, systemStyle: .glass, icon: urgramStudioSwatchImage(value), title: urgramStudioHexString(value), sectionId: self.section, height: .generic, color: .disabled, editing: false, action: nil)
        case .presetsHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Presets", "ألوان جاهزة"), sectionId: self.section)
        case let .preset(index):
            let paletteColor = urgramStudioPalette[index]
            return ItemListPeerActionItem(presentationData: presentationData, systemStyle: .glass, icon: urgramStudioSwatchImage(paletteColor.argb), title: isArabic ? paletteColor.ar : paletteColor.en, sectionId: self.section, height: .generic, color: .accent, editing: false, action: {
                arguments.selectPreset(index)
            })
        case .customHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Custom Color", "لون مخصص"), sectionId: self.section)
        case let .hue(value):
            return UrgramStudioSliderItem(systemStyle: .glass, theme: presentationData.theme, title: urgramText(presentationData, "Hue", "الدرجة"), value: value, sectionId: self.section, updated: { newValue in
                arguments.updateComponent(.hue, newValue)
            })
        case let .saturation(value):
            return UrgramStudioSliderItem(systemStyle: .glass, theme: presentationData.theme, title: urgramText(presentationData, "Saturation", "التشبع"), value: value, sectionId: self.section, updated: { newValue in
                arguments.updateComponent(.saturation, newValue)
            })
        case let .brightness(value):
            return UrgramStudioSliderItem(systemStyle: .glass, theme: presentationData.theme, title: urgramText(presentationData, "Brightness", "السطوع"), value: value, sectionId: self.section, updated: { newValue in
                arguments.updateComponent(.brightness, newValue)
            })
        }
    }
}

private struct UrgramStudioHSB {
    var hue: CGFloat
    var saturation: CGFloat
    var brightness: CGFloat
}

public func urgramStudioColorController(context: AccountContext, title: String, initialColor: UInt32, updated: @escaping (UInt32) -> Void) -> ViewController {
    var dismissImpl: (() -> Void)?

    let colorPromise = ValuePromise<UInt32>(initialColor, ignoreRepeated: true)
    let initialUIColor = UIColor(argb: initialColor)
    var initialHue: CGFloat = 0.58
    var initialSaturation: CGFloat = 0.75
    var initialBrightness: CGFloat = 0.93
    initialUIColor.getHue(&initialHue, saturation: &initialSaturation, brightness: &initialBrightness, alpha: nil)
    let hsbValue = Atomic<UrgramStudioHSB>(value: UrgramStudioHSB(hue: initialHue, saturation: initialSaturation, brightness: initialBrightness))

    let arguments = UrgramStudioColorControllerArguments(
        selectPreset: { index in
            let color = urgramStudioPalette[index].argb
            var hue: CGFloat = 0.0
            var saturation: CGFloat = 0.0
            var brightness: CGFloat = 0.0
            UIColor(argb: color).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
            let _ = hsbValue.swap(UrgramStudioHSB(hue: hue, saturation: saturation, brightness: brightness))
            colorPromise.set(color)
            updated(color)
            dismissImpl?()
        },
        selectShade: { color in
            // URGRAM (build 44): a shade tap sets the colour in place
            // (HSB sliders follow it) and the editor STAYS OPEN —
            // shades are the fine-tuning surface, presets dismiss.
            var hue: CGFloat = 0.0
            var saturation: CGFloat = 0.0
            var brightness: CGFloat = 0.0
            UIColor(argb: color).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
            let _ = hsbValue.swap(UrgramStudioHSB(hue: hue, saturation: saturation, brightness: brightness))
            colorPromise.set(color)
            updated(color)
        },
        updateComponent: { component, value in
            var hsb = hsbValue.with { $0 }
            switch component {
            case .hue:
                hsb.hue = value
            case .saturation:
                hsb.saturation = value
            case .brightness:
                hsb.brightness = value
            }
            let _ = hsbValue.swap(hsb)
            let color = UIColor(hue: hsb.hue, saturation: hsb.saturation, brightness: hsb.brightness, alpha: 1.0).argb
            colorPromise.set(color)
            updated(color)
        }
    )

    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        colorPromise.get()
    )
    |> deliverOnMainQueue
    |> map { presentationData, color -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        let updatedTheme = presentationData.theme.withModalBlocksBackground()
        presentationData = presentationData.withUpdated(theme: updatedTheme)

        let hsb = hsbValue.with { $0 }
        var entries: [UrgramStudioColorControllerEntry] = []
        // URGRAM (build 44): the shade strips sit at the very top of
        // the editor, above the current-colour swatch, the named
        // presets and the HSB sliders.
        entries.append(.shadesHeader)
        for (family, shades) in urgramStudioShadeFamilies.enumerated() {
            entries.append(.shadeStrip(family, shades.firstIndex(of: color) ?? -1))
        }
        entries.append(.currentHeader)
        entries.append(.currentSwatch(color))
        entries.append(.presetsHeader)
        for index in urgramStudioPalette.indices {
            entries.append(.preset(index))
        }
        entries.append(.customHeader)
        entries.append(.hue(hsb.hue))
        entries.append(.saturation(hsb.saturation))
        entries.append(.brightness(hsb.brightness))

        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: true)

        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    dismissImpl = { [weak controller] in
        controller?.dismiss()
    }
    return controller
}
