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
}

private func urgramPresentation(card: UrgramIdentityCard, message: Message?, context: AccountContext) -> UrgramIdentityPresentation {
    var bannerImageSignal: Signal<(TransformImageArguments) -> DrawingContext?, NoError>?
    var bannerKey: String?
    if let message = message {
        for media in message.media {
            if let image = media as? TelegramMediaImage {
                bannerImageSignal = mediaGridMessagePhoto(account: context.account, userLocation: .peer(message.id.peerId), photoReference: .message(message: MessageReference(message), media: image), fullRepresentationSize: CGSize(width: 1280.0, height: 1280.0))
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
        |> map { engineMessage -> UrgramIdentityPresentation? in
            guard let message = engineMessage?._asMessage(), let author = message.author, UrgramIdentityRegistry.parseRecord(text: message.text, authorUserId: author.id.id._internalGetInt64Value(), ownerUserId: ownerUserId) != nil else {
                // The cached banner message no longer validates (edited
                // or replaced): show the card without a banner.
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

    if let entry = cachedEntry, entry.isFresh(now: now) {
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
            for message in candidates {
                guard let author = message.author else {
                    continue
                }
                if let card = UrgramIdentityRegistry.parseRecord(text: message.text, authorUserId: author.id.id._internalGetInt64Value(), ownerUserId: ownerUserId) {
                    let hasBanner = message.media.contains(where: { $0 is TelegramMediaImage })
                    UrgramIdentityCacheStore.shared.setEntry(UrgramIdentityCacheEntry(card: card, bannerMessageId: hasBanner ? message.id.id : nil, fetchedAt: Date().timeIntervalSince1970), for: ownerUserId)
                    return urgramPresentation(card: card, message: message, context: context)
                }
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
