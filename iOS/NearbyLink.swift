// GPL-3.0 · NearbyDuplexConnection / NearbySocketLifecycle.
// The read loop must stay live while either user is confirming a transfer.
import Foundation
import Network

@MainActor final class NearbyLink {
    typealias Message = NearbyPolicy.Message
    private typealias Pending = CheckedContinuation<Message,Error>
    let id = UUID()
    let connection:NWConnection
    let localPin:String
    private(set) var pin = ""
    private(set) var closed = false
    var authorized = false
    var enrollment:NearbyPolicy.Peer?
    var onOpen:((NearbyLink)->Bool)?
    var onRequest:((NearbyLink,Message) async throws -> Message)?
    var onClose:((NearbyLink)->Void)?
    private var opening:CheckedContinuation<Void,Error>?
    private var pending = [String:Pending]()
    private var deadlines = [String:Task<Void,Never>]()
    private var readers = [String:Task<Void,Never>]()
    init(_ connection:NWConnection,local:String) {
        self.connection = connection
        localPin = local
    }
    func open(expected:String?) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
                guard !closed,!Task.isCancelled else { continuation.resume(throwing:CancellationError()); return }
                opening = continuation
                deadline("",seconds:10)
                connection.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self,!self.closed else { return }
                        switch state {
                        case .ready:
                            guard self.opening != nil else { return }
                            guard let path = self.connection.currentPath,path.status == .satisfied,
                                  path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet),
                                  let pin = NearbyIdentity.remotePin(self.connection),pin != self.localPin,
                                  expected == nil || expected == pin else { self.close(); return }
                            self.pin = pin
                            guard self.onOpen?(self) == true else { self.close(); return }
                            self.deadlines.removeValue(forKey:"")?.cancel()
                            let ready = self.opening
                            self.opening = nil
                            self.read(4,header:true)
                            ready?.resume()
                        case .failed,.cancelled:self.close()
                        case .waiting:if self.opening == nil { self.close() }
                        default:break
                        }
                    }
                }
                connection.start(queue:.main)
            }
        } onCancel:{ Task { @MainActor [weak self] in self?.close() } }
    }
    private func deadline(_ key:String,seconds:Int) {
        deadlines[key]?.cancel()
        deadlines[key] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
            self?.close()
        }
    }
    func request(_ source:Message) async throws -> Message {
        guard !closed,opening == nil,!pin.isEmpty,pending.count < 8 else { throw NearbyPolicy.Issue.unavailable }
        let key = NearbyPolicy.token()
        var value = source
        value.requestId = key
        value.replyTo = ""
        let frame = try value.frame()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wait:Pending) in
                guard !closed,!Task.isCancelled,pending[key] == nil else { wait.resume(throwing:CancellationError()); return }
                pending[key] = wait
                deadline(key,seconds:60)
                write(frame)
            }
        } onCancel:{ Task { @MainActor [weak self] in
            guard let self,self.pending[key] != nil else { return }
            self.close()
        } }
    }
    private func write(_ frame:Data) {
        connection.send(content:frame,completion:.contentProcessed { [weak self] error in
            if error != nil { Task { @MainActor in self?.close() } }
        })
    }
    private func read(_ count:Int,header:Bool) {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength:count,maximumLength:count) { [weak self] data,_,ended,error in
            Task { @MainActor in
                guard let self,!self.closed else { return }
                guard error == nil,let data,data.count == count else { self.close(); return }
                do {
                    if header { self.read(try Message.length(data),header:false) }
                    else {
                        try self.accept(Message.read(data,from:self.pin))
                        self.read(4,header:true)
                    }
                    if ended { self.close() }
                } catch { self.close() }
            }
        }
    }
    private func accept(_ message:Message) throws {
        if !message.replyTo.isEmpty {
            let key = message.replyTo
            deadlines.removeValue(forKey:key)?.cancel()
            pending.removeValue(forKey:key)?.resume(returning:message)
            return
        }
        let key = message.requestId
        guard readers.count < 4,readers[key] == nil,let onRequest else { throw NearbyPolicy.Issue.invalid }
        readers[key] = Task { @MainActor [weak self] in
            guard let self,!self.closed else { return }
            defer { self.readers[key] = nil }
            do {
                var reply = try await onRequest(self,message)
                guard !self.closed,!Task.isCancelled else { return }
                reply.requestId = ""
                reply.replyTo = key
                self.write(try reply.frame())
            } catch { self.close() }
        }
    }
    func close() {
        guard !closed else { return }
        closed = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        for item in deadlines.values { item.cancel() }
        for item in readers.values { item.cancel() }
        deadlines.removeAll()
        readers.removeAll()
        let start = opening,remaining = pending
        opening = nil
        pending.removeAll()
        start?.resume(throwing:NearbyPolicy.Issue.unavailable)
        for item in remaining.values { item.resume(throwing:NearbyPolicy.Issue.unavailable) }
        onClose?(self)
        onOpen = nil
        onClose = nil
        onRequest = nil
    }
}
