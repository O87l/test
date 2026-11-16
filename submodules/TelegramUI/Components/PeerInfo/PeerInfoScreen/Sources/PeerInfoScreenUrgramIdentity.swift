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

struct UrgramIdentityPresentation {
    var card: UrgramIdentityCard
    var bannerImageSignal: Signal<(TransformImageArguments) -> DrawingContext?, NoError>?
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
// image's top strip — the part that sits under the status bar — and
// emits .Black (dark content) over a bright banner top or .White over
// a dark one; emits nil while the image has not loaded yet.
func urgramBannerStatusBarStyleSignal(bannerImageSignal: Signal<(TransformImageArguments) -> DrawingContext?, NoError>) -> Signal<StatusBarStyle?, NoError> {
    return bannerImageSignal
    |> map { transform -> StatusBarStyle? in
        let sampleSize = CGSize(width: 16.0, height: 16.0)
        let arguments = TransformImageArguments(corners: ImageCorners(), imageSize: sampleSize, boundingSize: sampleSize, intrinsicInsets: UIEdgeInsets(), emptyColor: nil)
        guard let context = transform(arguments), let image = context.generateImage()?.cgImage else {
            return nil
        }
        guard let isBright = urgramImageTopIsBright(image) else {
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

// URGRAM (build 44): aspect-fill wrapper for the profile banner —
// the same fix build 43 applied to the settings editor preview
// (urgramAspectFillBannerSignal there), which this read path never
// got. The raw mediaGridMessagePhoto renderer has no aspect-fill in
// its draw path: it renders the photo at the photo's natural size
// into the requested context and fits by its own fitted-size math,
// so fed the header's wide cover arguments (imageSize ==
// boundingSize == width × apparentBackgroundHeight in
// PeerInfoHeaderNode) a squarish banner photo came out as a thin
// fitted strip inside the wide frame, the rest of the node stayed
// transparent, and the stock cover gradient showed through the fade
// mask — the user's "squished strip with a dark smear band"
// (build-43 verdict on 47). Here the source generator is invoked
// with the photo's natural size and the result is drawn aspect-FILL,
// centre-cropped, into whatever rect the header asks for.
private func urgramProfileAspectFillBannerSignal(source: Signal<(TransformImageArguments) -> DrawingContext?, NoError>, photoSize: CGSize) -> Signal<(TransformImageArguments) -> DrawingContext?, NoError> {
    return source
    |> map { generator -> (TransformImageArguments) -> DrawingContext? in
        return { arguments in
            guard photoSize.width > 0.0, photoSize.height > 0.0 else {
                return nil
            }
            let naturalArguments = TransformImageArguments(corners: ImageCorners(radius: 0.0), imageSize: photoSize, boundingSize: photoSize, intrinsicInsets: UIEdgeInsets(), emptyColor: nil)
            guard let sourceContext = generator(naturalArguments), let cgImage = sourceContext.generateImage()?.cgImage, let context = DrawingContext(size: arguments.drawingSize, clear: true) else {
                return nil
            }
            context.withFlippedContext { c in
                let targetSize = arguments.drawingRect.size
                let scale = max(targetSize.width / photoSize.width, targetSize.height / photoSize.height)
                let width = photoSize.width * scale
                let height = photoSize.height * scale
                c.draw(cgImage, in: CGRect(x: (targetSize.width - width) / 2.0, y: (targetSize.height - height) / 2.0, width: width, height: height))
            }
            return context
        }
    }
}

private func urgramPresentation(card: UrgramIdentityCard, message: Message?, context: AccountContext) -> UrgramIdentityPresentation {
    var bannerImageSignal: Signal<(TransformImageArguments) -> DrawingContext?, NoError>?
    var bannerKey: String?
    if let message = message {
        for media in message.media {
            if let image = media as? TelegramMediaImage {
                // URGRAM (build 44): wrapped aspect-fill (see above) —
                // the header node, its frame and the [0, 0.35, 0.62]
                // bottom-fade mask already match the stock cover
                // geometry; only the image draw was unfitted.
                let photoSize = largestRepresentationForPhoto(image)?.dimensions.cgSize ?? CGSize(width: 1280.0, height: 1280.0)
                bannerImageSignal = urgramProfileAspectFillBannerSignal(source: mediaGridMessagePhoto(account: context.account, userLocation: .peer(message.id.peerId), photoReference: .message(message: MessageReference(message), media: image), fullRepresentationSize: CGSize(width: 1280.0, height: 1280.0)), photoSize: photoSize)
                bannerKey = "\(message.id.id):\(image.imageId.id)"
                break
            }
        }
    }
    return UrgramIdentityPresentation(card: card, bannerImageSignal: bannerImageSignal, bannerKey: bannerKey)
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
            guard let message = engineMessage?._asMessage(), let author = message.author, UrgramIdentityRegistry.parseRecord(text: message.text, authorUserId: author.id.id._internalGetInt64Value(), ownerUserId: ownerUserId) != nil else {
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
    if let entry = cachedEntry, entry.isFresh(now: now), !(entry.card != nil && entry.bannerMessageId == nil) {
        return urgramPresentationFromCache(context: context, entry: entry, ownerUserId: ownerUserId)
    }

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
        return context.engine.messages.searchMessages(location: .peer(peerId: registryPeerId, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil), query: "\(ownerUserId)", state: nil, limit: 100)
        |> map { searchResult, _ -> UrgramIdentityPresentation? in
            let candidates = searchResult.messages.filter { message in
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
                guard let card = UrgramIdentityRegistry.parseRecord(text: message.text, authorUserId: author.id.id._internalGetInt64Value(), ownerUserId: ownerUserId) else {
                    continue
                }
                if newestCard == nil {
                    newestCard = card
                    cardMessage = message
                }
                if bannerMessage == nil, message.media.contains(where: { $0 is TelegramMediaImage }) {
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
                return urgramPresentation(card: card, message: bannerMessage ?? cardMessage, context: context)
            }
            // URGRAM (build 39): same guard for the negative write — a
            // lagging search that finds nothing must not erase a fresh
            // cached card.
            if let existing = cachedEntry, existing.isFresh(now: now), existing.card != nil {
                return nil
            }
            UrgramIdentityCacheStore.shared.setEntry(UrgramIdentityCacheEntry(card: nil, bannerMessageId: nil, fetchedAt: Date().timeIntervalSince1970), for: ownerUserId)
            return nil
        }
    }

    if hasStaleCard {
        return fallback |> then(network)
    }
    return network
}
