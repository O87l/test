import Foundation
import TelegramCore
import SwiftSignalKit

// URGRAM: profile identity registry (banner + extended ID card).
//
// Settled design: a public Telegram supergroup acts as the registry
// "server". A user's identity record is a post in that group whose
// text first line is exactly `URG1|<ownerUserId>`, followed by a JSON
// object {"bio": ..., "links": [...]}. The newest valid record
// wins. A record counts only when the message author IS the profile owner
// (anti-forgery). End users never see the group; publishing joins, posts
// and leaves in the background.
//
// URGRAM (build 47): a publish WITH a banner is TWO posts — the
// photo carrying ONLY the `URG1|<ownerUserId>` header line as its
// caption, and the card record as a separate text message. The old
// single-post format put the whole record text in the photo's
// caption, where a long bio + JSON escaping reaches Telegram's
// 1024-char caption limit and the photo post is rejected (the text
// still landed — build 50's newest record was text-only while a
// photo record existed further up). Single-post records (photo with
// the full record as caption, or text-only) remain valid: readers
// take the card from the newest parseable record and the banner
// from the newest photo-bearing own record, in either format.
//
// This file holds everything that is pure data: the card model, the
// record text make/parse pair, link URL building, and the per-user cache
// of resolved records (Codable, persisted through shared data exactly
// like UrgramSettings). The engine funnels (resolve/search/join/post) live
// in the UI modules that use them: SettingsUI (publish) and PeerInfoScreen
// (read), because they need Postbox message types.

public struct UrgramIdentityLink: Codable, Equatable {
    // instagram | tiktok | x | youtube | web | custom
    public var type: String
    public var value: String

    public init(type: String, value: String) {
        self.type = type
        self.value = value
    }
}

public struct UrgramIdentityCard: Codable, Equatable {
    public var bio: String
    public var links: [UrgramIdentityLink]

    public init(bio: String, links: [UrgramIdentityLink]) {
        self.bio = bio
        self.links = links
    }
}

public enum UrgramIdentityRegistry {
    /// The registry supergroup's public username (baked in by design).
    public static let username = "majqkq"

    /// Cache freshness window: a resolved record is refetched when older.
    public static let cacheLifetime: Double = 24.0 * 60.0 * 60.0

    public static func marker(for userId: Int64) -> String {
        return "URG1|\(userId)"
    }

    public static func recordText(ownerUserId: Int64, card: UrgramIdentityCard) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = []
        let json: String
        if let data = try? encoder.encode(card), let string = String(data: data, encoding: .utf8) {
            json = string
        } else {
            json = "{\"bio\":\"\",\"links\":[]}"
        }
        return marker(for: ownerUserId) + "\n" + json
    }

    /// Parses a candidate record. Returns nil unless the author is the
    /// owner (anti-forgery), the first line is exactly the owner's marker,
    /// and the remainder decodes as a card.
    public static func parseRecord(text: String, authorUserId: Int64, ownerUserId: Int64) -> UrgramIdentityCard? {
        guard authorUserId == ownerUserId else {
            return nil
        }
        let marker = self.marker(for: ownerUserId)
        guard text.hasPrefix(marker) else {
            return nil
        }
        let rest = text.dropFirst(marker.count)
        guard rest.hasPrefix("\n") else {
            return nil
        }
        let jsonText = rest.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = jsonText.data(using: .utf8), let card = try? JSONDecoder().decode(UrgramIdentityCard.self, from: data) else {
            return nil
        }
        return card
    }

    /// URGRAM (build 47): the banner half of a split record — a photo
    /// message whose caption is ONLY the owner's marker line (the
    /// card payload lives in the companion text record). Recognised
    /// so banner scans, the reuse search and cleanup can see split
    /// photo records, which parseRecord rightly rejects (they carry
    /// no card).
    public static func isHeaderOnlyRecord(text: String, authorUserId: Int64, ownerUserId: Int64) -> Bool {
        guard authorUserId == ownerUserId else {
            return false
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines) == self.marker(for: ownerUserId)
    }

    /// True when the message is one of the owner's registry records
    /// in either format: a parseable card record, or a header-only
    /// banner photo record (build 47 split format).
    public static func isOwnRecord(text: String, authorUserId: Int64, ownerUserId: Int64) -> Bool {
        if self.parseRecord(text: text, authorUserId: authorUserId, ownerUserId: ownerUserId) != nil {
            return true
        }
        return self.isHeaderOnlyRecord(text: text, authorUserId: authorUserId, ownerUserId: ownerUserId)
    }

    /// Builds the tappable URL for a link row. Values are user-entered:
    /// bare handles for the social types, a URL (scheme optional) for
    /// web/custom. Returns nil when nothing openable can be formed.
    public static func linkURL(_ link: UrgramIdentityLink) -> String? {
        let raw = link.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return raw
        }
        let handle = raw.hasPrefix("@") ? String(raw.dropFirst()) : raw
        switch link.type {
        case "instagram":
            return handle.isEmpty ? nil : "https://instagram.com/\(handle)"
        case "tiktok":
            return handle.isEmpty ? nil : "https://www.tiktok.com/@\(handle)"
        case "x":
            return handle.isEmpty ? nil : "https://x.com/\(handle)"
        case "youtube":
            return handle.isEmpty ? nil : "https://www.youtube.com/@\(handle)"
        default:
            // web | custom: treat the value as a URL, defaulting to https.
            return "https://\(raw)"
        }
    }

    public static func linkTitle(_ type: String, isArabic: Bool) -> String {
        switch type {
        case "instagram":
            return "Instagram"
        case "tiktok":
            return "TikTok"
        case "x":
            return "X"
        case "youtube":
            return "YouTube"
        case "web":
            return isArabic ? "الموقع" : "Website"
        default:
            return isArabic ? "رابط" : "Link"
        }
    }
}

// MARK: - Resolved-record cache

public struct UrgramIdentityCacheEntry: Codable, Equatable {
    /// nil card (with a fetchedAt) is a negative entry: known no-record.
    public var card: UrgramIdentityCard?
    /// Message id (in the registry peer) of the newest record's banner
    /// photo, when the record carries one.
    public var bannerMessageId: Int32?
    public var fetchedAt: Double

    public init(card: UrgramIdentityCard?, bannerMessageId: Int32?, fetchedAt: Double) {
        self.card = card
        self.bannerMessageId = bannerMessageId
        self.fetchedAt = fetchedAt
    }

    public func isFresh(now: Double) -> Bool {
        return now - self.fetchedAt < UrgramIdentityRegistry.cacheLifetime
    }
}

// URGRAM: one cache row, the persisted (array) form of
// UrgramIdentityCache.entries — see the warning on that struct:
// dictionaries must never be persisted through Postbox Codable.
public struct UrgramIdentityCacheEntryRecord: Codable, Equatable {
    public var key: String
    public var entry: UrgramIdentityCacheEntry

    public init(key: String, entry: UrgramIdentityCacheEntry) {
        self.key = key
        self.entry = entry
    }
}

public struct UrgramIdentityCache: Codable, Equatable {
    /// Keyed by the owner's plain user id as a string.
    /// PERSISTED AS AN ARRAY of UrgramIdentityCacheEntryRecord, never as a
    /// dictionary: Postbox's Adapted keyed decoding container implements
    /// allKeys as preconditionFailure(), so Dictionary.init(from:) traps
    /// on read-back (same proven defect as UrgramSettings'
    /// autoReplyLastSentAt — crash log Telegram-2026-11-15-110855.ips).
    /// The in-memory type stays a dictionary; only the persisted form is
    /// an array.
    public var entries: [String: UrgramIdentityCacheEntry]

    public init(entries: [String: UrgramIdentityCacheEntry]) {
        self.entries = entries
    }

    public static var empty: UrgramIdentityCache {
        return UrgramIdentityCache(entries: [:])
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        let records = try container.decodeIfPresent([UrgramIdentityCacheEntryRecord].self, forKey: "entries") ?? []
        self.entries = Dictionary(uniqueKeysWithValues: records.map { ($0.key, $0.entry) })
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(self.entries.map { UrgramIdentityCacheEntryRecord(key: $0.key, entry: $0.value) }.sorted(by: { $0.key < $1.key }), forKey: "entries")
    }
}

public func updateUrgramIdentityCacheInteractively(accountManager: AccountManager<TelegramAccountManagerTypes>, _ f: @escaping (UrgramIdentityCache) -> UrgramIdentityCache) -> Signal<Void, NoError> {
    return accountManager.transaction { transaction -> Void in
        transaction.updateSharedData(ApplicationSpecificSharedDataKeys.urgramIdentityCache, { entry in
            let current: UrgramIdentityCache
            if let entry = entry?.get(UrgramIdentityCache.self) {
                current = entry
            } else {
                current = UrgramIdentityCache.empty
            }
            return SharedPreferencesEntry(f(current))
        })
    }
}

/// In-memory mirror of the identity cache. Build 29: attached and seeded
/// LAZILY on first use (profile read path, identity editor publish/delete)
/// instead of at SharedAccountContext launch — the launch-time attach +
/// standing subscription restored in builds 24–26 is the prime suspect
/// for the build 26/27 login-completion crash, and build 28 (which
/// removed it) does not crash. `setEntry` persists through shared data on
/// its own, so no standing subscription is needed.
public final class UrgramIdentityCacheStore {
    public static let shared = UrgramIdentityCacheStore()

    private let value = Atomic<UrgramIdentityCache>(value: UrgramIdentityCache.empty)
    private var accountManager: AccountManager<TelegramAccountManagerTypes>?
    private var updateDisposable: Disposable?
    private var didSeed = false

    public var current: UrgramIdentityCache {
        return self.value.with { $0 }
    }

    public func entry(for userId: Int64) -> UrgramIdentityCacheEntry? {
        return self.current.entries["\(userId)"]
    }

    private init() {
    }

    public func attach(accountManager: AccountManager<TelegramAccountManagerTypes>) {
        self.accountManager = accountManager
    }

    // URGRAM (build 29): attach (idempotent) and seed the in-memory cache
    // from shared data exactly once per process. Callers chain their
    // cache-first work after this signal so the first lookup of a cold
    // process sees the persisted cache, and later `setEntry` writes have
    // an account manager to persist through.
    public func attachAndSeedOnce(accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<Void, NoError> {
        self.attach(accountManager: accountManager)
        if self.didSeed {
            return .single(Void())
        }
        self.didSeed = true
        return accountManager.sharedData(keys: [ApplicationSpecificSharedDataKeys.urgramIdentityCache])
        |> take(1)
        |> map { sharedData -> Void in
            if let cache = sharedData.entries[ApplicationSpecificSharedDataKeys.urgramIdentityCache]?.get(UrgramIdentityCache.self) {
                self.applyExternal(cache)
            }
            return Void()
        }
    }

    public func applyExternal(_ cache: UrgramIdentityCache) {
        let _ = self.value.swap(cache)
    }

    public func setEntry(_ entry: UrgramIdentityCacheEntry?, for userId: Int64) {
        var updated = self.current
        if let entry = entry {
            updated.entries["\(userId)"] = entry
        } else {
            updated.entries.removeValue(forKey: "\(userId)")
        }
        self.applyExternal(updated)
        if let accountManager = self.accountManager {
            self.updateDisposable?.dispose()
            self.updateDisposable = updateUrgramIdentityCacheInteractively(accountManager: accountManager, { _ in
                return updated
            }).start()
        }
    }
}

/// URGRAM (build 41): the observable state of one identity operation
/// kind ("publish" / "delete"). The settings page renders its status
/// line from this STATE — never from a one-shot result event. Build
/// 40's page subscribed to the operation's Multicast result; a page
/// that attached after the result had already been emitted to the
/// keeper never saw it (Multicasts don't replay), and sat on
/// «جارٍ العمل» (Working…) forever. A stored state cannot be missed:
/// whoever opens the page reads the current value, and every later
/// transition is pushed to live subscribers.
public enum UrgramIdentityOperationState: Equatable {
    case idle
    case working
    case succeeded
    case failed(String)
}

/// URGRAM (build 40): process-lifetime owner of the in-flight identity
/// operations (publish / delete). Until build 39 the operation's
/// disposable belonged to the settings page's editor state, so leaving
/// the page mid-publish cancelled the chain wherever it happened to be —
/// the cache write and the registry leave sit at the END of that chain,
/// which is how a published banner could fail to appear AND the registry
/// group could stay visible in the chat list at the same time. The
/// publish side (SettingsUI) now registers a keeper subscription here
/// when an operation starts; the keeper — not the page — owns the
/// operation until it completes, and the entry removes itself on
/// completion. The page's own subscription is UI-only: it may die with
/// the page without cancelling anything.
/// URGRAM (build 41): the class also owns the per-kind operation STATE
/// (see UrgramIdentityOperationState above). The keeper writes the
/// state: .working when the operation starts, then exactly one terminal
/// state (.succeeded / .failed) when the chain lands — whether or not
/// any page is open. Starting a new operation overwrites the state.
public final class UrgramIdentityOperations {
    public static let shared = UrgramIdentityOperations()

    private var disposables: [String: Disposable] = [:]
    private var statePromises: [String: ValuePromise<UrgramIdentityOperationState>] = [:]
    private var states: [String: UrgramIdentityOperationState] = [:]
    private let lock = NSLock()

    private init() {
    }

    public func isInFlight(_ key: String) -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.disposables[key] != nil
    }

    /// Takes ownership of `disposable` under `key`, disposing any
    /// previous (already-finished or abandoned) entry under the same
    /// key.
    public func own(_ disposable: Disposable, key: String) {
        self.lock.lock()
        let previous = self.disposables[key]
        self.disposables[key] = disposable
        self.lock.unlock()
        previous?.dispose()
    }

    /// Removes the entry under `key` (disposing it). Called by the
    /// keeper itself when its operation completes.
    public func release(key: String) {
        self.lock.lock()
        let disposable = self.disposables.removeValue(forKey: key)
        self.lock.unlock()
        disposable?.dispose()
    }

    private func statePromise(for key: String) -> ValuePromise<UrgramIdentityOperationState> {
        self.lock.lock()
        defer { self.lock.unlock() }
        if let promise = self.statePromises[key] {
            return promise
        }
        let promise = ValuePromise<UrgramIdentityOperationState>(.idle, ignoreRepeated: false)
        self.statePromises[key] = promise
        return promise
    }

    /// The operation kind's current state, as a signal: a new
    /// subscriber immediately receives the CURRENT state (ValuePromise
    /// replay), then every later transition.
    public func stateSignal(for key: String) -> Signal<UrgramIdentityOperationState, NoError> {
        return self.statePromise(for: key).get()
    }

    /// The operation kind's current state, read synchronously.
    public func currentState(for key: String) -> UrgramIdentityOperationState {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.states[key] ?? .idle
    }

    /// Records a state transition for the operation kind. Called by the
    /// keeper that owns the operation (and by the starter, for
    /// .working) — never by a page.
    public func setState(_ state: UrgramIdentityOperationState, for key: String) {
        self.lock.lock()
        self.states[key] = state
        self.lock.unlock()
        self.statePromise(for: key).set(state)
    }
}
