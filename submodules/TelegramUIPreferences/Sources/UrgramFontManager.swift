import Foundation
import CoreText
import UIKit

// URGRAM (item 22): font registration and resolution.
// - Built-in choices (Arabic families first — Almarai, Tajawal, Cairo,
//   Readex Pro, IBM Plex Sans Arabic, Noto Kufi Arabic, El Messiri, Mada,
//   Amiri, Aref Ruqaa, Changa — plus Google Sans Flex; all SIL OFL, license
//   texts beside the fonts) ship in the app bundle under
//   Resources/UrgramFonts (picked up by the existing AppResources filegroup
//   glob in Telegram/BUILD) and are registered with CoreText for the process
//   scope on first use. Variable fonts were instantiated to static
//   Regular/Medium/Bold faces so every weight resolves on iOS.
// - User-imported .ttf/.otf files are copied to Application Support/UrgramFonts
//   and registered the same way.
// The resolved family name is pushed into `Font.urgramCustomFamilyName`
// (Display) from SharedAccountContext.
public enum UrgramFontManager {
    // URGRAM: displayName is what the picker shows (Arabic name first so it
    // reads naturally in the Arabic UI); familyName must match the fonts'
    // typographic family exactly or UIFont.fontNames(forFamilyName:) is empty.
    public static let builtInChoices: [(id: String, familyName: String, displayName: String, fileNames: [String])] = [
        ("almarai", "Almarai", "المراعي Almarai", ["Almarai-Regular.ttf", "Almarai-Bold.ttf", "Almarai-ExtraBold.ttf"]),
        ("tajawal", "Tajawal", "تجوّل Tajawal", ["Tajawal-Regular.ttf", "Tajawal-Medium.ttf", "Tajawal-Bold.ttf"]),
        ("cairo", "Cairo", "القاهرة Cairo", ["Cairo.ttf"]),
        ("readexPro", "Readex Pro", "ريدكس برو Readex Pro", ["ReadexPro-Regular.ttf", "ReadexPro-Medium.ttf", "ReadexPro-Bold.ttf"]),
        ("plexArabic", "IBM Plex Sans Arabic", "بلكس عربي IBM Plex", ["IBMPlexSansArabic-Regular.ttf", "IBMPlexSansArabic-Bold.ttf"]),
        ("notoKufi", "Noto Kufi Arabic", "كوفي Noto Kufi", ["NotoKufiArabic-Regular.ttf", "NotoKufiArabic-Medium.ttf", "NotoKufiArabic-Bold.ttf"]),
        ("elMessiri", "El Messiri", "المسيري El Messiri", ["ElMessiri-Regular.ttf", "ElMessiri-Medium.ttf", "ElMessiri-Bold.ttf"]),
        ("mada", "Mada", "مدى Mada", ["Mada-Regular.ttf", "Mada-Medium.ttf", "Mada-Bold.ttf"]),
        ("amiri", "Amiri", "أميري Amiri", ["Amiri-Regular.ttf", "Amiri-Bold.ttf"]),
        ("arefRuqaa", "Aref Ruqaa", "عارف رقعة Aref Ruqaa", ["ArefRuqaa-Regular.ttf", "ArefRuqaa-Bold.ttf"]),
        ("changa", "Changa", "شانغا Changa", ["Changa-Regular.ttf", "Changa-Medium.ttf", "Changa-Bold.ttf"]),
        ("googleSansFlex", "Google Sans Flex", "Google Sans Flex", ["GoogleSansFlex.ttf"])
    ]

    private static var didRegisterBuiltInFonts = false

    public static func importedFontsDirectory() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = base.appendingPathComponent("UrgramFonts", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        }
        return directory
    }

    private static func registerFont(at url: URL) {
        var error: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
            // Already registered (or invalid) — both are non-fatal here.
            let _ = error?.takeRetainedValue()
        }
    }

    public static func registerBuiltInFontsIfNeeded() {
        if didRegisterBuiltInFonts {
            return
        }
        didRegisterBuiltInFonts = true
        guard let resourcePath = Bundle.main.resourcePath else {
            return
        }
        let wanted = Set(builtInChoices.flatMap { $0.fileNames })
        guard let enumerator = FileManager.default.enumerator(atPath: resourcePath) else {
            return
        }
        for case let file as String in enumerator {
            if wanted.contains((file as NSString).lastPathComponent) {
                registerFont(at: URL(fileURLWithPath: (resourcePath as NSString).appendingPathComponent(file)))
            }
        }
    }

    // URGRAM: returns (postScriptName, familyName) for a font file URL, or nil.
    public static func fontNames(at url: URL) -> (postScriptName: String, familyName: String)? {
        guard let provider = CGDataProvider(url: url as CFURL), let cgFont = CGFont(provider) else {
            return nil
        }
        let ctFont = CTFontCreateWithGraphicsFont(cgFont, 0.0, nil, nil)
        let postScriptName = CTFontCopyPostScriptName(ctFont) as String
        let familyName = CTFontCopyFamilyName(ctFont) as String
        return (postScriptName, familyName)
    }

    // URGRAM: copies a picked font file into Application Support and registers
    // it. Returns the stored file name plus the font's names, or nil on failure.
    public static func importFont(from sourceUrl: URL) -> (fileName: String, postScriptName: String, familyName: String)? {
        guard let directory = importedFontsDirectory() else {
            return nil
        }
        let accessing = sourceUrl.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                sourceUrl.stopAccessingSecurityScopedResource()
            }
        }
        let fileName = sourceUrl.lastPathComponent
        let destination = directory.appendingPathComponent(fileName)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: sourceUrl, to: destination)
        } catch {
            return nil
        }
        registerFont(at: destination)
        guard let names = fontNames(at: destination) else {
            return nil
        }
        return (fileName, names.postScriptName, names.familyName)
    }

    public static func registerImportedFontIfNeeded(settings: UrgramSettings) {
        guard let fileName = settings.customFontFileName, let directory = importedFontsDirectory() else {
            return
        }
        let url = directory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: url.path) {
            registerFont(at: url)
        }
    }

    // URGRAM: the family name to hand to Display's Font factory, or nil for the
    // system font.
    public static func resolvedFamilyName(settings: UrgramSettings) -> String? {
        registerBuiltInFontsIfNeeded()
        switch settings.fontChoice {
        case "custom":
            registerImportedFontIfNeeded(settings: settings)
            return settings.customFontName
        default:
            if let choice = builtInChoices.first(where: { $0.id == settings.fontChoice }) {
                return choice.familyName
            }
            return nil
        }
    }
}
