// GPL-3.0 · BpxLifecycle. No dispatch on preview or on installation while disabled.
import Foundation

@MainActor enum BpxLifecycleHost {
    private struct Delivery {
        let id:UUID
        let job:Task<Void,Never>
    }
    private static var active:[String:Delivery] = [:]
    private static var sequence:[String:Int] = [:]
    private static var failures:[String:Int] = [:]
    private static var lastOwner:HistoryScope?
    private static var paused = false

    private static func canDeliver(_ owner:HistoryScope,_ library:Library) -> Bool {
        owner.accepts(library.historyScope,loggedIn:library.account?.id) &&
            !library.privacy.locked && !UserDefaults.standard.bool(forKey:"privateMode")
    }
    static func hostChanged(library:Library) {
        let owner = library.historyScope
        let blocked = !canDeliver(owner,library)
        let account = owner != lastOwner
        guard account || paused != blocked else { return }
        lastOwner = owner
        paused = blocked
        active.values.forEach { $0.job.cancel() }
        active.removeAll()
        failures.removeAll()
        if account { sequence.removeAll() }
        guard !blocked else { return }
        for script in BpxLocalTrackStore.enabled {
            schedule(script,event:account ? "accountChanged" : "resumed",library:library)
        }
    }
    static func changed(_ script:BpxLocalTrack,event:String?,library:Library) {
        active.removeValue(forKey:script.id)?.job.cancel()
        failures.removeValue(forKey:script.id)
        guard let event else { return }
        schedule(script,event:event,library:library)
    }
    private static func schedule(_ script:BpxLocalTrack,event:String,library:Library) {
        let owner = library.historyScope
        let key = script.id,revision = BpxLocalTrackStore.revision
        guard canDeliver(owner,library),script.lifecycleEvents.contains(event),
              failures[key,default:0] < 3 else { return }
        let next = sequence[key,default:0] + 1
        sequence[key] = next
        let ticket = UUID()
        let task = Task { @MainActor [weak library] in
            func owned() -> HistoryScope? {
                guard let library,!Task.isCancelled,active[key]?.id == ticket,
                      canDeliver(owner,library),BpxLocalTrackStore.revision == revision else { return nil }
                return owner
            }
            defer { if active[key]?.id == ticket { active[key] = nil } }
            guard owned() != nil else { return }
            do {
                _ = try await ScriptRuntime.offlinePlayerTrack(script,mount:.lifecycle,input:[:],
                    budget:2,event:(name:event,sequence:next),owner:owned)
                if owned() != nil { failures.removeValue(forKey:key) }
            } catch is CancellationError {
            } catch {
                if owned() != nil { failures[key,default:0] += 1 }
            }
        }
        active[key] = Delivery(id:ticket,job:task)
    }
}
