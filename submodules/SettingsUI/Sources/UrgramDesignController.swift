import Foundation
import UIKit
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import PresentationDataUtils
import AccountContext

// URGRAM (تصميم): the dedicated Design page. First thing the user sees
// is a live preview of the design (chat-list card, chat bubbles, input
// bar, navigation bar) rendered from the current settings; below it,
// every design control: accent color, message corners, frosted bars,
// holiday look, navigation icons, settings cards, compact
// list, stories bar. Changing any control re-renders the preview.

private func urgramDesignAccentColors(_ accent: Int32) -> (UIColor, UIColor) {
    let palette: [(UInt32, UInt32)] = [(0x920019, 0x68000f), (0x30d158, 0x1f9d4d), (0x0a84ff, 0x0060df), (0xbf5af2, 0x8e2de2), (0xff9f0a, 0xe07b00)]
    let pair = palette[min(max(Int(accent), 0), palette.count - 1)]
    return (UIColor(rgb: pair.0), UIColor(rgb: pair.1))
}

private func urgramDesignPreviewImage(settings: UrgramSettings, isArabic: Bool, width: CGFloat) -> UIImage {
    let height: CGFloat = 380.0
    let (accent, accentDeep) = urgramDesignAccentColors(settings.xgramAccent)
    let page = UIColor(rgb: 0x000000)
    let card = UIColor(rgb: 0x151110)
    let radius = CGFloat(min(max(settings.xgramBubbleRadius, 8), 28))
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
    return renderer.image { context in
        let cg = context.cgContext
        page.setFill()
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func text(_ string: String, _ rect: CGRect, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor = .white, alignment: NSTextAlignment = .natural) {
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            style.lineBreakMode = .byTruncatingTail
            (string as NSString).draw(in: rect, withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style])
        }
        let rtl = isArabic
        // Chat-list card row with a real name, message, time and badge.
        UIColor.black.setFill()
        cg.fill(CGRect(x: 0, y: 0, width: width, height: 84))
        UIColor(rgb: 0xffffff, alpha: 0.12).setFill()
        cg.fill(CGRect(x: 76, y: 83, width: width - 76, height: 1))
        accent.setFill()
        let avatarX: CGFloat = rtl ? width - 64 : 24
        cg.fillEllipse(in: CGRect(x: avatarX, y: 26, width: 40, height: 40))
        text(rtl ? "ع" : "A", CGRect(x: avatarX, y: 34, width: 40, height: 24), size: 18, weight: .semibold, alignment: .center)
        let textX: CGFloat = 76
        let textWidth = width - 170
        text(rtl ? "عبدالباسط خضير" : "Abdulbasit Khudair", CGRect(x: textX, y: 24, width: textWidth, height: 22), size: 16, weight: .semibold, alignment: rtl ? .right : .left)
        text(rtl ? "هيجي راح يطلع تصميمك" : "This is how your design looks", CGRect(x: textX, y: 48, width: textWidth, height: 20), size: 13, color: UIColor(rgb: 0xffffff, alpha: 0.55), alignment: rtl ? .right : .left)
        text("11:00", CGRect(x: rtl ? 24 : width - 76, y: 24, width: 52, height: 18), size: 12, color: UIColor(rgb: 0xffffff, alpha: 0.5), alignment: rtl ? .left : .right)
        accent.setFill()
        let badgeX: CGFloat = rtl ? 36 : width - 52
        UIBezierPath(roundedRect: CGRect(x: badgeX, y: 48, width: 24, height: 20), cornerRadius: 10).fill()
        text("3", CGRect(x: badgeX, y: 49, width: 24, height: 18), size: 12, weight: .semibold, alignment: .center)
        // Incoming bubble with real text.
        card.setFill()
        let incomingRect = CGRect(x: rtl ? width * 0.42 - 12 : 12, y: 96, width: width * 0.58, height: 56)
        UIBezierPath(roundedRect: incomingRect, cornerRadius: radius).fill()
        text(rtl ? "شلونك ابو العبد؟" : "How are you?", CGRect(x: incomingRect.minX + 14, y: 106, width: incomingRect.width - 28, height: 20), size: 15, alignment: rtl ? .right : .left)
        text(rtl ? "التصميم صار مرتب" : "The design looks tidy", CGRect(x: incomingRect.minX + 14, y: 128, width: incomingRect.width - 28, height: 20), size: 15, alignment: rtl ? .right : .left)
        // Outgoing bubble (accent gradient) with real text.
        let outgoingRect = CGRect(x: rtl ? 12 : width * 0.34, y: 164, width: width * 0.58, height: 56)
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [accent.cgColor, accentDeep.cgColor] as CFArray, locations: [0, 1])!
        cg.saveGState()
        UIBezierPath(roundedRect: outgoingRect, cornerRadius: radius).addClip()
        cg.drawLinearGradient(gradient, start: CGPoint(x: outgoingRect.minX, y: outgoingRect.minY), end: CGPoint(x: outgoingRect.maxX, y: outgoingRect.maxY), options: [])
        cg.restoreGState()
        text(rtl ? "تمام، هيجي أريده" : "Perfect, just like this", CGRect(x: outgoingRect.minX + 14, y: 174, width: outgoingRect.width - 28, height: 20), size: 15, alignment: rtl ? .right : .left)
        text("11:01 ✓✓", CGRect(x: outgoingRect.minX + 14, y: 196, width: outgoingRect.width - 28, height: 18), size: 12, color: UIColor(rgb: 0xffffff, alpha: 0.8), alignment: rtl ? .left : .right)
        // Input bar with placeholder and send button.
        let barAlpha: CGFloat = settings.xgramFrostedBars ? 0.82 : 1.0
        UIColor(rgb: 0x14141c, alpha: barAlpha).setFill()
        UIBezierPath(roundedRect: CGRect(x: 12, y: 236, width: width - 24, height: 48), cornerRadius: 24).fill()
        card.setFill()
        let fieldRect = CGRect(x: rtl ? 64 : 52, y: 244, width: width - 128, height: 32)
        UIBezierPath(roundedRect: fieldRect, cornerRadius: 16).fill()
        text(rtl ? "رسالة" : "Message", CGRect(x: fieldRect.minX + 14, y: 250, width: fieldRect.width - 28, height: 20), size: 15, color: UIColor(rgb: 0xffffff, alpha: 0.45), alignment: rtl ? .right : .left)
        accent.setFill()
        let sendX: CGFloat = rtl ? 24 : width - 56
        cg.fillEllipse(in: CGRect(x: sendX, y: 244, width: 32, height: 32))
        if let arrow = UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))?.withTintColor(.white, renderingMode: .alwaysOriginal) {
            arrow.draw(in: CGRect(x: sendX + 8, y: 252, width: 16, height: 16))
        }
        // Navigation bar: the five real tabs with icons and labels.
        UIColor(rgb: 0x101018, alpha: barAlpha).setFill()
        UIBezierPath(roundedRect: CGRect(x: 12, y: 300, width: width - 24, height: 62), cornerRadius: 24).fill()
        var tabs: [(String, String)] = []
        if settings.navShowCalls {
            tabs.append(("phone", rtl ? "مكالمات" : "Calls"))
        }
        tabs.append(("bubble.left", rtl ? "محادثات" : "Chats"))
        if settings.navShowActivity {
            tabs.append(("bell", rtl ? "نشاط" : "Activity"))
        }
        if settings.navShowProfile {
            tabs.append(("person", rtl ? "ملفي" : "Profile"))
        }
        tabs.append(("gearshape", rtl ? "إعدادات" : "Settings"))
        for (index, tab) in tabs.enumerated() {
            let visualIndex = rtl ? tabs.count - 1 - index : index
            let centerX = 12 + (width - 24) * (CGFloat(visualIndex) + 0.5) / CGFloat(tabs.count)
            let selected = tab.0 == "bubble.left"
            let tint = selected ? accent : UIColor(rgb: 0xffffff, alpha: 0.55)
            if let icon = UIImage(systemName: tab.0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))?.withTintColor(tint, renderingMode: .alwaysOriginal) {
                icon.draw(in: CGRect(x: centerX - 12, y: 310, width: 24, height: 24))
            }
            text(tab.1, CGRect(x: centerX - 34, y: 338, width: 68, height: 16), size: 11, color: tint, alignment: .center)
        }
        if settings.xgramHolidayLook {
            UIColor(rgb: 0xffffff, alpha: 0.8).setFill()
            for index in 0 ..< 40 {
                let x = CGFloat((index * 73) % Int(max(width, 1)))
                let y = CGFloat((index * 41) % 370)
                cg.fillEllipse(in: CGRect(x: x, y: y, width: 3, height: 3))
            }
        }
    }
}

private final class UrgramDesignPreviewItem: ListViewItem, ItemListItem {
    let presentationData: ItemListPresentationData
    let settings: UrgramSettings
    let sectionId: ItemListSectionId

    init(presentationData: ItemListPresentationData, settings: UrgramSettings, sectionId: ItemListSectionId) {
        self.presentationData = presentationData
        self.settings = settings
        self.sectionId = sectionId
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = UrgramDesignPreviewItemNode()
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
            if let nodeValue = node() as? UrgramDesignPreviewItemNode {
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

    var selectable: Bool = false

    func selected(listView: ListView) {
        listView.clearHighlightAnimated(true)
    }
}

private final class UrgramDesignPreviewItemNode: ListViewItemNode {
    private let imageNode: ASImageNode

    init() {
        self.imageNode = ASImageNode()
        self.imageNode.contentMode = .scaleToFill
        self.imageNode.cornerRadius = 18.0
        self.imageNode.clipsToBounds = true
        super.init(layerBacked: false)
        self.addSubnode(self.imageNode)
    }

    func asyncLayout() -> (_ item: UrgramDesignPreviewItem, _ params: ListViewItemLayoutParams, _ neighbors: ItemListNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        return { [weak self] item, params, neighbors in
            let insets = itemListNeighborsGroupedInsets(neighbors, params)
            let contentWidth = params.width - params.leftInset - params.rightInset
            let height: CGFloat = 380.0
            let isArabic = urgramIsArabicLanguage(item.presentationData)
            let image = urgramDesignPreviewImage(settings: item.settings, isArabic: isArabic, width: contentWidth)
            let layout = ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: height), insets: insets)
            return (layout, { [weak self] in
                guard let self else {
                    return
                }
                self.imageNode.image = image
                self.imageNode.frame = CGRect(x: params.leftInset, y: 0.0, width: contentWidth, height: height)
            })
        }
    }
}

private enum UrgramDesignSection: Int32 {
    case preview
    case controls
}

private enum UrgramDesignControllerEntry: ItemListNodeEntry {
    case preview(UrgramSettings)
    case header
    case designEnabled(Bool)
    case accent(Int32)
    case bubbleRadius(Int32)
    case frostedBars(Bool)
    case holidayLook(Bool)
    case settingsCards(Bool)
    case navShowCalls(Bool)
    case navShowActivity(Bool)
    case navShowProfile(Bool)
    case largeProfileAvatar(Bool)
    case hideSettingsSearchButton(Bool)
    case compactChatList(Bool)
    case hideStoriesBar(Bool)
    case hideEditButton(Bool)
    case hideProxyButton(Bool)
    case hideComposeButton(Bool)
    case hideStoryButton(Bool)

    var section: ItemListSectionId {
        switch self {
        case .preview:
            return UrgramDesignSection.preview.rawValue
        default:
            return UrgramDesignSection.controls.rawValue
        }
    }

    var stableId: Int32 {
        switch self {
        case .preview: return 0
        case .header: return 10
        case .designEnabled: return 11
        case .accent: return 12
        case .bubbleRadius: return 13
        case .frostedBars: return 14
        case .holidayLook: return 15
        case .settingsCards: return 17
        case .navShowCalls: return 22
        case .navShowActivity: return 23
        case .navShowProfile: return 24
        case .largeProfileAvatar: return 18
        case .hideSettingsSearchButton: return 29
        case .compactChatList: return 19
        case .hideStoriesBar: return 20
        case .hideEditButton: return 25
        case .hideProxyButton: return 26
        case .hideComposeButton: return 27
        case .hideStoryButton: return 28
        }
    }

    static func <(lhs: UrgramDesignControllerEntry, rhs: UrgramDesignControllerEntry) -> Bool {
        if lhs.section != rhs.section {
            return lhs.section < rhs.section
        }
        return lhs.stableId < rhs.stableId
    }

    static func ==(lhs: UrgramDesignControllerEntry, rhs: UrgramDesignControllerEntry) -> Bool {
        switch (lhs, rhs) {
        case let (.preview(lhsSettings), .preview(rhsSettings)):
            return lhsSettings.xgramAccent == rhsSettings.xgramAccent && lhsSettings.xgramBubbleRadius == rhsSettings.xgramBubbleRadius && lhsSettings.xgramFrostedBars == rhsSettings.xgramFrostedBars && lhsSettings.xgramHolidayLook == rhsSettings.xgramHolidayLook && lhsSettings.navShowCalls == rhsSettings.navShowCalls && lhsSettings.navShowActivity == rhsSettings.navShowActivity && lhsSettings.navShowProfile == rhsSettings.navShowProfile
        case (.header, .header):
            return true
        case let (.designEnabled(lhsValue), .designEnabled(rhsValue)):
            return lhsValue == rhsValue
        case let (.accent(lhsValue), .accent(rhsValue)):
            return lhsValue == rhsValue
        case let (.bubbleRadius(lhsValue), .bubbleRadius(rhsValue)):
            return lhsValue == rhsValue
        case let (.frostedBars(lhsValue), .frostedBars(rhsValue)):
            return lhsValue == rhsValue
        case let (.holidayLook(lhsValue), .holidayLook(rhsValue)):
            return lhsValue == rhsValue
        case let (.navShowCalls(lhsValue), .navShowCalls(rhsValue)):
            return lhsValue == rhsValue
        case let (.navShowActivity(lhsValue), .navShowActivity(rhsValue)):
            return lhsValue == rhsValue
        case let (.navShowProfile(lhsValue), .navShowProfile(rhsValue)):
            return lhsValue == rhsValue
        case let (.settingsCards(lhsValue), .settingsCards(rhsValue)):
            return lhsValue == rhsValue
        case let (.largeProfileAvatar(lhsValue), .largeProfileAvatar(rhsValue)):
            return lhsValue == rhsValue
        case let (.hideSettingsSearchButton(lhsValue), .hideSettingsSearchButton(rhsValue)):
            return lhsValue == rhsValue
        case let (.compactChatList(lhsValue), .compactChatList(rhsValue)):
            return lhsValue == rhsValue
        case let (.hideStoriesBar(lhsValue), .hideStoriesBar(rhsValue)):
            return lhsValue == rhsValue
        case let (.hideEditButton(lhsValue), .hideEditButton(rhsValue)):
            return lhsValue == rhsValue
        case let (.hideProxyButton(lhsValue), .hideProxyButton(rhsValue)):
            return lhsValue == rhsValue
        case let (.hideComposeButton(lhsValue), .hideComposeButton(rhsValue)):
            return lhsValue == rhsValue
        case let (.hideStoryButton(lhsValue), .hideStoryButton(rhsValue)):
            return lhsValue == rhsValue
        default:
            return false
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        // Rebuild the presentation theme so color/design changes apply
        // immediately, not only after a restart.
        let refreshTheme: () -> Void = {
            if let context = arguments as? AccountContext {
                let _ = updatePresentationThemeSettingsInteractively(accountManager: context.sharedContext.accountManager, { $0 }).start()
            }
        }
        switch self {
        case let .preview(settings):
            return UrgramDesignPreviewItem(presentationData: presentationData, settings: settings, sectionId: self.section)
        case .header:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "Colors & Controls", "الألوان والتحكم"), sectionId: self.section)
        case let .designEnabled(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Expressive Design", "التصميم التعبيري"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.xgramDesignEnabled = value
                }
                refreshTheme()
            })
        case let .accent(value):
            let names = [urgramText(presentationData, "Crimson", "قرمزي"), urgramText(presentationData, "Green", "أخضر"), urgramText(presentationData, "Blue", "أزرق"), urgramText(presentationData, "Purple", "بنفسجي"), urgramText(presentationData, "Orange", "برتقالي")]
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Accent Color", "لون التمييز"), label: names[min(max(Int(value), 0), names.count - 1)], sectionId: self.section, style: .blocks, action: {
                UrgramSettingsStore.shared.update { settings in
                    settings.xgramAccent = (settings.xgramAccent + 1) % 5
                }
                refreshTheme()
            })
        case let .bubbleRadius(value):
            return UrgramStudioSliderItem(systemStyle: .glass, theme: presentationData.theme, title: urgramText(presentationData, "Message Corners", "زوايا الرسائل") + " — \(value)", value: CGFloat(value - 8) / 20.0, sectionId: self.section, updated: { newValue in
                let radius = Int32(8 + (newValue * 20.0).rounded())
                UrgramSettingsStore.shared.update { settings in
                    settings.xgramBubbleRadius = min(28, max(8, radius))
                }
            })
        case let .frostedBars(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Frosted Bars", "أشرطة زجاجية"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.xgramFrostedBars = value
                }
                refreshTheme()
            })
        case let .holidayLook(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Holiday Look", "مظهر العطلة"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.xgramHolidayLook = value
                }
            })
        case let .settingsCards(value):
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Settings Page", "صفحة الإعدادات"), label: value ? urgramText(presentationData, "Cards", "كروت") : urgramText(presentationData, "List", "قائمة"), sectionId: self.section, style: .blocks, action: {
                UrgramSettingsStore.shared.update { settings in
                    settings.xgramSettingsCards = !settings.xgramSettingsCards
                }
                refreshTheme()
            })
        case let .navShowCalls(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Calls Tab", "تبويب المكالمات"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.navShowCalls = value
                }
            })
        case let .navShowActivity(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Activity Tab", "تبويب النشاط"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.navShowActivity = value
                }
            })
        case let .navShowProfile(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Profile Tab", "تبويب الملف الشخصي"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.navShowProfile = value
                }
            })
        case let .largeProfileAvatar(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Large Profile Photo", "صورة بروفايل أكبر"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.largeProfileAvatar = value
                }
            })
        case let .hideSettingsSearchButton(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide Settings Search Button", "إخفاء زر بحث الإعدادات"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.hideSettingsSearchButton = value
                }
            })
        case let .compactChatList(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Compact Chat List", "قائمة محادثات مدمجة"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.compactChatListLayout = value
                }
            })
        case let .hideStoriesBar(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide Stories Bar", "إخفاء شريط القصص"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.hideStoriesBar = value
                }
            })
        case let .hideEditButton(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide Edit Button", "إخفاء زر تحرير"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.homeHideEditButton = value
                }
            })
        case let .hideProxyButton(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide Proxy Button", "إخفاء زر البروكسي"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.hideProxyButton = value
                }
            })
        case let .hideComposeButton(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide New Chat Button", "إخفاء زر محادثة جديدة"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.homeHideComposeButton = value
                }
            })
        case let .hideStoryButton(value):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: urgramText(presentationData, "Hide Story Button", "إخفاء زر القصة"), value: value, sectionId: self.section, style: .blocks, updated: { value in
                UrgramSettingsStore.shared.update { settings in
                    settings.homeHideStoryButton = value
                }
            })
        }
    }
}

public func urgramDesignController(context: AccountContext) -> ViewController {
    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        UrgramSettingsStore.shared.settingsSignal
    )
    |> deliverOnMainQueue
    |> map { presentationData, settings -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        let updatedTheme = presentationData.theme.withModalBlocksBackground()
        presentationData = presentationData.withUpdated(theme: updatedTheme)
        let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(isArabic ? "تصميم" : "Design"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let entries: [UrgramDesignControllerEntry] = [
            .preview(settings),
            .header,
            .designEnabled(settings.xgramDesignEnabled),
            .accent(settings.xgramAccent),
            .bubbleRadius(settings.xgramBubbleRadius),
            .frostedBars(settings.xgramFrostedBars),
            .holidayLook(settings.xgramHolidayLook),
            .settingsCards(settings.xgramSettingsCards),
            .navShowCalls(settings.navShowCalls),
            .navShowActivity(settings.navShowActivity),
            .navShowProfile(settings.navShowProfile),
            .largeProfileAvatar(settings.largeProfileAvatar),
            .hideSettingsSearchButton(settings.hideSettingsSearchButton),
            .compactChatList(settings.compactChatListLayout),
            .hideStoriesBar(settings.hideStoriesBar),
            .hideEditButton(settings.homeHideEditButton),
            .hideProxyButton(settings.hideProxyButton),
            .hideComposeButton(settings.homeHideComposeButton),
            .hideStoryButton(settings.homeHideStoryButton)
        ]
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: true)
        return (controllerState, (listState, context))
    }
    return ItemListController(context: context, state: signal)
}
