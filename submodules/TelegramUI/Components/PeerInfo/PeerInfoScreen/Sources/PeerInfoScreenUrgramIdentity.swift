import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramUIPreferences
import AccountContext
import Postbox
import PhotoResources

// URGRAM: profile identity registry — the read side.
//
// When a user profile opens, the registry supergroup (@majqkq) is
// searched in the background for that user's identity record. A record
// counts only when the message author IS the profile owner and the first
// line is exactly `URG1|<ownerUserId>` (anti-forgery — see
// UrgramIdentityRegistry in TelegramUIPreferences); the newest valid
// record wins. Results are cached per user id for 24 hours
// (UrgramIdentityCacheStore). No record → the presentation is nil and
// the profile renders exactly as stock.
//
// Funnels: resolve via TelegramEnginePeers.resolvePeerByName; records
// via TelegramEngineMessages.searchMessages (remote per-peer search —
// the same call the Urgram chat export pages through); a cached banner
// is re-materialized via TelegramEngineMessages.downloadMessage
// (channels.getMessages by id under the hood).
// URGRAM (build 47): the search runs as a MEMBER — supergroup search
// returns nothing usable to a non-member (proven on device, build
// 50) — so a network read joins first and leaves again in the
// background (urgramRegistryReadMessages).

struct UrgramIdentityPresentation {
    var card: UrgramIdentityCard
    // URGRAM (build 45): the banner is carried as the raw banner PHOTO
    // (a UIImage signal), never as a TransformImage generator — see
    // urgramBannerPhotoSignal / urgramRenderBannerBitmap below. The
    // header node renders the final bitmap itself, so every pixel of
    // the banner (aspect-fill crop, baked bottom fade) is computed by
    // our own code.
    var bannerPhotoSignal: Signal<UIImage?, NoError>?
    var bannerKey: String?
}

// URGRAM (build 32): kill switch for the profile identity presentation.
// Build 31 crashes on entering Settings (= this screen for the own
// account) whenever a published registry record exists; with no record,
// the same screens never crashed (all of build 28). This presentation
// path — this signal, the header banner branch and the profile info
// items fed by it — is the only record-dependent code on the screen, so
// it was switched off wholesale in build 32. Build 35 then proved the
// launch poison was the persisted settings blob (fresh key = app opens),
// so build 36 re-enables the presentation on the clean store to test
// this family on its own merits, now carrying the TikTok-style bottom
// fade and the automatic status-bar inversion.
func urgramIdentityPresentationEnabled() -> Bool {
    return true
}

// URGRAM: iPhone-style automatic status-bar inversion for the banner
// (user's pick over a top scrim, 2026-11-15). Samples the banner
// photo's top strip — the part that sits under the status bar — and
// emits .Black (dark content) over a bright banner top or .White over
// a dark one; emits nil while the photo has not loaded yet.
// URGRAM (build 45): fed by the raw banner photo (UIImage) — the same
// top-quarter luminance test as before, applied to the photo itself
// instead of a 16×16 TransformImage render of it.
func urgramBannerStatusBarStyleSignal(bannerPhotoSignal: Signal<UIImage?, NoError>) -> Signal<StatusBarStyle?, NoError> {
    return bannerPhotoSignal
    |> map { photo -> StatusBarStyle? in
        guard let cgImage = photo?.cgImage, let isBright = urgramImageTopIsBright(cgImage) else {
            return nil
        }
        return isBright ? .Black : .White
    }
    |> distinctUntilChanged
}

private func urgramImageTopIsBright(_ image: CGImage) -> Bool? {
    let cropHeight = max(1, image.height / 4)
    guard let topStrip = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: cropHeight)) else {
        return nil
    }
    let width = 12
    let height = 12
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo) else {
        return nil
    }
    context.draw(topStrip, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
    var luminanceSum = 0.0
    var sampleCount = 0
    for index in stride(from: 0, to: pixels.count, by: 4) {
        luminanceSum += 0.299 * Double(pixels[index]) + 0.587 * Double(pixels[index + 1]) + 0.114 * Double(pixels[index + 2])
        sampleCount += 1
    }
    guard sampleCount > 0 else {
        return nil
    }
    return (luminanceSum / Double(sampleCount)) / 255.0 > 0.62
}

private func urgramResolveRegistryPeerId(context: AccountContext) -> Signal<PeerId?, NoError> {
    return context.engine.peers.resolvePeerByName(name: UrgramIdentityRegistry.username, referrer: nil)
    |> mapToSignal { result -> Signal<PeerId?, NoError> in
        switch result {
        case .progress:
            return .never()
        case let .result(peer):
            return .single(peer?.id)
        }
    }
    |> take(1)
    // URGRAM (build 43): bounded, same as the publish side — the
    // .progress branch can pend forever on a stuck connection.
    |> timeout(15.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
}

// URGRAM (build 47, A): registry reads run JOIN → SEARCH → LEAVE.
// Proven on device (build 50): once build 46's verified leave made
// the account a true NON-member of the registry supergroup, the bare
// messages.search returned nothing usable — neither the banner nor
// the bio rendered, and the editor fell back to «إضافة بنر» — while
// the records provably exist in the group, and the same search DID
// return them in builds 37–49, when the flaky leave had kept the
// account a member. So a read that needs the network now joins
// first, searches as a member, and leaves again in the background;
// an account that is already a member is searched as-is and its
// membership is left undisturbed. The funnels mirror the publish
// side's (SettingsUI's UrgramIdentityController), duplicated per
// module as this file's resolve helper already is. The presentation
// waits only for resolve + join + search (15s + 15s + 20s bounds —
// ≈50s worst case, ~2s typical); the leave is NOT on the
// presentation path: it runs to completion at file scope after the
// search lands, so the dialog never stays in the user's chat list.
private func urgramRegistryIsMember(context: AccountContext, registryPeerId: PeerId) -> Signal<Bool, NoError> {
    return context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: registryPeerId))
    |> map { peer -> Bool in
        if case let .channel(channel) = peer {
            return channel.participationStatus == .member
        }
        return false
    }
}

private func urgramJoinRegistryForRead(context: AccountContext, registryPeerId: PeerId) -> Signal<Bool, NoError> {
    return context.engine.peers.joinChannel(peerId: registryPeerId, hash: nil)
    |> map { _ -> Bool in
        return true
    }
    |> `catch` { _ -> Signal<Bool, NoError> in
        // Joining a supergroup the account already belongs to can
        // surface as an error; fall back to the stored participation
        // status (same fallback as the publish side's join).
        return urgramRegistryIsMember(context: context, registryPeerId: registryPeerId)
    }
    |> timeout(15.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(false))
}

// Polls membership every 1.5s until the account is out (true) or the
// attempts run out (false).
private func urgramWaitForRegistryLeave(context: AccountContext, registryPeerId: PeerId, attemptsLeft: Int) -> Signal<Bool, NoError> {
    return urgramRegistryIsMember(context: context, registryPeerId: registryPeerId)
    |> mapToSignal { isMember -> Signal<Bool, NoError> in
        if !isMember {
            return .single(true)
        }
        if attemptsLeft <= 0 {
            return .single(false)
        }
        return .single(false)
        |> delay(1.5, queue: Queue.concurrentDefaultQueue())
        |> mapToSignal { _ -> Signal<Bool, NoError> in
            return urgramWaitForRegistryLeave(context: context, registryPeerId: registryPeerId, attemptsLeft: attemptsLeft - 1)
        }
    }
}

private func urgramLeaveRegistryAfterReadCycle(context: AccountContext, registryPeerId: PeerId, cyclesLeft: Int) -> Signal<Void, NoError> {
    return context.engine.peers.removePeerChat(peerId: registryPeerId, reportChatSpam: false)
    |> timeout(10.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(Void()))
    |> mapToSignal { _ -> Signal<Bool, NoError> in
        return urgramWaitForRegistryLeave(context: context, registryPeerId: registryPeerId, attemptsLeft: 5)
    }
    |> mapToSignal { left -> Signal<Void, NoError> in
        if left || cyclesLeft <= 1 {
            return .single(Void())
        }
        return urgramLeaveRegistryAfterReadCycle(context: context, registryPeerId: registryPeerId, cyclesLeft: cyclesLeft - 1)
    }
}

private let urgramRegistryReadLeaveDisposable = MetaDisposable()

private func urgramStartRegistryLeaveAfterRead(context: AccountContext, registryPeerId: PeerId) {
    // Verified remove + poll cycles (up to 3, like the publish side),
    // but WITHOUT the publish side's delayed re-removal — that is
    // publish-specific. removePeerChat itself takes the dialog out
    // of the chat list; the cycles make the server-side membership
    // verifiably end so the dialogs sync cannot bring it back.
    urgramRegistryReadLeaveDisposable.set(urgramLeaveRegistryAfterReadCycle(context: context, registryPeerId: registryPeerId, cyclesLeft: 3).start())
}

/// The registry search, readable from OUTSIDE membership (build 47):
/// already a member → search directly; not a member → join, search,
/// and leave in the background once the results are in.
private func urgramRegistryReadMessages(context: AccountContext, registryPeerId: PeerId, ownerUserId: Int64) -> Signal<[Message], NoError> {
    let search: Signal<[Message], NoError> = context.engine.messages.searchMessages(location: .peer(peerId: registryPeerId, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil), query: "\(ownerUserId)", state: nil, limit: 100)
    |> map { searchResult, _ -> [Message] in
        return searchResult.messages
    }
    // URGRAM (build 47): bounded — the bare search was the read's one
    // unbounded segment.
    |> timeout(20.0, queue: Queue.concurrentDefaultQueue(), alternate: .single([]))
    return urgramRegistryIsMember(context: context, registryPeerId: registryPeerId)
    |> mapToSignal { isMember -> Signal<[Message], NoError> in
        if isMember {
            return search
        }
        return urgramJoinRegistryForRead(context: context, registryPeerId: registryPeerId)
        |> mapToSignal { joined -> Signal<[Message], NoError> in
            if !joined {
                return search
            }
            return search
            |> map { messages -> [Message] in
                urgramStartRegistryLeaveAfterRead(context: context, registryPeerId: registryPeerId)
                return messages
            }
        }
    }
}

// URGRAM (build 45): the banner render path is REPLACED, not patched
// again. Builds 37–48 all drew the banner through mediaGridMessagePhoto
// + TransformImageNode; the fit/fill decision lives inside that
// generator's representation selection and draw math, and on device
// every surface kept coming out fit-strip + fill (editor: image strip
// over flat gray inside a provably full-size 148pt frame; profile:
// strips at the top corners over a hard-edged dark band, the gradient
// mask fading a mostly-empty node) — through three rounds of wrappers
// (build 43 editor, build 44 profile) that re-drew the generator's
// output aspect-fill. The generator's own output was the strip, so
// re-drawing it could never fix the frame. Now the banner photo is
// fetched as raw bytes through the engine's resources API (which
// wraps the postbox mediaBox — TelegramEngineResources.data +
// fetchedResource in parallel, decode the file when the resource
// data completes; direct .postbox access is what PostboxImportCheck
// forbids in new code), and the final bitmap — aspect-fill
// centre-crop, and for the profile the settled bottom fade baked into
// the alpha — is rendered by urgramRenderBannerBitmap below. If the
// fetch fails the photo signal simply stays nil and no banner renders,
// exactly like the old nil-generator behaviour.

// One fetch per banner per process: promises are cached by
// "<messageId>:<imageId>" (the same key the presentation carries).
private let urgramBannerPhotoCacheLock = NSLock()
private var urgramBannerPhotoCache: [String: ValuePromise<UIImage?>] = [:]
private var urgramBannerPhotoInFlight: [String: Disposable] = [:]
// URGRAM (build 46): keys whose last fetch FAILED — the resource
// never completed within the bound, the data signal completed
// without a complete emission, or the downloaded file did not
// decode. Build 45 had no failure bookkeeping at all: the cached
// promise (initial nil, ignoreRepeated) was returned on every
// later call and the fetch was never re-attempted, so ONE
// transient failure froze the banner off the profile for the
// whole process. A failed key is retried when a caller passes
// forceRetry (the registry-search presentation does — see
// urgramIdentityPresentationSignalSeeded): the new fetch writes
// into the SAME promise, so a subscriber already holding it (the
// open profile's header) receives the image when it lands,
// without reopening the profile.
private var urgramBannerPhotoFailedKeys: Set<String> = []

func urgramBannerPhotoSignal(engine: TelegramEngine, messageId: MessageId, image: TelegramMediaImage, forceRetry: Bool = false) -> Signal<UIImage?, NoError> {
    guard let representation = largestRepresentationForPhoto(image) else {
        return .single(nil)
    }
    let key = "\(messageId.id):\(image.imageId.id)"
    urgramBannerPhotoCacheLock.lock()
    let promise: ValuePromise<UIImage?>
    var shouldFetch = false
    if let existing = urgramBannerPhotoCache[key] {
        promise = existing
        if forceRetry && urgramBannerPhotoInFlight[key] == nil && urgramBannerPhotoFailedKeys.contains(key) {
            urgramBannerPhotoFailedKeys.remove(key)
            shouldFetch = true
        }
    } else {
        if urgramBannerPhotoCache.count > 24 {
            // Profiles are browsed one at a time; a stale banner photo is
            // a few MB decoded. Dropping the whole cache past a small cap
            // keeps the process footprint flat (in-flight fetches hold
            // their own promise and still deliver to their subscribers).
            urgramBannerPhotoCache.removeAll()
        }
        let created = ValuePromise<UIImage?>(nil, ignoreRepeated: true)
        urgramBannerPhotoCache[key] = created
        promise = created
        shouldFetch = true
    }
    urgramBannerPhotoCacheLock.unlock()

    if shouldFetch {
        urgramStartBannerPhotoFetch(engine: engine, key: key, resource: EngineMediaResource(representation.resource), promise: promise)
    }
    return promise.get()
}

private func urgramStartBannerPhotoFetch(engine: TelegramEngine, key: String, resource: EngineMediaResource, promise: ValuePromise<UIImage?>) {
    let fetch = Signal<UIImage?, NoError> { subscriber in
        let dataDisposable = engine.resources.data(resource: resource).start(next: { data in
            if data.isComplete {
                subscriber.putNext(UIImage(contentsOfFile: data.path))
                subscriber.putCompletion()
            }
        })
        let fetchDisposable = engine.resources.fetchedResource(resource: resource).start()
        return ActionDisposable {
            dataDisposable.dispose()
            fetchDisposable.dispose()
        }
    }
    // The in-flight holder is registered BEFORE the fetch starts, so
    // a fetch that completes synchronously cannot leave a dead
    // disposable recorded as in-flight.
    let holder = MetaDisposable()
    urgramBannerPhotoCacheLock.lock()
    urgramBannerPhotoInFlight[key] = holder
    urgramBannerPhotoCacheLock.unlock()
    holder.set((fetch
    // URGRAM (build 46): bounded — build 45 waited indefinitely, so
    // a resource that never completed wedged the promise at nil
    // with no signal to anyone. On timeout the fetch resolves as a
    // failure (nil) and is recorded as such below.
    |> timeout(60.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
    |> take(1)).start(next: { image in
        urgramBannerPhotoCacheLock.lock()
        urgramBannerPhotoInFlight[key] = nil
        if image != nil {
            urgramBannerPhotoFailedKeys.remove(key)
        } else {
            urgramBannerPhotoFailedKeys.insert(key)
        }
        urgramBannerPhotoCacheLock.unlock()
        if let image = image {
            promise.set(image)
        }
    }))
}

// URGRAM (build 45): renders the FINAL banner bitmap for a target
// point size at target × screenScale pixels, entirely in our own
// code: aspect-fill centre-crop of the source photo; with applyFade,
// the settled TikTok-style bottom fade is baked into the bitmap's
// alpha (opaque from y = 0 to 0.35h, linear ramp to fully transparent
// at 0.62h) — there is no layer mask anymore, so nothing can collapse
// the ramp into a hard edge.
func urgramRenderBannerBitmap(image: UIImage, targetSize: CGSize, applyFade: Bool) -> UIImage? {
    guard targetSize.width >= 1.0, targetSize.height >= 1.0, image.size.width > 0.0, image.size.height > 0.0 else {
        return nil
    }
    let format = UIGraphicsImageRendererFormat()
    format.scale = UIScreen.main.scale
    format.opaque = false
    let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
    return renderer.image { context in
        let cgContext = context.cgContext
        let scale = max(targetSize.width / image.size.width, targetSize.height / image.size.height)
        let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: (targetSize.width - drawSize.width) / 2.0, y: (targetSize.height - drawSize.height) / 2.0, width: drawSize.width, height: drawSize.height))
        if applyFade {
            cgContext.saveGState()
            cgContext.setBlendMode(.destinationIn)
            let colors = [
                UIColor.white.withAlphaComponent(1.0).cgColor,
                UIColor.white.withAlphaComponent(1.0).cgColor,
                UIColor.white.withAlphaComponent(0.0).cgColor,
                UIColor.white.withAlphaComponent(0.0).cgColor
            ] as CFArray
            let locations: [CGFloat] = [0.0, 0.35, 0.62, 1.0]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
                cgContext.drawLinearGradient(gradient, start: CGPoint(x: 0.0, y: 0.0), end: CGPoint(x: 0.0, y: targetSize.height), options: [])
            }
            cgContext.restoreGState()
        }
    }
}

private func urgramPresentation(card: UrgramIdentityCard, message: Message?, context: AccountContext, forceBannerRetry: Bool = false) -> UrgramIdentityPresentation {
    var bannerPhotoSignal: Signal<UIImage?, NoError>?
    var bannerKey: String?
    if let message = message {
        for media in message.media {
            if let image = media as? TelegramMediaImage {
                // URGRAM (build 45): the raw-photo bitmap path (see
                // the note above) — no TransformImage generator is
                // involved anywhere in the banner anymore.
                // URGRAM (build 46): forceBannerRetry is set by the
                // registry-search path — a record found by search is
                // fresh evidence, so a photo fetch that failed
                // earlier in the process is re-attempted (into the
                // same cached promise).
                bannerPhotoSignal = urgramBannerPhotoSignal(engine: context.engine, messageId: message.id, image: image, forceRetry: forceBannerRetry)
                bannerKey = "\(message.id.id):\(image.imageId.id)"
                break
            }
        }
    }
    return UrgramIdentityPresentation(card: card, bannerPhotoSignal: bannerPhotoSignal, bannerKey: bannerKey)
}

/// Serves a cached entry. A cached banner is re-fetched by message id so
/// its image can render without a full registry search.
private func urgramPresentationFromCache(context: AccountContext, entry: UrgramIdentityCacheEntry, ownerUserId: Int64) -> Signal<UrgramIdentityPresentation?, NoError> {
    guard let card = entry.card else {
        return .single(nil)
    }
    guard let bannerMessageId = entry.bannerMessageId else {
        return .single(urgramPresentation(card: card, message: nil, context: context))
    }
    return urgramResolveRegistryPeerId(context: context)
    |> mapToSignal { registryPeerId -> Signal<UrgramIdentityPresentation?, NoError> in
        guard let registryPeerId = registryPeerId else {
            return .single(urgramPresentation(card: card, message: nil, context: context))
        }
        return context.engine.messages.downloadMessage(messageId: EngineMessage.Id(peerId: registryPeerId, namespace: Namespaces.Message.Cloud, id: bannerMessageId))
        // URGRAM (build 43): bounded — a stuck fetch must not hold the
        // profile's identity presentation open indefinitely.
        |> timeout(20.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
        |> map { engineMessage -> UrgramIdentityPresentation? in
            // URGRAM (build 47): validation accepts isOwnRecord, not
            // just parseRecord — with the split format the cached
            // banner message IS the header-only photo message, whose
            // caption carries no card; parseRecord alone would
            // declare it dead and clear the id on every open.
            guard let message = engineMessage?._asMessage(), let author = message.author, UrgramIdentityRegistry.isOwnRecord(text: message.text, authorUserId: author.id.id._internalGetInt64Value(), ownerUserId: ownerUserId) else {
                // The cached banner message no longer validates (edited,
                // deleted or replaced): show the card without a banner
                // AND clear the dead id from the cache entry (build 43).
                // Until now the entry kept pointing at the dead message
                // for its whole 24h life, so every profile open repeated
                // the doomed fetch and never fell through to the
                // registry search that could find the live record. With
                // the id cleared, the next open takes the build-38
                // self-heal path (fresh card, no banner → search).
                UrgramIdentityCacheStore.shared.setEntry(UrgramIdentityCacheEntry(card: entry.card, bannerMessageId: nil, fetchedAt: entry.fetchedAt), for: ownerUserId)
                return urgramPresentation(card: card, message: nil, context: context)
            }
            return urgramPresentation(card: card, message: message, context: context)
        }
    }
}

func urgramIdentityPresentationSignal(context: AccountContext, ownerPeerId: PeerId) -> Signal<UrgramIdentityPresentation?, NoError> {
    // URGRAM (build 29): the identity cache store is attached and seeded
    // lazily here, on first use — NOT at app launch (the launch-time
    // attach was the prime suspect for the build 26/27 login crash).
    return UrgramIdentityCacheStore.shared.attachAndSeedOnce(accountManager: context.sharedContext.accountManager)
    |> mapToSignal { _ -> Signal<UrgramIdentityPresentation?, NoError> in
        return urgramIdentityPresentationSignalSeeded(context: context, ownerPeerId: ownerPeerId)
    }
}

private func urgramIdentityPresentationSignalSeeded(context: AccountContext, ownerPeerId: PeerId) -> Signal<UrgramIdentityPresentation?, NoError> {
    let ownerUserId = ownerPeerId.id._internalGetInt64Value()
    let cachedEntry = UrgramIdentityCacheStore.shared.entry(for: ownerUserId)
    let now = Date().timeIntervalSince1970

    // URGRAM (build 38): a fresh cache entry WITH a card but WITHOUT a
    // banner does not short-circuit — it may be a publish-time nil cached
    // before the photo landed (build 37 hid the banner this way for the
    // whole 24h cache life). It falls through to the stale path below:
    // the cached card shows instantly, then the network search repairs
    // the banner and refreshes the cache entry.
    // URGRAM (build 46): the fresh-entry branch itself moved BELOW the
    // network construction — it now composes the cache presentation
    // with a repair fallthrough to that same network search (see
    // there), so it must be built after `network` exists.

    let fallback: Signal<UrgramIdentityPresentation?, NoError>
    let hasStaleCard: Bool
    if let entry = cachedEntry, entry.card != nil {
        fallback = urgramPresentationFromCache(context: context, entry: entry, ownerUserId: ownerUserId)
        hasStaleCard = true
    } else {
        fallback = .single(nil)
        hasStaleCard = false
    }

    let network = urgramResolveRegistryPeerId(context: context)
    |> mapToSignal { registryPeerId -> Signal<UrgramIdentityPresentation?, NoError> in
        guard let registryPeerId = registryPeerId else {
            // Resolution failed (e.g. offline): keep whatever the cache
            // had instead of clearing the profile.
            return fallback
        }
        // URGRAM (build 47, A): the search runs through
        // urgramRegistryReadMessages — join → search → leave — so it
        // works from outside membership (see the note there).
        return urgramRegistryReadMessages(context: context, registryPeerId: registryPeerId, ownerUserId: ownerUserId)
        |> mapToSignal { registryMessages -> Signal<UrgramIdentityPresentation?, NoError> in
            let candidates = registryMessages.filter { message in
                guard let author = message.author, author.id.namespace == Namespaces.Peer.CloudUser else {
                    return false
                }
                return author.id.id._internalGetInt64Value() == ownerUserId
            }.sorted(by: { lhs, rhs in
                if lhs.timestamp != rhs.timestamp {
                    return lhs.timestamp > rhs.timestamp
                }
                return lhs.id.id > rhs.id.id
            })
            // URGRAM (build 38): the card comes from the NEWEST valid
            // record, but the banner comes from the newest valid record
            // that actually carries a photo — build 37 took both from a
            // single record, so one text-only publish on top (e.g. a
            // bio-only update) made the banner vanish even though the
            // photo record was still in the registry.
            var newestCard: UrgramIdentityCard?
            var cardMessage: Message?
            var bannerMessage: Message?
            for message in candidates {
                guard let author = message.author else {
                    continue
                }
                let authorUserId = author.id.id._internalGetInt64Value()
                if newestCard == nil, let card = UrgramIdentityRegistry.parseRecord(text: message.text, authorUserId: authorUserId, ownerUserId: ownerUserId) {
                    newestCard = card
                    cardMessage = message
                }
                // URGRAM (build 47): the banner scan accepts any
                // photo-bearing OWN record — a parseable card record
                // (the old single-post format) or a header-only photo
                // record (the split format, whose caption is only the
                // URG1 line and which parseRecord rightly rejects as
                // a card source). Until now the loop skipped every
                // message that did not parse, so a split banner could
                // never be found.
                if bannerMessage == nil, message.media.contains(where: { $0 is TelegramMediaImage }), UrgramIdentityRegistry.isOwnRecord(text: message.text, authorUserId: authorUserId, ownerUserId: ownerUserId) {
                    bannerMessage = message
                }
                if newestCard != nil && bannerMessage != nil {
                    break
                }
            }
            if let card = newestCard {
                // URGRAM (build 39): cache-write guard. A search that
                // lags behind a just-published record can return only
                // older records; writing that result would overwrite the
                // fresher publish-time cache entry and freeze the stale
                // banner for the whole 24h cache life. If the cached
                // entry is fresh and its banner message is NOT among
                // these search results, the cache is ahead of the search
                // index — keep the cached entry (this view still renders
                // what the search found; the next open serves the cache).
                var keepCachedEntry = false
                if let existing = cachedEntry, existing.isFresh(now: now), let cachedBannerId = existing.bannerMessageId, !candidates.contains(where: { $0.id.id == cachedBannerId }) {
                    keepCachedEntry = true
                }
                if !keepCachedEntry {
                    UrgramIdentityCacheStore.shared.setEntry(UrgramIdentityCacheEntry(card: card, bannerMessageId: bannerMessage?.id.id, fetchedAt: Date().timeIntervalSince1970), for: ownerUserId)
                }
                return .single(urgramPresentation(card: card, message: bannerMessage ?? cardMessage, context: context, forceBannerRetry: true))
            }
            // URGRAM (build 47, C): the build-39 guard below suppressed
            // only the negative CACHE WRITE — this branch still RETURNED
            // nil, and the composed signal (fallback |> then(network))
            // applies every emission to the screen, so an empty search
            // ERASED the cached card the fallback leg had just put on
            // screen: the merged bio (and the links) vanished from the
            // profile. It stayed hidden while the account remained a
            // registry member (builds ≤49 — the flaky leave meant the
            // search succeeded and this branch never ran); build 46's
            // verified leave made the account a true non-member, the
            // search came back empty, and the bio disappeared in
            // build 50. Now: when ANY cached card exists (fresh or
            // stale), an empty search emits NOTHING — the presentation
            // already on screen stands — and the cache is untouched.
            if cachedEntry?.card != nil {
                return .never()
            }
            UrgramIdentityCacheStore.shared.setEntry(UrgramIdentityCacheEntry(card: nil, bannerMessageId: nil, fetchedAt: Date().timeIntervalSince1970), for: ownerUserId)
            return .single(nil)
        }
    }

    // URGRAM (build 46): the fresh-entry branch. Until now it
    // returned the cache presentation ALONE: when the cached banner
    // message still validated but its photo fetch failed, the
    // profile stayed bannerless for the entry's whole 24h fresh
    // life — the registry search below was never reached (and the
    // photo promise itself never retried — the other half of this
    // fix, in urgramBannerPhotoSignal). Now the cache presentation
    // is emitted immediately, and a repair watches its banner
    // photo: if no image has arrived within the photo fetch's own
    // bound (60s) plus margin, the registry search runs as a second
    // emission — the screen applies every emission — and its
    // presentation re-attempts the photo fetch (forceRetry) into
    // the same promise the header already holds, so the banner
    // appears when the image lands, without reopening the profile.
    if let entry = cachedEntry, entry.isFresh(now: now), !(entry.card != nil && entry.bannerMessageId == nil) {
        let cacheSignal = urgramPresentationFromCache(context: context, entry: entry, ownerUserId: ownerUserId)
        return cacheSignal
        |> take(1)
        |> mapToSignal { presentation -> Signal<UrgramIdentityPresentation?, NoError> in
            guard let photoSignal = presentation?.bannerPhotoSignal else {
                return .single(presentation)
            }
            let repair = (photoSignal
            |> filter { $0 != nil }
            |> take(1)
            |> timeout(65.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil)))
            |> mapToSignal { image -> Signal<UrgramIdentityPresentation?, NoError> in
                if image != nil {
                    return .never()
                }
                return network
            }
            return .single(presentation) |> then(repair)
        }
    }

    if hasStaleCard {
        return fallback |> then(network)
    }
    return network
}
