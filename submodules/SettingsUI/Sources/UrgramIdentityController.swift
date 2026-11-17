import Foundation
import UIKit
import PhotosUI
import Display
import AsyncDisplayKit
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import ItemListUI
import PresentationDataUtils
import AccountContext
import Postbox
import PhotoResources

// URGRAM: profile identity registry — the publish side.
//
// The editor («هويتي في أورغرام») writes the user's card draft (long bio +
// social links) into UrgramSettings; the banner image is held in memory
// until publishing. Publishing is fully background and invisible: resolve
// the registry supergroup (@majqkq), join it, post the record — since
// build 47, TWO messages when a banner is included (the photo with only
// the URG1 header line as caption + the card as a separate text message;
// a single text message when there is no banner) — verify the post, clean
// up older own records, then leave (posts persist after leaving).
// Deleting joins, deletes every valid own record for everyone, and
// leaves.
//
// Funnels used (all engine-level, all used elsewhere in the app):
// - resolve: TelegramEnginePeers.resolvePeerByName (TelegramEnginePeers.swift)
// - join: TelegramEnginePeers.joinChannel (TelegramEnginePeers.swift)
// - leave: TelegramEnginePeers.removePeerChat — the same call the stock
//   UI uses to leave a channel (PeerInfoScreen.swift); for a channel it
//   issues channels.leaveChannel (ManagedCloudChatRemoveMessagesOperations.swift)
// - search: TelegramEngineMessages.searchMessages (remote, per-peer)
// - send: enqueueMessages with a TelegramMediaImage built on a
//   LocalFileReferenceMediaResource — the LegacyMediaPickers photo-send
//   construction; keeping an existing banner re-sends it by reference
//   (.message media reference, the ShareController construction)
// - delete: TelegramEngineMessages.deleteMessagesInteractively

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
    // URGRAM (build 43): bounded. The .progress branch maps to .never()
    // and the underlying funnel is a single MTProto request with no
    // per-request deadline — queued on a stuck/reconnecting connection
    // it could pend forever, and every later publish segment chained
    // behind it (the build-40/42 «جارٍ العمل» wedge). On timeout the
    // caller sees a plain resolve failure.
    |> timeout(15.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
}

private func urgramJoinRegistry(context: AccountContext, registryPeerId: PeerId) -> Signal<Bool, NoError> {
    return context.engine.peers.joinChannel(peerId: registryPeerId, hash: nil)
    |> map { _ -> Bool in
        return true
    }
    |> `catch` { _ -> Signal<Bool, NoError> in
        // Joining a supergroup the account already belongs to can surface
        // as an error; fall back to the stored participation status.
        return context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: registryPeerId))
        |> map { peer -> Bool in
            if case let .channel(channel) = peer {
                return channel.participationStatus == .member
            }
            return false
        }
    }
    // URGRAM (build 43): bounded — joinChannel is a single MTProto
    // request with no deadline (see the resolve note above).
    |> timeout(15.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(false))
}

// URGRAM (build 44): is the account still a member of the registry,
// per the locally stored peer (the same source the join fallback
// reads)? channels.leaveChannel's response updates flip the stored
// participationStatus to .left once the server leave lands.
private func urgramRegistryIsMember(context: AccountContext, registryPeerId: PeerId) -> Signal<Bool, NoError> {
    return context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: registryPeerId))
    |> map { peer -> Bool in
        if case let .channel(channel) = peer {
            return channel.participationStatus == .member
        }
        return false
    }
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

// URGRAM (build 46): delayed registry re-removal, held at file
// scope (process lifetime, like the operation keepers below) so it
// outlives the settings page and the chain that scheduled it.
private let urgramRegistryReRemovalDisposable = MetaDisposable()

private func urgramScheduleRegistryReRemoval(context: AccountContext, registryPeerId: PeerId) {
    urgramRegistryReRemovalDisposable.set((Signal<Void, NoError>.single(Void())
    |> delay(20.0, queue: Queue.concurrentDefaultQueue())
    |> mapToSignal { _ -> Signal<Void, NoError> in
        return context.engine.peers.removePeerChat(peerId: registryPeerId, reportChatSpam: false)
        |> timeout(10.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(Void()))
    }).start())
}

// URGRAM (identity fix wave): FIX 4 — a SECOND delayed re-removal
// (+90s), scheduled only when the verified leave cycles ended
// WITHOUT a verified leave. Its own file-scope disposable, so it
// never displaces the +20s re-removal above.
private let urgramRegistrySecondReRemovalDisposable = MetaDisposable()

private func urgramScheduleRegistrySecondReRemoval(context: AccountContext, registryPeerId: PeerId) {
    urgramRegistrySecondReRemovalDisposable.set((Signal<Void, NoError>.single(Void())
    |> delay(90.0, queue: Queue.concurrentDefaultQueue())
    |> mapToSignal { _ -> Signal<Void, NoError> in
        return context.engine.peers.removePeerChat(peerId: registryPeerId, reportChatSpam: false)
        |> timeout(10.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(Void()))
    }).start())
}

private func urgramLeaveRegistryCycle(context: AccountContext, registryPeerId: PeerId, cyclesLeft: Int) -> Signal<Bool, NoError> {
    return context.engine.peers.removePeerChat(peerId: registryPeerId, reportChatSpam: false)
    |> timeout(10.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(Void()))
    |> mapToSignal { _ -> Signal<Bool, NoError> in
        return urgramWaitForRegistryLeave(context: context, registryPeerId: registryPeerId, attemptsLeft: 5)
    }
    |> mapToSignal { left -> Signal<Bool, NoError> in
        if left || cyclesLeft <= 1 {
            return .single(left)
        }
        return urgramLeaveRegistryCycle(context: context, registryPeerId: registryPeerId, cyclesLeft: cyclesLeft - 1)
    }
}

private func urgramLeaveRegistry(context: AccountContext, registryPeerId: PeerId, scheduleDelayedReRemoval: Bool = true) -> Signal<Void, NoError> {
    // URGRAM (build 46): why the group kept coming back, and what
    // actually fixes it. The stock UI's own "Delete and Leave" uses
    // the SAME engine call we use — removePeerChat (ChatListUI's
    // committed undo action in deleteChats; the peer-info
    // deletePeerChat for non-owners) — with ONE difference: it
    // passes deleteGloballyIfPossible: true, which for a channel
    // switches the managed operation from channels.leaveChannel to
    // channels.deleteChannel (ManagedCloudChatRemoveMessagesOperations'
    // removeChat). That flag is FORBIDDEN here: it would delete the
    // registry group for everyone and destroy every record in it.
    // The strongest SAFE operation is exactly a normal member's
    // leave — this call with the flag off — so the call was never
    // the problem; its RELIABILITY was. removePeerChat only QUEUES
    // the leave in a managed operation whose request errors are
    // swallowed whole (catch → .single(nil)) and whose operation-log
    // entry is consumed either way; when the request failed or the
    // operation was lost, the account stayed a member server-side
    // and the next dialogs sync (getDialogs returns joined groups)
    // re-included the dialog the local removal had hidden. (The
    // publisher being the group's CREATOR changes nothing in this
    // path: _internal_removePeerChat has no creator check for
    // channels — the creator check lives only in the UI's delete
    // confirmation.)
    // Build 44 verified the leave with one retry and it still came
    // back on device. Now: up to THREE full remove + verify cycles
    // (the stored participationStatus flipping to .left is the
    // ground truth the leave response updates), and — new — a
    // DELAYED standalone re-removal ~20s after the chain ends,
    // catching any late join-update or dialogs sync that re-includes
    // the group inside the race window; by then the server leave
    // has landed, and getDialogs does not return groups the account
    // is not a member of. The group's posts are never touched.
    // Worst case ≈ 3 × (10s remove bound + ~7.5s of polls) ≈ 52s.
    // (Build 46 ran this inside both chains' whole-operation
    // bounds; the identity fix wave's FIX 1 starts it at file
    // scope instead — see urgramStartOperationLeave below.)
    // URGRAM (build 47): the delayed re-removal is PUBLISH-specific
    // (it catches the publish's own late re-inclusions); registry
    // READS (urgramSearchValidRecordsForRead below) reuse the
    // verified cycles with scheduleDelayedReRemoval: false.
    return urgramLeaveRegistryCycle(context: context, registryPeerId: registryPeerId, cyclesLeft: 3)
    |> map { left -> Void in
        if scheduleDelayedReRemoval {
            urgramScheduleRegistryReRemoval(context: context, registryPeerId: registryPeerId)
            // URGRAM (identity fix wave): FIX 4 — the cycles ended
            // WITHOUT a verified leave (the stored participation
            // status never flipped to .left): schedule the second,
            // later standalone re-removal (+90s) behind the +20s
            // one, so a leave the server was slow to land still
            // gets a final retry after the race window has fully
            // closed.
            if !left {
                urgramScheduleRegistrySecondReRemoval(context: context, registryPeerId: registryPeerId)
            }
        }
        return Void()
    }
}

// URGRAM (identity fix wave): FIX 1 — the publish/delete LEAVE,
// started at file scope. The chained leave it replaces had two
// proven holes. (1) The join-failure branches returned BEFORE the
// leave wrapper existed (the publish chain's wrapper sat at the
// very end of the chain), so a join that had actually taken effect
// server-side — the join signal reports failure when its 15s bound
// fires even if the request landed — never got a leave at all,
// and the registry group stayed in the chat list. (2) The
// whole-operation timeout (240s publish / 120s delete) disposes
// the chain it caps, so a leave still queued behind a slow
// cleanup could be disposed mid-flight. Now BOTH operations
// funnel every post-join outcome through urgramStartOperationLeave,
// which starts the verified leave into a file-scope disposable
// (process lifetime — the read path's
// urgramRegistryReadLeaveDisposable pattern): the operation's
// result/status is produced WITHOUT waiting for the leave, and no
// operation disposable or timeout can kill it. Separate
// disposables for publish and delete, so one operation's leave
// never displaces the other's. When the join positively failed, a
// membership read decides whether a leave is needed at all (the
// join may have taken effect despite the failure); when it
// succeeded, the leave starts unconditionally. The delayed +20s
// re-removal scheduling inside urgramLeaveRegistry is untouched.
private let urgramPublishLeaveDisposable = MetaDisposable()
private let urgramDeleteLeaveDisposable = MetaDisposable()

// URGRAM (publish-termination fix wave): FIX B — the dedicated
// file-scope disposable holding a successful publish's
// cleanup → leave chain, started from the seeded publish's
// final map when the result lands (see
// urgramPublishIdentitySeeded). Process lifetime, like the
// leave disposables above: the chain outlives the operation
// that started it and cannot be disposed by the operation's
// whole-operation timeout.
private let urgramPublishCleanupLeaveDisposable = MetaDisposable()

private func urgramStartOperationLeave(context: AccountContext, registryPeerId: PeerId, joined: Bool, disposable: MetaDisposable) {
    if joined {
        disposable.set(urgramLeaveRegistry(context: context, registryPeerId: registryPeerId).start())
    } else {
        disposable.set((urgramRegistryIsMember(context: context, registryPeerId: registryPeerId)
        |> mapToSignal { isMember -> Signal<Void, NoError> in
            if isMember {
                return urgramLeaveRegistry(context: context, registryPeerId: registryPeerId)
            }
            return .single(Void())
        }).start())
    }
}

// URGRAM (identity fix wave, follow-up): the LEAVE WATCHDOG —
// the one hole FIX 1 left open. FIX 1 starts the verified leave
// from a final map inside the seeded signals, but the
// whole-operation timeout (240s publish / 120s delete) is
// applied OUTSIDE the seeded signal (in urgramPublishIdentity /
// urgramDeleteIdentity): when it fires it disposes the seeded
// chain, and if the body has not emitted yet that final map
// never runs — no leave ever starts, and on a slow connection
// the account stays a member with the group back in the chat
// list. The watchdog closes that path: it is ARMED at file
// scope the moment an operation's join outcome is known (see
// the arming calls in both seeded functions), and its delay
// signal starts at arming time, held by the file-scope
// disposable below — no operation disposable or timeout can
// dispose it. At +300s it re-reads membership; still a member
// → the full verified leave (urgramLeaveRegistry, delayed
// re-removals included) runs. No longer a member → it does
// nothing, which is also why a successful normal leave never
// disarms it: disarming would add a failure mode to guard
// against a check that is already a no-op. The 300s delay MUST
// stay above the publish whole-operation cap (240s): the
// watchdog exists for the case where that cap fired, so it may
// only wake after the capped operation is certainly over — do
// not shorten it below 240s. Arming is UNCONDITIONAL on any
// join attempt, joined or not: the conditional alternative — a
// membership read at arming time on the join-failure branch —
// can race a join that landed server-side before the local
// participation status caught up (the same staleness the join
// fallback in urgramJoinRegistry works around), and a missed
// arm would reopen the hole; the watchdog's +300s read sees
// the settled state instead, and a spurious arm costs exactly
// one membership read. One shared disposable: both operations
// target the same registry, and a later arm simply re-arms
// the same check.
private let urgramRegistryLeaveWatchdogDisposable = MetaDisposable()

private func urgramArmRegistryLeaveWatchdog(context: AccountContext, registryPeerId: PeerId) {
    urgramRegistryLeaveWatchdogDisposable.set((Signal<Void, NoError>.single(Void())
    |> delay(300.0, queue: Queue.concurrentDefaultQueue())
    |> mapToSignal { _ -> Signal<Void, NoError> in
        return urgramRegistryIsMember(context: context, registryPeerId: registryPeerId)
        |> mapToSignal { isMember -> Signal<Void, NoError> in
            if isMember {
                return urgramLeaveRegistry(context: context, registryPeerId: registryPeerId)
            }
            return .single(Void())
        }
    }).start())
}

// URGRAM (publish-termination fix wave): FIX C — the
// POST-POSTING leave watchdog. Armed inside the publish body at
// the moment the enqueue ids have been validated — the post has
// landed in the registry (see the arming call in
// urgramPublishIdentitySeeded). From that point the account is a
// member with fresh records in the group; the normal path leaves
// within seconds (FIX B's file-scope cleanup → leave chain,
// started when the result lands), but nothing downstream of the
// post — the verification fetch, the result delivery itself —
// may be able to strand that membership. At +120s this watchdog
// re-reads membership and, if the account is still a member,
// runs the full verified leave (urgramLeaveRegistry, delayed
// re-removals included), regardless of what the fetch chain
// concluded. The delay is ordered deliberately: 120s is
// comfortably above FIX B's cleanup bound (30s) plus the
// leave's start, so the normal path always wins the race and
// this fires only as a backstop — and it stays below the +300s
// join watchdog, which remains the last resort for the case
// where even this arm was never reached. One shared disposable
// across publishes: a later publish re-arms the same check
// against the same registry.
private let urgramPostPostingLeaveWatchdogDisposable = MetaDisposable()

private func urgramArmPostPostingLeaveWatchdog(context: AccountContext, registryPeerId: PeerId) {
    urgramPostPostingLeaveWatchdogDisposable.set((Signal<Void, NoError>.single(Void())
    |> delay(120.0, queue: Queue.concurrentDefaultQueue())
    |> mapToSignal { _ -> Signal<Void, NoError> in
        return urgramRegistryIsMember(context: context, registryPeerId: registryPeerId)
        |> mapToSignal { isMember -> Signal<Void, NoError> in
            if isMember {
                return urgramLeaveRegistry(context: context, registryPeerId: registryPeerId)
            }
            return .single(Void())
        }
    }).start())
}

// URGRAM (publish-termination fix wave): FIX A — the
// OPERATION-LEVEL termination guarantee. Every segment of the
// publish/delete chains is bounded and the whole-operation caps
// (240s publish / 120s delete) sit above their sums, so by
// construction the keeper in urgramPublishIdentityShared /
// urgramDeleteIdentityShared receives exactly one value and
// writes the terminal state in next. But that guarantee is only
// as strong as the delivery: if a chain's single value ever
// misses its keeper (a Multicast delivery edge, a subscription
// disposed at the wrong moment), isInFlight stays true for the
// process lifetime — the status sits on «جارٍ العمل» forever,
// and because starting an in-flight operation returns the same
// shared signal without creating a new keeper, every later tap
// is a silent no-op. This watchdog is the backstop that does
// not depend on the chain at all: it is armed in the SAME
// !isInFlight branch that creates the keeper, and wakes at file
// scope after a delay set ABOVE the operation's own cap (270s
// > the 240s publish cap; 150s > the 120s delete cap), so it
// can only fire when the chain's own guarantee already failed.
// If the operation is still in flight it writes the failed
// terminal state itself — the same state value the keeper
// writes for .failure(.post) (publish) / a failed delete — and
// releases the key, unwedging the operation for the next tap.
// One disposable per operation; re-arming replaces the
// previous arm, exactly like the leave watchdog above.
private let urgramPublishTerminationWatchdogDisposable = MetaDisposable()
private let urgramDeleteTerminationWatchdogDisposable = MetaDisposable()

private func urgramArmPublishTerminationWatchdog(context: AccountContext) {
    urgramPublishTerminationWatchdogDisposable.set((Signal<Void, NoError>.single(Void())
    |> delay(270.0, queue: Queue.concurrentDefaultQueue())
    |> map { _ -> Void in
        if UrgramIdentityOperations.shared.isInFlight("publish") {
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            UrgramIdentityOperations.shared.setState(.failed(urgramPublishFailureText(.post, isArabic: isArabic)), for: "publish")
            UrgramIdentityOperations.shared.release(key: "publish")
        }
        return Void()
    }).start())
}

private func urgramArmDeleteTerminationWatchdog(context: AccountContext) {
    urgramDeleteTerminationWatchdogDisposable.set((Signal<Void, NoError>.single(Void())
    |> delay(150.0, queue: Queue.concurrentDefaultQueue())
    |> map { _ -> Void in
        if UrgramIdentityOperations.shared.isInFlight("delete") {
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            UrgramIdentityOperations.shared.setState(.failed(urgramDeleteFailureText(isArabic: isArabic)), for: "delete")
            UrgramIdentityOperations.shared.release(key: "delete")
        }
        return Void()
    }).start())
}

/// All valid records in the registry authored by `ownerUserId` (author ==
/// owner and the URG1 marker + JSON parse — the anti-forgery filter),
/// newest first.
/// URGRAM (build 47): "valid" now means isOwnRecord — a parseable card
/// record OR a header-only banner photo record (the split format).
/// The reuse search must find split photo records to keep them, and
/// cleanup / delete must find them to remove them (a Delete Banner
/// that left the split photo record behind would keep the banner
/// alive forever — readers take it from the newest photo-bearing own
/// record).
private func urgramSearchValidRecords(context: AccountContext, registryPeerId: PeerId, ownerUserId: Int64) -> Signal<[Message], NoError> {
    return context.engine.messages.searchMessages(location: .peer(peerId: registryPeerId, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil), query: "\(ownerUserId)", state: nil, limit: 100)
    |> map { searchResult, _ -> [Message] in
        let messages = searchResult.messages.filter { message in
            guard let author = message.author, author.id.namespace == Namespaces.Peer.CloudUser else {
                return false
            }
            return UrgramIdentityRegistry.isOwnRecord(text: message.text, authorUserId: author.id.id._internalGetInt64Value(), ownerUserId: ownerUserId)
        }
        return messages.sorted(by: { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp > rhs.timestamp
            }
            return lhs.id.id > rhs.id.id
        })
    }
}

// URGRAM (build 47, A): a registry READ that works from OUTSIDE
// membership — join → search → leave. Proven on device (build 50):
// once the verified leave made the account a true non-member, the
// bare search in the editor's published-banner lookup returned
// nothing and the editor fell back to «إضافة بنر» even though the
// banner record exists in the group (the profile read side has the
// same fix — PeerInfoScreenUrgramIdentity.swift). Already a member →
// search directly, membership undisturbed. Not a member → join,
// search, and leave in the background once the results are in (the
// verified cycles, WITHOUT the publish-specific delayed re-removal);
// the lookup result is not held hostage to the leave. Bounds: join
// 15s (inside urgramJoinRegistry) + search 20s here; the caller's
// own bound covers the resolve in front of it.
private let urgramRegistryReadLeaveDisposable = MetaDisposable()

private func urgramSearchValidRecordsForRead(context: AccountContext, registryPeerId: PeerId, ownerUserId: Int64) -> Signal<[Message], NoError> {
    let search: Signal<[Message], NoError> = urgramSearchValidRecords(context: context, registryPeerId: registryPeerId, ownerUserId: ownerUserId)
    |> timeout(20.0, queue: Queue.concurrentDefaultQueue(), alternate: .single([]))
    return urgramRegistryIsMember(context: context, registryPeerId: registryPeerId)
    |> mapToSignal { isMember -> Signal<[Message], NoError> in
        if isMember {
            return search
        }
        return urgramJoinRegistry(context: context, registryPeerId: registryPeerId)
        |> mapToSignal { joined -> Signal<[Message], NoError> in
            if !joined {
                return search
            }
            return search
            |> map { records -> [Message] in
                urgramRegistryReadLeaveDisposable.set(urgramLeaveRegistry(context: context, registryPeerId: registryPeerId, scheduleDelayedReRemoval: false).start())
                return records
            }
        }
    }
}

// URGRAM (build 29): step-specific publish outcome, so the editor can say
// WHERE publishing failed instead of one generic "check your connection".
private enum UrgramPublishFailure {
    case resolve
    case join
    case post
}

private enum UrgramPublishResult {
    // URGRAM (build 39): success also carries the posted message id so
    // the publish flow can delete every older own record (exactly one
    // record per user may remain in the registry).
    // URGRAM (build 43): the first associated value is now
    // postedHasPhoto — whether the just-posted record VERIFIABLY
    // carries the banner photo (checked on the fetched message, or
    // known from the enqueue construction when the fetch lags). The
    // cleanup's photo-guard keys off it. It no longer carries a
    // bannerMessageId: the id enqueueMessages returns is a LOCAL
    // pending id (EnqueueMessage stores under Namespaces.Message.Local),
    // and builds 39–42 wrote it into the identity cache, where the
    // profile read reconstructs it as a CLOUD id — a poisoned entry
    // that hid the banner for the cache's whole 24h life.
    // URGRAM (build 47): the second value is now postedIds — ALL the
    // just-posted messages' ids (the split publish posts two), so
    // the cleanup excludes every one of them, not just one.
    case success(postedHasPhoto: Bool, postedIds: [MessageId])
    case failure(UrgramPublishFailure)
}

/// Fetches the just-posted registry message by its id — the publish
/// confirmation (build 29: this replaces the old confirm-by-search, whose
/// server-side search indexing lag and byte-for-byte caption comparison
/// reported "Publishing failed" even when the post had landed). Retries
/// briefly while the message and its media propagate locally.
private func urgramFetchPostedMessage(context: AccountContext, messageId: MessageId, attemptsLeft: Int) -> Signal<EngineMessage?, NoError> {
    return context.engine.data.get(TelegramEngine.EngineData.Item.Messages.Message(id: messageId))
    |> take(1)
    |> mapToSignal { message -> Signal<EngineMessage?, NoError> in
        if let message = message {
            return .single(message)
        }
        if attemptsLeft <= 0 {
            return .single(nil)
        }
        return Signal<EngineMessage?, NoError>.complete()
        |> delay(2.0, queue: Queue.concurrentDefaultQueue())
        |> then(urgramFetchPostedMessage(context: context, messageId: messageId, attemptsLeft: attemptsLeft - 1))
    }
}

/// URGRAM (build 38): like urgramFetchPostedMessage, but keeps polling
/// while the fetched message has no image yet — a just-posted photo
/// message can be readable before its media lands locally, and build 37
/// cached bannerMessageId = nil in exactly that window, which then hid
/// the banner on the profile for the whole 24h cache life.
private func urgramFetchPostedMessageExpectingMedia(context: AccountContext, messageId: MessageId, attemptsLeft: Int) -> Signal<EngineMessage?, NoError> {
    return urgramFetchPostedMessage(context: context, messageId: messageId, attemptsLeft: 3)
    |> mapToSignal { message -> Signal<EngineMessage?, NoError> in
        if let message = message, message.media.contains(where: { $0 is TelegramMediaImage }) {
            return .single(message)
        }
        if attemptsLeft <= 0 {
            return .single(message)
        }
        return Signal<EngineMessage?, NoError>.complete()
        |> delay(1.5, queue: Queue.concurrentDefaultQueue())
        |> then(urgramFetchPostedMessageExpectingMedia(context: context, messageId: messageId, attemptsLeft: attemptsLeft - 1))
    }
}

/// Publishes the identity record. Success is defined by the post itself:
/// `enqueueMessages` returning a real message id (build 29 — previously
/// success required a server search to find a byte-identical caption,
/// which lagged and mismatched). On success the resolved-record cache is
/// updated immediately so the user's own profile reflects it without
/// waiting for the 24h cache window.
private func urgramPublishIdentity(context: AccountContext, card: UrgramIdentityCard, newBanner: (data: Data, dimensions: PixelDimensions)?, removeBanner: Bool) -> Signal<UrgramPublishResult, NoError> {
    // URGRAM (build 29): lazily attach + seed the identity cache store so
    // the success path's setEntry actually persists (no launch-time
    // attach exists anymore — see UrgramIdentityCacheStore).
    return UrgramIdentityCacheStore.shared.attachAndSeedOnce(accountManager: context.sharedContext.accountManager)
    |> mapToSignal { _ -> Signal<UrgramPublishResult, NoError> in
        return urgramPublishIdentitySeeded(context: context, card: card, newBanner: newBanner, removeBanner: removeBanner)
    }
    // URGRAM (build 43): the termination guarantee for the whole
    // operation. Every segment is individually bounded and this cap
    // sits above their sum, so it can only fire if a segment
    // misbehaves despite its own bound. When it fires, the
    // operation still lands in a terminal FAILURE state — the
    // shared keeper writes it and releases — instead of sitting on
    // «جارٍ العمل» for the process lifetime.
    // URGRAM (build 46): the cap rises 150s → 240s. Build 43's
    // arithmetic omitted two real costs: the enqueue segment (now
    // bounded at 60s — it was the chain's one unbounded segment)
    // and the verified leave (up to ~52s since build 46, not 10s).
    // URGRAM (identity fix wave): the leave no longer runs inside
    // this cap (FIX 1 — file scope, started when the result lands)
    // and the cleanup is now split 15 + 15 (FIX 3).
    // URGRAM (publish-termination fix wave): FIX B takes the
    // cleanup OUT of this chain entirely — it runs at file scope
    // after the result lands — so the honest in-chain segment
    // sum drops the 30s cleanup: 15 (resolve) + 15 (join) + 15
    // (reuse search) + 60 (enqueue) + 60 (fetch) = 165s. The
    // 240s cap stays, as the backstop above the sum.
    |> timeout(240.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(.failure(.post)))
}

private func urgramPublishIdentitySeeded(context: AccountContext, card: UrgramIdentityCard, newBanner: (data: Data, dimensions: PixelDimensions)?, removeBanner: Bool) -> Signal<UrgramPublishResult, NoError> {
    let ownerPeerId = context.account.peerId
    let ownerUserId = ownerPeerId.id._internalGetInt64Value()
    let recordText = UrgramIdentityRegistry.recordText(ownerUserId: ownerUserId, card: card)
    // URGRAM (identity fix wave): FIX 2 — the publish start time,
    // captured before any segment runs. The cleanup below must
    // NEVER delete a record dated at or after this moment: such a
    // record can only be this publish's own post, whose search-side
    // id is a CLOUD id while the cleanup's postedIds exclusion
    // holds the enqueue's LOCAL pending ids — the exclusion can
    // silently fail to match, and in the removeBanner ||
    // postedHasPhoto branch the cleanup could then delete the
    // card/photo records it had just posted ("published, but the
    // banner never changes"). 2s of epsilon covers clock skew
    // between the device clock stamping this and the server clock
    // stamping the messages.
    let publishStartTimestamp = Int32(Date().timeIntervalSince1970)

    return urgramResolveRegistryPeerId(context: context)
    |> mapToSignal { registryPeerId -> Signal<UrgramPublishResult, NoError> in
        guard let registryPeerId = registryPeerId else {
            return .single(.failure(.resolve))
        }
        return urgramJoinRegistry(context: context, registryPeerId: registryPeerId)
        |> mapToSignal { joined -> Signal<UrgramPublishResult, NoError> in
            // URGRAM (identity fix wave): FIX 1 — from this point on,
            // EVERY outcome of this operation, including the
            // .failure(.join) case directly below (which used to
            // return before any leave existed), ends with the
            // verified leave started at file scope — see
            // urgramStartOperationLeave. The publish work runs in
            // publishBody; the leave starts exactly once when its
            // result lands, is never waited on, and cannot be
            // disposed by this chain's whole-operation timeout.
            // URGRAM (identity fix wave, follow-up): arm the
            // leave watchdog NOW, at the moment the join outcome
            // is known and before the body is built — if the
            // whole-operation timeout later disposes this chain
            // before the body's result lands, the watchdog is
            // already counting at file scope (see
            // urgramArmRegistryLeaveWatchdog).
            urgramArmRegistryLeaveWatchdog(context: context, registryPeerId: registryPeerId)
            let publishBody: Signal<UrgramPublishResult, NoError>
            if !joined {
                publishBody = .single(.failure(.join))
            } else {
            let existingBannerSignal: Signal<(Message, TelegramMediaImage)?, NoError>
            if newBanner == nil && !removeBanner {
                existingBannerSignal = urgramSearchValidRecords(context: context, registryPeerId: registryPeerId, ownerUserId: ownerUserId)
                // URGRAM (build 43): bounded — build 40 bounded the
                // cleanup and delete searches but NOT this pre-post
                // reuse search; it is the same single MTProto
                // messages.search request and can pend indefinitely.
                // On timeout the publish proceeds text-only, and the
                // cleanup's photo-guard (below) keeps the registry's
                // photo-bearing record alive, so a missed reuse can no
                // longer destroy the banner.
                |> timeout(15.0, queue: Queue.concurrentDefaultQueue(), alternate: .single([]))
                |> map { records -> (Message, TelegramMediaImage)? in
                    // URGRAM (build 38): scan ALL valid records, newest
                    // first, for the first one carrying a photo — build 37
                    // checked only the newest record, so a single text-only
                    // record on top silently dropped the banner from every
                    // later publish.
                    for message in records {
                        for media in message.media {
                            if let image = media as? TelegramMediaImage {
                                return (message, image)
                            }
                        }
                    }
                    return nil
                }
            } else {
                existingBannerSignal = .single(nil)
            }
            let publishSignal: Signal<UrgramPublishResult, NoError> = existingBannerSignal
            |> mapToSignal { existingBanner -> Signal<UrgramPublishResult, NoError> in
                // URGRAM (build 47): the SPLIT record. A publish with
                // a banner posts TWO messages: the photo with ONLY
                // the URG1 header line as its caption (permanently
                // safe from the 1024-char photo-caption limit that
                // silently ate the banner in the old single-post
                // format — build 50's newest record landed
                // text-only), then the card record as a separate
                // text message (4096-char limit). No banner → the
                // single text record, as before. The card message is
                // always the batch's LAST message.
                let markerText = UrgramIdentityRegistry.marker(for: ownerUserId)
                let batch: [EnqueueMessage]
                if let newBanner = newBanner {
                    let randomId = Int64.random(in: Int64.min ... Int64.max)
                    let tempFile = EngineTempBox.shared.tempFile(fileName: "urgram-banner-\(randomId).jpg")
                    guard (try? newBanner.data.write(to: URL(fileURLWithPath: tempFile.path))) != nil else {
                        return .single(.failure(.post))
                    }
                    let resource = LocalFileReferenceMediaResource(localFilePath: tempFile.path, randomId: randomId)
                    let representation = TelegramMediaImageRepresentation(dimensions: newBanner.dimensions, resource: resource, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)
                    let image = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: randomId), representations: [representation], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
                    batch = [
                        .message(text: markerText, attributes: [], inlineStickers: [:], mediaReference: .standalone(media: image), threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: []),
                        .message(text: recordText, attributes: [], inlineStickers: [:], mediaReference: nil, threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])
                    ]
                } else if let existingBanner = existingBanner {
                    batch = [
                        .message(text: markerText, attributes: [], inlineStickers: [:], mediaReference: .message(message: MessageReference(existingBanner.0), media: existingBanner.1), threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: []),
                        .message(text: recordText, attributes: [], inlineStickers: [:], mediaReference: nil, threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])
                    ]
                } else {
                    batch = [
                        .message(text: recordText, attributes: [], inlineStickers: [:], mediaReference: nil, threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])
                    ]
                }
                let expectsBanner = newBanner != nil || existingBanner != nil
                return enqueueMessages(account: context.account, peerId: registryPeerId, messages: batch)
                |> take(1)
                // URGRAM (build 46): bounded — this was the one
                // segment of the publish chain with NO deadline.
                // The chain waits on enqueueMessages' first emission
                // (the local pending ids, returned once the pending
                // message is stored); the photo UPLOAD then proceeds
                // inside the pending-message machinery and is not
                // what this segment waits on. If storing the pending
                // message stalls, the timeout's empty id list lands
                // in the guard below as .failure(.post) — a terminal
                // state — instead of an eternal «جارٍ العمل».
                |> timeout(60.0, queue: Queue.concurrentDefaultQueue(), alternate: .single([]))
                |> mapToSignal { ids -> Signal<UrgramPublishResult, NoError> in
                    // URGRAM (build 47): the ids are parallel to the
                    // batch — the card message is its LAST message,
                    // the photo (when a banner is expected) its FIRST.
                    // A missing id for either half is a post failure:
                    // the publish must not claim a banner the registry
                    // never received.
                    guard ids.count == batch.count, let cardPostedId = ids[batch.count - 1] else {
                        return .single(.failure(.post))
                    }
                    var photoPostedId: MessageId?
                    if expectsBanner {
                        guard let firstId = ids[0] else {
                            return .single(.failure(.post))
                        }
                        photoPostedId = firstId
                    }
                    // URGRAM (publish-termination fix wave): FIX C —
                    // the post has landed (both id guards above
                    // passed): arm the +120s post-posting leave
                    // watchdog NOW, so the membership this post
                    // required is undone even if everything
                    // downstream of here — the verification fetch,
                    // the result delivery — wedges (see
                    // urgramArmPostPostingLeaveWatchdog).
                    urgramArmPostPostingLeaveWatchdog(context: context, registryPeerId: registryPeerId)
                    let postedIds = ids.compactMap({ $0 })
                    // URGRAM (build 40): write the cache entry NOW, at
                    // post time — not inside the fetch's map below. In
                    // build 39 the only cache write sat at the end of
                    // the fetch chain, so when the chain stalled (the
                    // cleanup's server-side search lags) or the settings
                    // page was dismissed mid-chain, the entry was never
                    // written and the just-published banner did not
                    // appear on the profile at all.
                    // URGRAM (build 43): the entry now carries the CARD
                    // ONLY (bannerMessageId: nil), always. Builds 39–42
                    // stored postedId.id here — but postedId is the
                    // LOCAL pending id enqueueMessages returns
                    // (EnqueueMessage stores under
                    // Namespaces.Message.Local), while the profile's
                    // cache path reconstructs the stored value as a
                    // CLOUD message id: the entry pointed at a wrong or
                    // nonexistent message and the banner stayed hidden
                    // for the cache's whole 24h life. With no id stored,
                    // the profile's build-38 self-heal (fresh card
                    // entry without a banner → registry search) resolves
                    // the banner from the search result, whose ids are
                    // genuine cloud ids, and caches THAT.
                    UrgramIdentityCacheStore.shared.setEntry(UrgramIdentityCacheEntry(card: card, bannerMessageId: nil, fetchedAt: Date().timeIntervalSince1970), for: ownerUserId)
                    // The post landed (real ids came back). Fetch the
                    // message by id only to VERIFY whether it carries
                    // the banner image — the cleanup's photo-guard keys
                    // off that verdict. If the fetch lags behind the
                    // upload, the enqueue construction itself is the
                    // evidence: a new banner was attached, or an
                    // existing one re-sent by reference, exactly when
                    // expectsBanner is true.
                    // URGRAM (build 47): the fetch targets the PHOTO
                    // message when a banner is expected (the split
                    // publish's first message), else the card message,
                    // as before.
                    let fetchTargetId = photoPostedId ?? cardPostedId
                    let fetchSignal: Signal<EngineMessage?, NoError> = expectsBanner ? urgramFetchPostedMessageExpectingMedia(context: context, messageId: fetchTargetId, attemptsLeft: 6) : urgramFetchPostedMessage(context: context, messageId: fetchTargetId, attemptsLeft: 6)
                    return fetchSignal
                    // URGRAM (build 43): the fetch's retry ladder is
                    // finite (≈52s worst case) but gets an explicit cap
                    // like every other segment.
                    |> timeout(60.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
                    |> mapToSignal { fetched -> Signal<UrgramPublishResult, NoError> in
                        guard let fetched = fetched else {
                            // Nothing could be verified (the message
                            // is not readable yet): the enqueue
                            // construction remains the evidence, as in
                            // builds 38+.
                            return .single(.success(postedHasPhoto: expectsBanner, postedIds: postedIds))
                        }
                        let fetchedHasPhoto = fetched.media.contains(where: { $0 is TelegramMediaImage })
                        // URGRAM (build 47, B): HONEST banner failure.
                        // A banner was attached (new photo, or an
                        // existing one kept by reference) and the
                        // fetched posted message VERIFIABLY carries
                        // no photo — the photo half of the post failed
                        // (this is how the caption-limit rejections of
                        // the old format were silently swallowed: the
                        // text landed, the status said success, the
                        // banner was gone). The card text may still
                        // land, but the status must not claim it:
                        // report the post-step failure. The cleanup
                        // below runs only on success, so the previous
                        // photo record survives untouched.
                        if expectsBanner && !fetchedHasPhoto {
                            return .single(.failure(.post))
                        }
                        if expectsBanner && fetched.id.namespace == Namespaces.Message.Cloud {
                            // URGRAM (build 47, B): the fetched
                            // message carries its GENUINE CLOUD id —
                            // store it in the identity cache (the
                            // enqueue ids above are local pending ids
                            // and are never cached; builds 39–42
                            // poisoned the cache with exactly those).
                            // Later profile opens fetch the banner
                            // photo directly by this id, no search
                            // needed; the join→search→leave read
                            // remains the self-heal if it ever fails.
                            UrgramIdentityCacheStore.shared.setEntry(UrgramIdentityCacheEntry(card: card, bannerMessageId: fetched.id.id, fetchedAt: Date().timeIntervalSince1970), for: ownerUserId)
                        }
                        return .single(.success(postedHasPhoto: fetchedHasPhoto, postedIds: postedIds))
                    }
                }
            }
            // URGRAM (publish-termination fix wave): FIX B — the
            // body ENDS at the verification fetch: publishBody is
            // publishSignal itself, and the cleanup stage no longer
            // sits inside this chain. Until this wave the cleanup
            // was composed here, after the fetch, so the body's
            // single emission — and with it the terminal status AND
            // the leave — waited on a lagging server-side search:
            // on a slow connection the status visibly sat on
            // «جارٍ العمل» for minutes while the account stayed a
            // member of the registry and records accumulated in it.
            // Now the result is emitted as soon as the fetch lands;
            // the cleanup and the leave run at file scope from the
            // final map below, cleanup first and leave second —
            // that order is load-bearing, because deleting records
            // needs membership.
            publishBody = publishSignal
            }
            return publishBody
            |> map { result -> UrgramPublishResult in
                // URGRAM (build 39): after a successful post, delete
                // every OTHER valid own record, so exactly one record
                // per user remains in the registry. Until then every
                // publish added a new post and the old ones stayed,
                // and readers pick records up through Telegram's
                // in-group search — whose indexing lags — so profiles
                // intermittently showed the old banner, the new one,
                // or none ("يتأخر ومرات يخربط"). The cleanup is
                // best-effort: its failure never fails the publish.
                // URGRAM (build 40): the cleanup gets a bounded life
                // (identity fix wave, FIX 3: the bound is split —
                // search 15s, delete 15s — instead of one shared 10s
                // cap): its server-side search can lag arbitrarily,
                // and in build 39 an unbounded cleanup meant the
                // leave chained after it simply never ran — the
                // registry group stayed visible in the chat list.
                // URGRAM (publish-termination fix wave): FIX B — the
                // cleanup composition in the success branch below is
                // the EXACT one that used to sit inside the body
                // chain (recency guard, photo-guard branches, split
                // bounds — unchanged); only its start point moved.
                // On success it starts HERE, at file scope in
                // urgramPublishCleanupLeaveDisposable, chained into
                // the verified leave — cleanup first, leave second,
                // because deleting records needs membership — and
                // the operation's result returns immediately,
                // without waiting for either. On failure there is
                // nothing to clean up, and the leave keeps the
                // identity fix wave's FIX 1 behaviour
                // (urgramStartOperationLeave). The plain leave is
                // NOT also started on the success path: the chained
                // leave replaces it.
                if case let .success(postedHasPhoto, postedIds) = result {
                    // URGRAM (identity fix wave): FIX 3 — the
                    // cleanup's search and delete get SEPARATE
                    // bounds (15s each, 30s total). They used to
                    // share one 10s cap: on a slow connection the
                    // search ate the whole cap and the delete was
                    // disposed before it ran — the old records
                    // survived, readers kept showing the old
                    // banner, and the publish reported success
                    // with no visible change.
                    let cleanupSearch = urgramSearchValidRecords(context: context, registryPeerId: registryPeerId, ownerUserId: ownerUserId)
                    |> timeout(15.0, queue: Queue.concurrentDefaultQueue(), alternate: .single([]))
                    let cleanupSignal = cleanupSearch
                    |> mapToSignal { records -> Signal<Void, NoError> in
                        // URGRAM (build 43): the photo-guard. Builds
                        // 39–42 deleted EVERY other valid record here —
                        // including the only photo-bearing one whenever
                        // the reuse search had missed it and the new
                        // post went out text-only: the banner was
                        // destroyed in the registry by the very publish
                        // meant to save the card. Now: unless this
                        // operation is explicitly Delete Banner
                        // (removeBanner) or the just-posted record
                        // VERIFIABLY carries a photo (postedHasPhoto),
                        // the newest photo-bearing record is kept —
                        // readers take the card from the newest record
                        // and the banner from the newest record WITH a
                        // photo, so card + one photo record is exactly
                        // the registry state the read contract wants.
                        // URGRAM (build 47): exclude BOTH halves of
                        // the split publish (photo + card), not one id.
                        // URGRAM (identity fix wave): FIX 2 — the
                        // recency guard. postedIds are the enqueue's
                        // LOCAL pending ids; the records here carry
                        // CLOUD ids, so the postedIds exclusion in
                        // this filter can silently fail to match
                        // this publish's own posts. A record dated at or after the
                        // publish start (minus the 2s skew) can only
                        // be one of those posts — never delete it,
                        // in ANY branch below, including the
                        // photo-guard branch. The guard can only
                        // ever KEEP an extra record (the next
                        // publish cleans it); it can never delete
                        // something new.
                        let stale = records.filter { !postedIds.contains($0.id) && $0.timestamp < publishStartTimestamp - 2 }
                        var staleIds: [MessageId]
                        if removeBanner || postedHasPhoto {
                            staleIds = stale.map { $0.id }
                        } else {
                            var keptPhotoRecord = false
                            staleIds = []
                            // records arrive newest-first.
                            for record in stale {
                                let hasPhoto = record.media.contains(where: { $0 is TelegramMediaImage })
                                if hasPhoto && !keptPhotoRecord {
                                    keptPhotoRecord = true
                                } else {
                                    staleIds.append(record.id)
                                }
                            }
                        }
                        if staleIds.isEmpty {
                            return .single(Void())
                        }
                        return context.engine.messages.deleteMessagesInteractively(messageIds: staleIds, type: .forEveryone)
                        |> map { _ -> Void in
                            return Void()
                        }
                        |> timeout(15.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(Void()))
                    }
                    urgramPublishCleanupLeaveDisposable.set((cleanupSignal
                    |> mapToSignal { _ -> Signal<Void, NoError> in
                        return urgramLeaveRegistry(context: context, registryPeerId: registryPeerId)
                    }).start())
                } else {
                    urgramStartOperationLeave(context: context, registryPeerId: registryPeerId, joined: joined, disposable: urgramPublishLeaveDisposable)
                }
                return result
            }
        }
    }
}

/// Deletes every valid own record from the registry. Returns false when
/// there was nothing to delete or a step failed.
private func urgramDeleteIdentity(context: AccountContext) -> Signal<Bool, NoError> {
    // URGRAM (build 29): lazily attach + seed the identity cache store so
    // the negative-cache setEntry below actually persists.
    return UrgramIdentityCacheStore.shared.attachAndSeedOnce(accountManager: context.sharedContext.accountManager)
    |> mapToSignal { _ -> Signal<Bool, NoError> in
        return urgramDeleteIdentitySeeded(context: context)
    }
    // URGRAM (build 43): same termination guarantee as publish.
    // URGRAM (build 46): the cap rises 60s → 120s — build 43's
    // arithmetic priced the leave at 10s, but the verified leave
    // (builds 44/46) can take ~52s.
    // URGRAM (identity fix wave): the leave no longer runs inside
    // this cap at all (FIX 1 — it starts at file scope when the
    // result lands), and the search/delete segment is now split
    // 15 + 15 (FIX 3). The honest in-chain sum is 15 (resolve) +
    // 15 (join) + 30 (search + delete) = 60s; the 120s cap stays
    // above it as the same backstop, and a progressing delete must
    // not be false-failed below it.
    |> timeout(120.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(false))
}

private func urgramDeleteIdentitySeeded(context: AccountContext) -> Signal<Bool, NoError> {
    let ownerUserId = context.account.peerId.id._internalGetInt64Value()

    return urgramResolveRegistryPeerId(context: context)
    |> mapToSignal { registryPeerId -> Signal<Bool, NoError> in
        guard let registryPeerId = registryPeerId else {
            return .single(false)
        }
        return urgramJoinRegistry(context: context, registryPeerId: registryPeerId)
        |> mapToSignal { joined -> Signal<Bool, NoError> in
            // URGRAM (identity fix wave): FIX 1 — as in publish,
            // EVERY outcome from here, including the join-failure
            // false directly below (which used to return before any
            // leave existed), ends with the verified leave started
            // at file scope — see urgramStartOperationLeave. The
            // delete work runs in deleteBody and never waits on
            // the leave.
            // URGRAM (identity fix wave, follow-up): arm the
            // leave watchdog NOW, at the moment the join outcome
            // is known and before the body is built — if the
            // whole-operation timeout later disposes this chain
            // before the body's result lands, the watchdog is
            // already counting at file scope (see
            // urgramArmRegistryLeaveWatchdog).
            urgramArmRegistryLeaveWatchdog(context: context, registryPeerId: registryPeerId)
            let deleteBody: Signal<Bool, NoError>
            if !joined {
                deleteBody = .single(false)
            } else {
            let deleteSearch = urgramSearchValidRecords(context: context, registryPeerId: registryPeerId, ownerUserId: ownerUserId)
            |> timeout(15.0, queue: Queue.concurrentDefaultQueue(), alternate: .single([]))
            let deleteSignal = deleteSearch
            |> mapToSignal { records -> Signal<Bool, NoError> in
                if records.isEmpty {
                    return .single(false)
                }
                return context.engine.messages.deleteMessagesInteractively(messageIds: records.map { $0.id }, type: .forEveryone)
                |> map { _ -> Bool in
                    UrgramIdentityCacheStore.shared.setEntry(UrgramIdentityCacheEntry(card: nil, bannerMessageId: nil, fetchedAt: Date().timeIntervalSince1970), for: ownerUserId)
                    return true
                }
                |> timeout(15.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(false))
            }
            // URGRAM (build 40): the search + delete segment gets a
            // bounded life — if it stalls, the flow reports false
            // (nothing was confirmed deleted) and STILL leaves the
            // registry group, instead of leaving the account visibly
            // joined forever.
            // URGRAM (identity fix wave): FIX 3 — the bounds are now
            // SPLIT inside deleteSignal above (search 15s + delete
            // 15s) instead of one shared 10s cap here: a slow search
            // used to starve the delete, the records survived, and
            // the identity silently stayed published.
            let boundedDeleteSignal = deleteSignal
            deleteBody = boundedDeleteSignal
            }
            return deleteBody
            |> map { success -> Bool in
                urgramStartOperationLeave(context: context, registryPeerId: registryPeerId, joined: joined, disposable: urgramDeleteLeaveDisposable)
                return success
            }
        }
    }
}

// URGRAM (build 40): the publish / delete operations are shared through
// Multicasts and kept alive by keeper subscriptions owned by
// UrgramIdentityOperations (process lifetime, next to the cache store in
// TelegramUIPreferences) — NOT by the settings page. Starting an
// operation registers its keeper before any UI subscriber exists, so
// the chain runs to completion (post-time cache write, bounded cleanup,
// guaranteed leave) even if the page is dismissed immediately. Starting
// while one is already in flight returns the SAME shared signal: no
// duplicate operation is ever launched, and the new starter simply
// observes the running one.
private let urgramPublishMulticast = Multicast<UrgramPublishResult>()
private let urgramDeleteMulticast = Multicast<Bool>()

// URGRAM (build 41): the bilingual status texts, kept byte-identical
// to builds 39/40. The keeper writes them into the shared operation
// STATE (UrgramIdentityOperations) when the chain lands; the page only
// renders state.
private func urgramPublishSuccessText(isArabic: Bool) -> String {
    return isArabic ? "تم النشر — هويتك ظاهرة الآن لمستخدمي أورغرام." : "Published — your identity is now visible to Urgram users."
}

private func urgramPublishFailureText(_ failure: UrgramPublishFailure, isArabic: Bool) -> String {
    switch failure {
    case .resolve:
        return isArabic ? "تعذّر النشر — لم يتم العثور على مجموعة السجل." : "Publishing failed — the registry group could not be found."
    case .join:
        return isArabic ? "تعذّر النشر — تعذّر الانضمام إلى مجموعة السجل." : "Publishing failed — could not join the registry group."
    case .post:
        return isArabic ? "تعذّر النشر عند خطوة الإرسال — حاول مجددًا." : "Publishing failed at the posting step — try again."
    }
}

private func urgramDeleteSuccessText(isArabic: Bool) -> String {
    return isArabic ? "تم حذف هويتك المنشورة." : "Your published identity was deleted."
}

private func urgramDeleteFailureText(isArabic: Bool) -> String {
    return isArabic ? "لا توجد هوية منشورة لحذفها، أو تعذّر الحذف." : "No published identity to delete, or deletion failed."
}

private func urgramPublishIdentityShared(context: AccountContext, card: UrgramIdentityCard, newBanner: (data: Data, dimensions: PixelDimensions)?, removeBanner: Bool) -> Signal<UrgramPublishResult, NoError> {
    let signal = urgramPublishMulticast.get(key: "publish", signal: urgramPublishIdentity(context: context, card: card, newBanner: newBanner, removeBanner: removeBanner))
    if !UrgramIdentityOperations.shared.isInFlight("publish") {
        // URGRAM (build 41): .working is recorded BEFORE the keeper
        // starts, so no result can land before the state exists; the
        // keeper then writes exactly one terminal state when the chain
        // lands — page open or not.
        UrgramIdentityOperations.shared.setState(.working, for: "publish")
        let keeper = MetaDisposable()
        UrgramIdentityOperations.shared.own(keeper, key: "publish")
        // URGRAM (publish-termination fix wave): FIX A — arm the
        // operation-level termination watchdog alongside the
        // keeper (see urgramArmPublishTerminationWatchdog): if
        // this chain's value ever misses the keeper, the watchdog
        // writes the failed state and releases at +270s.
        urgramArmPublishTerminationWatchdog(context: context)
        keeper.set(signal.start(next: { result in
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            switch result {
            case .success:
                UrgramIdentityOperations.shared.setState(.succeeded, for: "publish")
            case let .failure(failure):
                UrgramIdentityOperations.shared.setState(.failed(urgramPublishFailureText(failure, isArabic: isArabic)), for: "publish")
            }
            // URGRAM (build 46): the release happens HERE, in next —
            // not in completed. The shared signal is a Multicast, and
            // Multicast.get never forwards completion to its
            // subscribers (its source completed: handler only drops
            // the cached instance — SSignalKit Multicast.swift), so
            // the build-40 release in completed: NEVER RAN:
            // isInFlight("publish") stayed true for the process
            // lifetime, every later publish ran with no keeper at
            // all, and its terminal state was never written — the
            // status sat on «جارٍ العمل» forever (the user's
            // build-42 AND build-49 verdicts; the first publish of a
            // process worked because its keeper existed). The chain
            // emits exactly one result by construction, so next IS
            // the terminal event. completed: stays as a backstop.
            UrgramIdentityOperations.shared.release(key: "publish")
        }, error: { _ in }, completed: {
            UrgramIdentityOperations.shared.release(key: "publish")
        }))
    }
    return signal
}

private func urgramDeleteIdentityShared(context: AccountContext) -> Signal<Bool, NoError> {
    let signal = urgramDeleteMulticast.get(key: "delete", signal: urgramDeleteIdentity(context: context))
    if !UrgramIdentityOperations.shared.isInFlight("delete") {
        UrgramIdentityOperations.shared.setState(.working, for: "delete")
        let keeper = MetaDisposable()
        UrgramIdentityOperations.shared.own(keeper, key: "delete")
        // URGRAM (publish-termination fix wave): FIX A — the
        // delete twin of the publish termination watchdog
        // (+150s > the 120s cap; see
        // urgramArmDeleteTerminationWatchdog).
        urgramArmDeleteTerminationWatchdog(context: context)
        keeper.set(signal.start(next: { success in
            if success {
                UrgramIdentityOperations.shared.setState(.succeeded, for: "delete")
            } else {
                let presentationData = context.sharedContext.currentPresentationData.with { $0 }
                let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
                UrgramIdentityOperations.shared.setState(.failed(urgramDeleteFailureText(isArabic: isArabic)), for: "delete")
            }
            // URGRAM (build 46): release in next, as in the publish
            // keeper — Multicast never forwards completion, so the
            // completed: release never ran and the delete wedged
            // in-flight for the process lifetime too.
            UrgramIdentityOperations.shared.release(key: "delete")
        }, error: { _ in }, completed: {
            UrgramIdentityOperations.shared.release(key: "delete")
        }))
    }
    return signal
}

// MARK: - Editor

// URGRAM (build 41): the identity section is banner-first now — banner
// preview (or «إضافة بنر») at the top, «حذف البنر» directly under it,
// then bio + links. No «هويتي في أورغرام» header and no explanatory
// texts anywhere in the section (the user's purge order). Picking a
// photo goes through a preview-confirm step and then publishes
// immediately — there is no separate «نشر هويتي» button for the
// banner anymore.
// URGRAM (build 43): the «حفظ البطاقة» and «حذف هويتي» rows are gone
// (user's order). The banner zone is the only action area: add via the
// picker, republish the card (bio/link edits) by tapping the existing
// banner preview, remove via «حذف البنر». The shared delete operation
// (urgramDeleteIdentityShared) remains in this file, unused by the UI.
//
// Crop note (honest): the brief asked for the tree's existing crop
// surface (the avatar editor). That editor is constructed by its
// caller from the MediaEditorScreen module, which SettingsUI does not
// depend on (adding the dep risks a Bazel cycle through its transitive
// closure), and the wallpaper editor's parameters are supplied by the
// WallpaperGallery interaction internals — neither can be presented
// from here with a verified contract. The sanctioned fallback stands
// in: a preview-confirm screen showing the picked image wide with
// «نشر» / «إلغاء» before anything is uploaded.

final class UrgramIdentityEditorState {
    var bio: String
    // The freshly picked banner (image + prepared JPEG), held from the
    // confirm screen until its publish lands; then the published
    // record's own image takes over the preview.
    var pickedBannerImage: UIImage?
    var pickedBanner: (data: Data, dimensions: PixelDimensions)?
    var bannerPickGeneration = 0
    // The published banner's preview photo, resolved by the registry
    // lookup (build 45: a raw-photo signal — the preview node renders
    // the bitmap itself).
    var publishedBannerPhotoSignal: Signal<UIImage?, NoError>?
    var publishedBannerKey: String?
    var hasExistingBanner = false
    var existingLookupDone = false
    // URGRAM (build 41): status is rendered from the shared operation
    // STATE in UrgramIdentityOperations, mirrored here by the inline
    // state's subscriptions — never from a one-shot result event.
    var publishState: UrgramIdentityOperationState = .idle
    var deleteState: UrgramIdentityOperationState = .idle
    var lastOperationKind: String?
    // Page-local validation message (e.g. "add a bio first") — shown
    // only when no operation state has anything to report.
    var localStatusText: String?

    var isBusy: Bool {
        return self.publishState == .working || self.deleteState == .working
    }

    let versionPromise = ValuePromise<Int>(0, ignoreRepeated: false)
    private var version = 0
    let disposable = MetaDisposable()
    let stateDisposable = MetaDisposable()

    init(bio: String) {
        self.bio = bio
    }

    func bump() {
        self.version += 1
        self.versionPromise.set(self.version)
    }
}

private var urgramIdentityPhotoPickerDelegate: UrgramIdentityPhotoPickerDelegate?

private final class UrgramIdentityPhotoPickerDelegate: NSObject, PHPickerViewControllerDelegate {
    var onPick: ((UIImage?) -> Void)?

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
            self.onPick?(nil)
            return
        }
        let _ = provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            Queue.mainQueue().async {
                self?.onPick?(object as? UIImage)
            }
        }
    }
}

private func urgramPrepareBannerImage(_ image: UIImage) -> (data: Data, dimensions: PixelDimensions)? {
    let maxDimension: CGFloat = 1280.0
    let size = image.size
    guard size.width > 0.0, size.height > 0.0 else {
        return nil
    }
    let scale = max(size.width, size.height) > maxDimension ? maxDimension / max(size.width, size.height) : 1.0
    let targetSize = CGSize(width: max(1.0, floor(size.width * scale)), height: max(1.0, floor(size.height * scale)))
    let renderer = UIGraphicsImageRenderer(size: targetSize)
    let scaled = renderer.image { _ in
        image.draw(in: CGRect(origin: CGPoint(), size: targetSize))
    }
    guard let data = scaled.jpegData(compressionQuality: 0.85) else {
        return nil
    }
    return (data, PixelDimensions(targetSize))
}

/// URGRAM (build 45): the banner render path is REPLACED with a
/// pre-rendered bitmap path — the same replacement as the profile
/// read side (see PeerInfoScreenUrgramIdentity.swift). Every banner
/// surface used to render through mediaGridMessagePhoto +
/// TransformImageNode, whose generator fits the photo by its own
/// math and fills the remainder: in this preview's wide 148pt frame
/// the published banner came out as a thin strip over flat gray on
/// device (builds 42–48), and neither the build-43 aspect-fill
/// wrapper here nor the build-44 twin on the profile could fix it,
/// because the strip was inside the generator's own output. Now the
/// photo is fetched as raw bytes and the preview node renders the
/// final bitmap itself (urgramRenderBannerBitmap).
///
/// The picked banner as a photo signal, used by the preview item
/// until the published record's image exists.
private func urgramLocalBannerPhotoSignal(image: UIImage) -> Signal<UIImage?, NoError> {
    return .single(image)
}

// One fetch per banner per process: promises are cached by
// "<messageId>:<imageId>". Fetch = the engine's resources API
// (TelegramEngineResources.data + fetchedResource in parallel —
// they wrap the postbox mediaBox; direct .postbox access is what
// PostboxImportCheck forbids in new code), decoding the file when
// the resource data completes. A failed fetch leaves the signal at
// nil and the preview falls back to the «إضافة بنر» state, like the
// old nil generator.
private let urgramBannerPhotoCacheLock = NSLock()
private var urgramBannerPhotoCache: [String: ValuePromise<UIImage?>] = [:]
private var urgramBannerPhotoInFlight: [String: Disposable] = [:]

private func urgramBannerPhotoSignal(engine: TelegramEngine, messageId: MessageId, image: TelegramMediaImage) -> Signal<UIImage?, NoError> {
    guard let representation = largestRepresentationForPhoto(image) else {
        return .single(nil)
    }
    let key = "\(messageId.id):\(image.imageId.id)"
    urgramBannerPhotoCacheLock.lock()
    if let promise = urgramBannerPhotoCache[key] {
        urgramBannerPhotoCacheLock.unlock()
        return promise.get()
    }
    if urgramBannerPhotoCache.count > 24 {
        urgramBannerPhotoCache.removeAll()
    }
    let promise = ValuePromise<UIImage?>(nil, ignoreRepeated: true)
    urgramBannerPhotoCache[key] = promise
    urgramBannerPhotoCacheLock.unlock()

    let resource = EngineMediaResource(representation.resource)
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
    let disposable = (fetch |> take(1)).start(next: { image in
        promise.set(image)
        urgramBannerPhotoCacheLock.lock()
        urgramBannerPhotoInFlight[key] = nil
        urgramBannerPhotoCacheLock.unlock()
    })
    urgramBannerPhotoCacheLock.lock()
    urgramBannerPhotoInFlight[key] = disposable
    urgramBannerPhotoCacheLock.unlock()
    return promise.get()
}

// URGRAM (build 45): renders the FINAL banner bitmap for a target
// point size at target × screenScale pixels, entirely in our own
// code: aspect-fill centre-crop of the source photo; with applyFade,
// the settled bottom fade is baked into the bitmap's alpha (opaque
// to 0.35h, linear ramp to transparent at 0.62h). The editor preview
// uses applyFade = false — it shows the banner as published.
private func urgramRenderBannerBitmap(image: UIImage, targetSize: CGSize, applyFade: Bool) -> UIImage? {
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

// MARK: - Banner preview item

final class UrgramBannerPreviewItem: ListViewItem, ItemListItem {
    let presentationData: ItemListPresentationData
    // URGRAM (build 45): the raw banner photo (UIImage) — the node
    // renders the final preview bitmap itself (aspect-fill, no fade).
    let photoSignal: Signal<UIImage?, NoError>?
    let imageKey: String
    let sectionId: ItemListSectionId
    let action: () -> Void

    init(presentationData: ItemListPresentationData, photoSignal: Signal<UIImage?, NoError>?, imageKey: String, sectionId: ItemListSectionId, action: @escaping () -> Void) {
        self.presentationData = presentationData
        self.photoSignal = photoSignal
        self.imageKey = imageKey
        self.sectionId = sectionId
        self.action = action
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = UrgramBannerPreviewItemNode()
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
            if let nodeValue = node() as? UrgramBannerPreviewItemNode {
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

    var selectable: Bool = true

    func selected(listView: ListView) {
        listView.clearHighlightAnimated(true)
        self.action()
    }
}

private final class UrgramBannerPreviewItemNode: ListViewItemNode {
    private let backgroundNode: ASDisplayNode
    private let topStripeNode: ASDisplayNode
    private let bottomStripeNode: ASDisplayNode
    private let highlightedBackgroundNode: ASDisplayNode
    private let maskNode: ASImageNode
    // URGRAM (build 45): a plain ASImageNode showing the bitmap this
    // node renders from the raw banner photo (aspect-fill, no fade) —
    // the TransformImageNode generator path is gone (see the note at
    // urgramBannerPhotoSignal).
    private let imageNode: ASImageNode
    private let activateArea: AccessibilityAreaNode

    private var item: UrgramBannerPreviewItem?
    private var appliedImageKey: String?
    private var photoImage: UIImage?
    private var currentImageSize: CGSize?
    private var renderedBitmapSize: CGSize?
    private let imageDisposable = MetaDisposable()

    init() {
        self.backgroundNode = ASDisplayNode()
        self.backgroundNode.isLayerBacked = true

        self.topStripeNode = ASDisplayNode()
        self.topStripeNode.isLayerBacked = true

        self.bottomStripeNode = ASDisplayNode()
        self.bottomStripeNode.isLayerBacked = true

        self.maskNode = ASImageNode()

        self.highlightedBackgroundNode = ASDisplayNode()
        self.highlightedBackgroundNode.isLayerBacked = true

        self.imageNode = ASImageNode()
        self.imageNode.contentMode = .scaleToFill

        self.activateArea = AccessibilityAreaNode()

        super.init(layerBacked: false)

        self.addSubnode(self.imageNode)
        self.addSubnode(self.activateArea)

        self.activateArea.activate = { [weak self] in
            self?.item?.action()
            return true
        }
    }

    deinit {
        self.imageDisposable.dispose()
    }

    // URGRAM (build 45): renders the preview bitmap for the current
    // frame size once the photo is in; re-renders only when the size
    // drifts by more than a few points. Until the bitmap exists the
    // node shows the theme's media placeholder colour (set on theme
    // updates below), like the old emptyColor fill.
    private func refreshBitmap() {
        guard let photo = self.photoImage, let size = self.currentImageSize, size.width >= 1.0, size.height >= 1.0 else {
            return
        }
        if let renderedSize = self.renderedBitmapSize, abs(renderedSize.width - size.width) <= 4.0, abs(renderedSize.height - size.height) <= 4.0, self.imageNode.image != nil {
            return
        }
        self.renderedBitmapSize = size
        self.imageNode.image = urgramRenderBannerBitmap(image: photo, targetSize: size, applyFade: false)
    }

    func asyncLayout() -> (_ item: UrgramBannerPreviewItem, _ params: ListViewItemLayoutParams, _ neighbors: ItemListNeighbors) -> (ListViewItemNodeLayout, () -> Void) {
        let currentItem = self.item

        return { [weak self] item, params, neighbors in
            let previewHeight: CGFloat = 148.0
            let contentWidth = params.width - params.leftInset - params.rightInset
            let imageSize = CGSize(width: contentWidth, height: previewHeight)

            let insets = itemListNeighborsGroupedInsets(neighbors, params)
            let contentSize = CGSize(width: params.width, height: previewHeight)
            let layout = ListViewItemNodeLayout(contentSize: contentSize, insets: insets)

            var updatedTheme: PresentationTheme?
            if currentItem?.presentationData.theme !== item.presentationData.theme {
                updatedTheme = item.presentationData.theme
            }
            let updateImage = currentItem == nil || self?.appliedImageKey != item.imageKey

            return (layout, { [weak self] in
                if let strongSelf = self {
                    strongSelf.item = item

                    strongSelf.activateArea.frame = CGRect(origin: CGPoint(x: params.leftInset, y: 0.0), size: CGSize(width: contentWidth, height: contentSize.height))

                    if let _ = updatedTheme {
                        strongSelf.topStripeNode.backgroundColor = item.presentationData.theme.list.itemBlocksSeparatorColor
                        strongSelf.bottomStripeNode.backgroundColor = item.presentationData.theme.list.itemBlocksSeparatorColor
                        strongSelf.backgroundNode.backgroundColor = item.presentationData.theme.list.itemBlocksBackgroundColor
                        strongSelf.highlightedBackgroundNode.backgroundColor = item.presentationData.theme.list.itemHighlightedBackgroundColor
                        strongSelf.imageNode.backgroundColor = item.presentationData.theme.list.mediaPlaceholderColor
                    }

                    if updateImage {
                        strongSelf.appliedImageKey = item.imageKey
                        strongSelf.photoImage = nil
                        strongSelf.renderedBitmapSize = nil
                        strongSelf.imageNode.image = nil
                        if let photoSignal = item.photoSignal {
                            strongSelf.imageDisposable.set((photoSignal |> deliverOnMainQueue).startStrict(next: { [weak strongSelf] photo in
                                guard let strongSelf = strongSelf else {
                                    return
                                }
                                strongSelf.photoImage = photo
                                strongSelf.refreshBitmap()
                            }))
                        } else {
                            strongSelf.imageDisposable.set(nil)
                        }
                    }
                    strongSelf.currentImageSize = imageSize
                    strongSelf.refreshBitmap()
                    strongSelf.imageNode.frame = CGRect(origin: CGPoint(x: params.leftInset, y: 0.0), size: imageSize)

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
                    let separatorHeight = UIScreenPixel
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
                    switch neighbors.bottom {
                    case .sameSection(false):
                        strongSelf.bottomStripeNode.isHidden = false
                    default:
                        hasBottomCorners = true
                        strongSelf.bottomStripeNode.isHidden = hasCorners
                    }

                    strongSelf.maskNode.image = hasCorners ? PresentationResourcesItemList.cornersImage(item.presentationData.theme, top: hasTopCorners, bottom: hasBottomCorners, glass: false) : nil

                    strongSelf.backgroundNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: contentSize.height + min(insets.top, separatorHeight) + min(insets.bottom, separatorHeight)))
                    strongSelf.maskNode.frame = strongSelf.backgroundNode.frame.inset(by: UIEdgeInsets(top: 0.0, left: params.leftInset, bottom: 0.0, right: params.rightInset))
                    strongSelf.topStripeNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -min(insets.top, separatorHeight)), size: CGSize(width: params.width, height: separatorHeight))
                    strongSelf.bottomStripeNode.frame = CGRect(origin: CGPoint(x: 0.0, y: contentSize.height - separatorHeight), size: CGSize(width: params.width, height: separatorHeight))

                    strongSelf.highlightedBackgroundNode.frame = CGRect(origin: CGPoint(x: 0.0, y: -UIScreenPixel), size: CGSize(width: params.width, height: contentSize.height + UIScreenPixel + UIScreenPixel))
                }
            })
        }
    }

    override func setHighlighted(_ highlighted: Bool, at point: CGPoint, animated: Bool) {
        super.setHighlighted(highlighted, at: point, animated: animated)

        if highlighted {
            self.highlightedBackgroundNode.alpha = 1.0
            if self.highlightedBackgroundNode.supernode == nil {
                var anchorNode: ASDisplayNode?
                if self.bottomStripeNode.supernode != nil {
                    anchorNode = self.bottomStripeNode
                } else if self.topStripeNode.supernode != nil {
                    anchorNode = self.topStripeNode
                } else if self.backgroundNode.supernode != nil {
                    anchorNode = self.backgroundNode
                }
                if let anchorNode = anchorNode {
                    self.insertSubnode(self.highlightedBackgroundNode, aboveSubnode: anchorNode)
                } else {
                    self.addSubnode(self.highlightedBackgroundNode)
                }
            }
        } else {
            if self.highlightedBackgroundNode.supernode != nil {
                if animated {
                    self.highlightedBackgroundNode.layer.animateAlpha(from: self.highlightedBackgroundNode.alpha, to: 0.0, duration: 0.4, completion: { [weak self] completed in
                        if let strongSelf = self {
                            if completed {
                                strongSelf.highlightedBackgroundNode.removeFromSupernode()
                            }
                        }
                    })
                    self.highlightedBackgroundNode.alpha = 0.0
                } else {
                    self.highlightedBackgroundNode.removeFromSupernode()
                }
            }
        }
    }

    override func animateInsertion(_ currentTimestamp: Double, duration: Double, options: ListViewItemAnimationOptions) {
        self.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.4)
    }

    override func animateRemoved(_ currentTimestamp: Double, duration: Double) {
        self.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.15, removeOnCompletion: false)
    }
}

// MARK: - Banner preview-confirm screen

/// URGRAM (build 41): the pick → confirm step. Shows the picked image
/// wide (the banner framing) with «نشر» / «إلغاء»; publishing starts
/// only on «نشر». Stands in for the crop step — see the note at the
/// top of the editor section.
private final class UrgramBannerConfirmController: UIViewController {
    private let image: UIImage
    private let presentationData: ItemListPresentationData
    private let onPublish: () -> Void
    private let onCancel: () -> Void

    private let imageView = UIImageView()
    private let publishButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)

    init(image: UIImage, presentationData: ItemListPresentationData, onPublish: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.image = image
        self.presentationData = presentationData
        self.onPublish = onPublish
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let isArabic = self.presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
        self.view.backgroundColor = self.presentationData.theme.list.plainBackgroundColor

        self.imageView.image = self.image
        self.imageView.contentMode = .scaleAspectFill
        self.imageView.clipsToBounds = true
        self.view.addSubview(self.imageView)

        self.publishButton.setTitle(isArabic ? "نشر" : "Publish", for: .normal)
        self.publishButton.setTitleColor(self.presentationData.theme.list.itemAccentColor, for: .normal)
        self.publishButton.titleLabel?.font = Font.semibold(17.0)
        self.publishButton.addTarget(self, action: #selector(self.publishPressed), for: .touchUpInside)
        self.view.addSubview(self.publishButton)

        self.cancelButton.setTitle(isArabic ? "إلغاء" : "Cancel", for: .normal)
        self.cancelButton.setTitleColor(self.presentationData.theme.list.itemPrimaryTextColor, for: .normal)
        self.cancelButton.titleLabel?.font = Font.regular(17.0)
        self.cancelButton.addTarget(self, action: #selector(self.cancelPressed), for: .touchUpInside)
        self.view.addSubview(self.cancelButton)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        let bounds = self.view.bounds
        let sideInset: CGFloat = 16.0
        let imageWidth = bounds.width - sideInset * 2.0
        let imageHeight = floor(imageWidth * 0.5)
        let imageY = floor((bounds.height - imageHeight) / 2.0) - 60.0
        self.imageView.frame = CGRect(x: sideInset, y: max(20.0, imageY), width: imageWidth, height: imageHeight)

        let buttonWidth: CGFloat = 160.0
        let buttonHeight: CGFloat = 44.0
        let buttonsY = self.imageView.frame.maxY + 28.0
        self.publishButton.frame = CGRect(x: floor((bounds.width - buttonWidth) / 2.0), y: buttonsY, width: buttonWidth, height: buttonHeight)
        self.cancelButton.frame = CGRect(x: floor((bounds.width - buttonWidth) / 2.0), y: buttonsY + buttonHeight + 8.0, width: buttonWidth, height: buttonHeight)
    }

    @objc private func publishPressed() {
        let onPublish = self.onPublish
        self.dismiss(animated: true, completion: {
            onPublish()
        })
    }

    @objc private func cancelPressed() {
        let onCancel = self.onCancel
        self.dismiss(animated: true, completion: {
            onCancel()
        })
    }
}

// MARK: - Entries

final class UrgramIdentityControllerArguments {
    let bannerAction: () -> Void
    // URGRAM (build 43): tapping the EXISTING banner preview is the one
    // publish action for bio/link edits (republish the full current
    // card, banner kept via the reuse path) — the separate «حفظ
    // البطاقة» and «حذف هويتي» rows the user ordered deleted are gone,
    // and with them their page-level handlers. The banner zone is the
    // only action area on the page.
    let bannerPreviewAction: () -> Void
    let deleteBanner: () -> Void
    // URGRAM (build 44): the bio is no longer edited inline — the
    // compact «نبذة» row pushes a dedicated editor screen; Done there
    // writes the draft back (see urgramIdentityBioEditorController).
    let openBioEditor: () -> Void
    let linkAction: (Int) -> Void
    let addLink: () -> Void

    // Refreshed by the inline state on every entries pass: the photo
    // the banner preview item should show right now (the picked image
    // while its publish is in flight, otherwise the published one).
    var bannerPhotoSignal: Signal<UIImage?, NoError>?

    init(bannerAction: @escaping () -> Void, bannerPreviewAction: @escaping () -> Void, deleteBanner: @escaping () -> Void, openBioEditor: @escaping () -> Void, linkAction: @escaping (Int) -> Void, addLink: @escaping () -> Void) {
        self.bannerAction = bannerAction
        self.bannerPreviewAction = bannerPreviewAction
        self.deleteBanner = deleteBanner
        self.openBioEditor = openBioEditor
        self.linkAction = linkAction
        self.addLink = addLink
    }
}

enum UrgramIdentityControllerEntry: ItemListNodeEntry {
    // URGRAM (build 41): banner-first layout. bannerPreview and
    // addBanner are mutually exclusive (a banner is known or it is
    // not); deleteBanner sits directly under the banner area.
    // URGRAM (build 43): saveCard / deleteIdentity / bioHeader cases
    // removed with their rows (user's order — the banner zone is the
    // only action area, and no header text sits above the bio field).
    // URGRAM (build 44): banner card → links card («إضافة رابط» first)
    // → bio card (a compact row pushing its own editor screen) →
    // status, each in its own section.
    case bannerPreview(String)
    case addBanner
    case deleteBanner
    case bio(String)
    case linksHeader
    case link(Int, UrgramIdentityLink)
    case addLink
    case status(String)

    var section: ItemListSectionId {
        switch self {
        // Section ids are offset by 30 — this enum renders inside the
        // unified Urgram settings page, whose native sections use
        // 0...14 and the studio block 40...49.
        // URGRAM (build 44): the banner zone and the bio are SEPARATE
        // cards (the user's order), and the links sit between them:
        // banner (30) → links (31) → bio (32) → status (33).
        case .bannerPreview, .addBanner, .deleteBanner:
            return 30
        case .linksHeader, .link, .addLink:
            return 31
        case .bio:
            return 32
        case .status:
            return 33
        }
    }

    var stableId: Int32 {
        switch self {
        case .addBanner: return 1
        case .bannerPreview: return 2
        case .deleteBanner: return 3
        case .linksHeader: return 10
        // URGRAM (build 44): «إضافة رابط» sits directly under the
        // banner card, FIRST in the links card (was 1000, below the
        // bio at the very bottom of the section).
        case .addLink: return 11
        case let .link(index, _): return 20 + Int32(index)
        // The bio card follows the links card, so its stableId must
        // sort after the link range.
        case .bio: return 1001
        case .status: return 1003
        }
    }

    static func <(lhs: UrgramIdentityControllerEntry, rhs: UrgramIdentityControllerEntry) -> Bool {
        if lhs.section != rhs.section {
            return lhs.section < rhs.section
        }
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! UrgramIdentityControllerArguments
        switch self {
        case let .bannerPreview(key):
            // URGRAM (build 43): the preview tap republishes the full
            // current card — NOT the picker (the picker belongs to
            // «إضافة بنر» when no banner exists yet).
            return UrgramBannerPreviewItem(presentationData: presentationData, photoSignal: arguments.bannerPhotoSignal, imageKey: key, sectionId: self.section, action: {
                arguments.bannerPreviewAction()
            })
        case .addBanner:
            return ItemListActionItem(presentationData: presentationData, title: urgramText(presentationData, "Add Banner", "إضافة بنر"), kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.bannerAction()
            })
        case .deleteBanner:
            return ItemListActionItem(presentationData: presentationData, title: urgramText(presentationData, "Delete Banner", "حذف البنر"), kind: .destructive, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.deleteBanner()
            })
        case let .bio(text):
            // URGRAM (build 44): a compact row, not the giant inline
            // editor — the label is the draft's first line (the item
            // truncates it to one line) or «فارغة» when empty; tapping
            // pushes the dedicated bio editor screen.
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let preview: String
            if trimmed.isEmpty {
                preview = urgramText(presentationData, "Empty", "فارغة")
            } else {
                preview = trimmed.components(separatedBy: .newlines).first ?? trimmed
            }
            return ItemListDisclosureItem(presentationData: presentationData, title: urgramText(presentationData, "Bio", "نبذة"), label: preview, sectionId: self.section, style: .blocks, action: {
                arguments.openBioEditor()
            })
        case .linksHeader:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: urgramText(presentationData, "My Accounts", "روابط حساباتي"), sectionId: self.section)
        case let .link(index, link):
            return ItemListDisclosureItem(presentationData: presentationData, title: UrgramIdentityRegistry.linkTitle(link.type, isArabic: urgramIsArabicLanguage(presentationData)), label: link.value, sectionId: self.section, style: .blocks, action: {
                arguments.linkAction(index)
            })
        case .addLink:
            return ItemListActionItem(presentationData: presentationData, title: urgramText(presentationData, "Add Link", "إضافة رابط"), kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: {
                arguments.addLink()
            })
        case let .status(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

/// The status line, rendered from the shared operation STATE
/// (build 41): working while either operation runs; otherwise the
/// most recently touched operation's terminal text; otherwise the
/// page-local validation message, if any.
private func urgramIdentityStatusText(state: UrgramIdentityEditorState, isArabic: Bool) -> String? {
    if state.isBusy {
        return isArabic ? "جارٍ العمل…" : "Working…"
    }
    let orderedStates: [(kind: String, state: UrgramIdentityOperationState)]
    if state.lastOperationKind == "delete" {
        orderedStates = [("delete", state.deleteState), ("publish", state.publishState)]
    } else {
        orderedStates = [("publish", state.publishState), ("delete", state.deleteState)]
    }
    for entry in orderedStates {
        switch entry.state {
        case .succeeded:
            return entry.kind == "delete" ? urgramDeleteSuccessText(isArabic: isArabic) : urgramPublishSuccessText(isArabic: isArabic)
        case let .failed(message):
            return message
        default:
            continue
        }
    }
    return state.localStatusText
}

func urgramIdentityControllerEntries(settings: UrgramSettings, state: UrgramIdentityEditorState, presentationData: ItemListPresentationData) -> [UrgramIdentityControllerEntry] {
    let isArabic = urgramIsArabicLanguage(presentationData)
    var entries: [UrgramIdentityControllerEntry] = []

    // Banner area — no header text, no explanatory text (build 41).
    if state.pickedBannerImage != nil {
        entries.append(.bannerPreview("picked-\(state.bannerPickGeneration)"))
    } else if let key = state.publishedBannerKey, state.publishedBannerPhotoSignal != nil {
        entries.append(.bannerPreview(key))
    } else {
        entries.append(.addBanner)
    }
    if state.pickedBannerImage != nil || state.hasExistingBanner {
        entries.append(.deleteBanner)
    }

    // URGRAM (build 44): the links card directly under the banner
    // card, «إضافة رابط» FIRST, then the existing link rows.
    entries.append(.linksHeader)
    entries.append(.addLink)
    for (index, link) in settings.identityLinks.enumerated() {
        entries.append(.link(index, link))
    }

    // The bio in its own card: just the compact «نبذة» row.
    entries.append(.bio(state.bio))

    // URGRAM (build 43): no save/delete rows — publishing happens from
    // the banner zone (add via picker, republish via preview tap,
    // remove via «حذف البنر»).
    if let statusText = urgramIdentityStatusText(state: state, isArabic: isArabic) {
        entries.append(.status(statusText))
    }

    return entries
}

// URGRAM (build 44): the dedicated bio editor screen. The unified
// page's «نبذة» row used to edit the bio as one giant inline
// multiline block filling the page; now it pushes this full-screen
// editor instead. The text lives in a local atomic while editing —
// the back button (Cancel) discards it untouched; «تم» / Done is the
// only write path and hands the text to the caller's `done` closure
// (which persists it as the identityBio draft). The live character
// counter against the 2000-char cap is the multiline item's own
// (maxLength with display: true), the same item the inline field
// used. Publishing is unchanged: the banner actions publish the
// saved draft.
private final class UrgramBioEditorArguments {
    let textUpdated: (String) -> Void

    init(textUpdated: @escaping (String) -> Void) {
        self.textUpdated = textUpdated
    }
}

private enum UrgramBioEditorEntry: ItemListNodeEntry {
    case input(String)

    var section: ItemListSectionId {
        return 0
    }

    var stableId: Int32 {
        return 0
    }

    static func <(lhs: UrgramBioEditorEntry, rhs: UrgramBioEditorEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! UrgramBioEditorArguments
        switch self {
        case let .input(text):
            return ItemListMultilineInputItem(presentationData: presentationData, text: text, placeholder: urgramText(presentationData, "Write your bio", "اكتب نبذتك"), maxLength: ItemListMultilineInputItemTextLimit(value: 2000, display: true), sectionId: self.section, style: .blocks, capitalization: true, autocorrection: true, minimalHeight: 160.0, textUpdated: { text in
                arguments.textUpdated(text)
            })
        }
    }
}

func urgramIdentityBioEditorController(context: AccountContext, initialText: String, done: @escaping (String) -> Void) -> ViewController {
    var dismissImpl: (() -> Void)?
    let textValue = Atomic<String>(value: initialText)
    let arguments = UrgramBioEditorArguments(textUpdated: { text in
        let _ = textValue.swap(text)
    })

    let signal = context.sharedContext.presentationData
    |> deliverOnMainQueue
    |> map { presentationData -> (ItemListControllerState, (ItemListNodeState, Any)) in
        var presentationData = presentationData
        let updatedTheme = presentationData.theme.withModalBlocksBackground()
        presentationData = presentationData.withUpdated(theme: updatedTheme)
        let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")

        let entries: [UrgramBioEditorEntry] = [.input(initialText)]
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(isArabic ? "نبذة" : "Bio"), leftNavigationButton: nil, rightNavigationButton: ItemListNavigationButton(content: .text(isArabic ? "تم" : "Done"), style: .bold, enabled: true, action: {
            done(textValue.with { $0 })
            dismissImpl?()
        }), backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks, animateChanges: false)

        return (controllerState, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    dismissImpl = { [weak controller] in
        controller?.dismiss()
    }
    return controller
}

// URGRAM (build 39): the identity editor has no screen of its own —
// the unified Urgram settings page renders its entries inline. This
// state object owns everything the standalone controller used to own;
// the page supplies the present closure.
final class UrgramIdentityInlineState {
    let state: UrgramIdentityEditorState
    let arguments: UrgramIdentityControllerArguments

    var versionSignal: Signal<Int, NoError> {
        return self.state.versionPromise.get()
    }

    func entries(settings: UrgramSettings, presentationData: ItemListPresentationData) -> [UrgramIdentityControllerEntry] {
        if let pickedBannerImage = self.state.pickedBannerImage {
            self.arguments.bannerPhotoSignal = urgramLocalBannerPhotoSignal(image: pickedBannerImage)
        } else {
            self.arguments.bannerPhotoSignal = self.state.publishedBannerPhotoSignal
        }
        return urgramIdentityControllerEntries(settings: settings, state: self.state, presentationData: presentationData)
    }

    init(context: AccountContext, present: @escaping (UIViewController) -> Void, push: @escaping (ViewController) -> Void) {
    let presentImpl: ((UIViewController) -> Void)? = present
    let pushImpl: ((ViewController) -> Void)? = push

    let initialSettings = UrgramSettingsStore.shared.current
    let state = UrgramIdentityEditorState(bio: initialSettings.identityBio)
    let ownerUserId = context.account.peerId.id._internalGetInt64Value()

    // The published-banner lookup: the newest valid record carrying a
    // photo (build 38: scan ALL records, not just the newest — a
    // text-only record on top must not hide the banner). Re-run after
    // every successful publish so the preview follows the registry.
    let refreshPublishedBanner: () -> Void = {
        state.disposable.set((urgramResolveRegistryPeerId(context: context)
        |> mapToSignal { registryPeerId -> Signal<(Message, TelegramMediaImage)?, NoError> in
            guard let registryPeerId = registryPeerId else {
                return .single(nil)
            }
            // URGRAM (build 47, A): the lookup is a READ — it goes
            // through join → search → leave so it finds the banner
            // from outside membership (see
            // urgramSearchValidRecordsForRead).
            return urgramSearchValidRecordsForRead(context: context, registryPeerId: registryPeerId, ownerUserId: ownerUserId)
            // URGRAM (build 43): bounded like every other registry
            // search — on timeout (or when the record is simply gone)
            // the lookup lands on nil and the editor falls back to the
            // «إضافة بنر» state instead of pointing the preview at a
            // dead message and drawing a gray box forever.
            // URGRAM (build 47): the bound rises 15s → 40s — the read
            // now joins first (15s) before its internally-bounded
            // search (20s).
            |> timeout(40.0, queue: Queue.concurrentDefaultQueue(), alternate: .single([]))
            |> map { records -> (Message, TelegramMediaImage)? in
                for message in records {
                    for media in message.media {
                        if let image = media as? TelegramMediaImage {
                            return (message, image)
                        }
                    }
                }
                return nil
            }
        }
        |> deliverOnMainQueue).start(next: { found in
            state.existingLookupDone = true
            if let (message, image) = found {
                state.hasExistingBanner = true
                state.publishedBannerKey = "\(message.id.id):\(image.imageId.id)"
                // URGRAM (build 45): raw-photo bitmap path — the
                // preview node renders the final bitmap itself; the
                // mediaGrid generator that drew this banner as a thin
                // strip over the placeholder colour is gone.
                state.publishedBannerPhotoSignal = urgramBannerPhotoSignal(engine: context.engine, messageId: message.id, image: image)
            } else {
                state.hasExistingBanner = false
                state.publishedBannerKey = nil
                state.publishedBannerPhotoSignal = nil
            }
            state.bump()
        }))
    }
    refreshPublishedBanner()

    // URGRAM (build 41): mirror the shared operation STATE into the
    // editor. The subscriptions live as long as this page opening; the
    // operations themselves are owned by UrgramIdentityOperations and
    // their keepers write the state whether or not any page is open —
    // so the status can never be stuck on «جارٍ العمل» again: whatever
    // state the chain reached is what a page reads, on open and live.
    state.publishState = UrgramIdentityOperations.shared.currentState(for: "publish")
    state.deleteState = UrgramIdentityOperations.shared.currentState(for: "delete")
    if state.publishState != .idle {
        state.lastOperationKind = "publish"
    } else if state.deleteState != .idle {
        state.lastOperationKind = "delete"
    }
    var previousPublishState = state.publishState
    var previousDeleteState = state.deleteState
    state.stateDisposable.set((combineLatest(queue: .mainQueue(),
        UrgramIdentityOperations.shared.stateSignal(for: "publish"),
        UrgramIdentityOperations.shared.stateSignal(for: "delete")
    )
    |> deliverOnMainQueue).start(next: { publishState, deleteState in
        var changed = false
        if publishState != previousPublishState {
            previousPublishState = publishState
            state.publishState = publishState
            state.lastOperationKind = "publish"
            changed = true
            if publishState == .succeeded {
                state.pickedBannerImage = nil
                state.pickedBanner = nil
                refreshPublishedBanner()
            }
        }
        if deleteState != previousDeleteState {
            previousDeleteState = deleteState
            state.deleteState = deleteState
            state.lastOperationKind = "delete"
            changed = true
            if deleteState == .succeeded {
                state.hasExistingBanner = false
                state.publishedBannerKey = nil
                state.publishedBannerPhotoSignal = nil
                state.pickedBannerImage = nil
                state.pickedBanner = nil
            }
        }
        if changed {
            state.bump()
        }
    }))

    // One publish entry point for all three banner/card actions: the
    // banner publish (newBanner set), Delete Banner (removeBanner —
    // a text-only record; the publish cleanup then deletes every old
    // photo record, so the banner is gone and bio/links survive), and
    // the card republish from the banner-preview tap (neither — the
    // existing banner is kept by reference).
    let startPublish: ((data: Data, dimensions: PixelDimensions)?, Bool) -> Void = { newBanner, removeBanner in
        state.localStatusText = nil
        let bio = state.bio
        UrgramSettingsStore.shared.update { settings in
            settings.identityBio = bio
        }
        let card = UrgramIdentityCard(bio: bio, links: UrgramSettingsStore.shared.current.identityLinks)
        let _ = urgramPublishIdentityShared(context: context, card: card, newBanner: newBanner, removeBanner: removeBanner)
    }

    let arguments = UrgramIdentityControllerArguments(
        bannerAction: {
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            var configuration = PHPickerConfiguration()
            configuration.filter = .images
            configuration.selectionLimit = 1
            let delegate = UrgramIdentityPhotoPickerDelegate()
            delegate.onPick = { image in
                urgramIdentityPhotoPickerDelegate = nil
                guard let image = image else {
                    return
                }
                // URGRAM (build 41): pick → preview-confirm → publish.
                // Nothing is uploaded from the picker directly.
                let confirm = UrgramBannerConfirmController(image: image, presentationData: ItemListPresentationData(presentationData), onPublish: {
                    guard let prepared = urgramPrepareBannerImage(image) else {
                        return
                    }
                    state.pickedBannerImage = image
                    state.pickedBanner = prepared
                    state.bannerPickGeneration += 1
                    state.bump()
                    startPublish(prepared, false)
                }, onCancel: {
                })
                presentImpl?(confirm)
            }
            urgramIdentityPhotoPickerDelegate = delegate
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = delegate
            presentImpl?(picker)
        },
        bannerPreviewAction: {
            // URGRAM (build 43): the single publish action for bio/link
            // edits — republish the full current card (this is what the
            // deleted «حفظ البطاقة» row used to trigger). A fresh pick
            // still in flight is re-sent as-is; otherwise the existing
            // banner is kept via the reuse path.
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let current = UrgramSettingsStore.shared.current
            if state.bio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && current.identityLinks.isEmpty && state.pickedBanner == nil && !state.hasExistingBanner {
                state.localStatusText = isArabic ? "أضف نبذة أو رابطًا أو صورة بنر أولًا." : "Add a bio, a link or a banner photo first."
                state.bump()
                return
            }
            startPublish(state.pickedBanner, false)
        },
        deleteBanner: {
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let alert = UIAlertController(title: isArabic ? "حذف البنر" : "Delete Banner", message: isArabic ? "سيُحذف البنر فقط — نبذتك وروابطك تبقى." : "Only the banner will be removed — your bio and links stay.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel))
            alert.addAction(UIAlertAction(title: isArabic ? "حذف" : "Delete", style: .destructive, handler: { _ in
                startPublish(nil, true)
            }))
            presentImpl?(alert)
        },
        openBioEditor: {
            // URGRAM (build 44): push the dedicated bio editor. Its
            // Done writes the draft back (state + persisted settings)
            // and bumps the page so the «نبذة» row's preview follows;
            // backing out of the editor discards the edit.
            pushImpl?(urgramIdentityBioEditorController(context: context, initialText: state.bio, done: { text in
                state.bio = text
                UrgramSettingsStore.shared.update { settings in
                    settings.identityBio = text
                }
                state.bump()
            }))
        },
        linkAction: { index in
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let links = UrgramSettingsStore.shared.current.identityLinks
            guard index < links.count else {
                return
            }
            let link = links[index]
            let sheet = UIAlertController(title: link.value, message: nil, preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(title: isArabic ? "تعديل" : "Edit", style: .default, handler: { _ in
                let alert = UIAlertController(title: UrgramIdentityRegistry.linkTitle(link.type, isArabic: isArabic), message: nil, preferredStyle: .alert)
                alert.addTextField(configurationHandler: { textField in
                    textField.text = link.value
                    textField.autocorrectionType = .no
                    textField.autocapitalizationType = .none
                })
                alert.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel))
                alert.addAction(UIAlertAction(title: isArabic ? "حفظ" : "Save", style: .default, handler: { _ in
                    let value = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !value.isEmpty {
                        UrgramSettingsStore.shared.update { settings in
                            if index < settings.identityLinks.count {
                                settings.identityLinks[index].value = value
                            }
                        }
                    }
                }))
                presentImpl?(alert)
            }))
            sheet.addAction(UIAlertAction(title: isArabic ? "حذف" : "Delete", style: .destructive, handler: { _ in
                UrgramSettingsStore.shared.update { settings in
                    if index < settings.identityLinks.count {
                        settings.identityLinks.remove(at: index)
                    }
                }
            }))
            sheet.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel))
            presentImpl?(sheet)
        },
        addLink: {
            let presentationData = context.sharedContext.currentPresentationData.with { $0 }
            let isArabic = presentationData.strings.primaryComponent.languageCode.hasPrefix("ar")
            let types: [(String, String)] = [
                ("instagram", "Instagram"),
                ("tiktok", "TikTok"),
                ("x", "X"),
                ("youtube", "YouTube"),
                ("web", isArabic ? "موقع ويب" : "Website"),
                ("custom", isArabic ? "رابط آخر" : "Other Link")
            ]
            let sheet = UIAlertController(title: isArabic ? "إضافة رابط" : "Add Link", message: nil, preferredStyle: .actionSheet)
            for (type, title) in types {
                sheet.addAction(UIAlertAction(title: title, style: .default, handler: { _ in
                    let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
                    alert.addTextField(configurationHandler: { textField in
                        textField.placeholder = (type == "web" || type == "custom") ? "https://" : (isArabic ? "اسم المستخدم" : "Username")
                        textField.autocorrectionType = .no
                        textField.autocapitalizationType = .none
                    })
                    alert.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel))
                    alert.addAction(UIAlertAction(title: isArabic ? "حفظ" : "Save", style: .default, handler: { _ in
                        let value = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if !value.isEmpty {
                            UrgramSettingsStore.shared.update { settings in
                                settings.identityLinks.append(UrgramIdentityLink(type: type, value: value))
                            }
                        }
                    }))
                    presentImpl?(alert)
                }))
            }
            sheet.addAction(UIAlertAction(title: presentationData.strings.Common_Cancel, style: .cancel))
            presentImpl?(sheet)
        }
    )

    self.state = state
    self.arguments = arguments
    }
}
