// GPL-3.0 · NearbyDuplexConnection / NearbySocketLifecycle.
// The read loop must stay live while either user is confirming a transfer.
import Foundation
import Network

@MainActor final class NearbyLink {
    typealias Message = NearbyPolicy.Message
    typealias Failure = NearbyFailurePolicy
    private typealias Pending = CheckedContinuation<Message,Error>
    let id = UUID()
    let connection:NWConnection
    let localPin:String
    private(set) var pin = ""
    private(set) var closed = false
    private(set) var failure:Failure?
    private var stage:Failure.Stage = .connect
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
    private func requireLive() throws {
        try Task.checkCancellation()
        if let failure { throw failure }
        if closed { throw CancellationError() }
    }
    private func networkFailure(_ error:NWError) -> Failure {
        if case .tls = error { return .init(stage:.handshake,reason:.encryption) }
        if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
            return .init(stage:stage,reason:.permission)
        }
        switch error {
        case .posix(let code):return .posix(code,stage:stage)
        case .dns:return .init(stage:stage,reason:.unreachable)
        default:return .init(stage:stage,reason:.unavailable)
        }
    }
    func open(expected:String?) async throws {
        try requireLive()
        guard opening == nil,pin.isEmpty else { throw Failure(stage:stage,reason:.busy) }
        // An accepted socket already has a peer. On an outbound NWConnection,
        // .preparing alone is not proof that the TCP connection succeeded.
        stage = expected == nil ? .handshake : .connect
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
                                  path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) else {
                                let denied = self.connection.currentPath?.unsatisfiedReason == .localNetworkDenied
                                self.close(because:denied ? .permission : .offline)
                                return
                            }
                            self.stage = .handshake
                            guard let pin = NearbyIdentity.remotePin(self.connection) else {
                                self.close(because:.encryption)
                                return
                            }
                            guard pin != self.localPin,expected == nil || expected == pin else {
                                self.close(because:.identity)
                                return
                            }
                            self.pin = pin
                            guard self.onOpen?(self) == true,!self.closed else {
                                self.close(because:.unavailable)
                                return
                            }
                            self.stage = .confirm
                            self.deadlines.removeValue(forKey:"")?.cancel()
                            let ready = self.opening
                            self.opening = nil
                            self.read(4,header:true)
                            ready?.resume()
                        case .failed(let error):self.finish(self.networkFailure(error))
                        case .cancelled:self.close()
                        case .waiting(let error):
                            let failure = self.networkFailure(error)
                            // A terminal wait before .ready must release the opening
                            // continuation and pin. Transient setup still has a deadline.
                            if self.opening == nil || failure.reason != .unavailable {
                                self.finish(failure)
                            }
                        default:break
                        }
                    }
                }
                connection.start(queue:.main)
            }
            try requireLive()
        } onCancel:{ Task { @MainActor [weak self] in self?.close() } }
    }
    private func deadline(_ key:String,seconds:Int) {
        deadlines[key]?.cancel()
        deadlines[key] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
            guard let self,!Task.isCancelled,!self.closed,self.deadlines[key] != nil,
                  key.isEmpty ? self.opening != nil : self.pending[key] != nil else { return }
            self.close(because:.timeout)
        }
    }
    func request(_ source:Message) async throws -> Message {
        try requireLive()
        guard opening == nil,!pin.isEmpty else { throw Failure(stage:stage,reason:.unavailable) }
        guard pending.count < 8 else { throw Failure(stage:.confirm,reason:.busy) }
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
            if let error {
                Task { @MainActor in
                    guard let self,!self.closed else { return }
                    self.finish(self.networkFailure(error))
                }
            }
        })
    }
    private func read(_ count:Int,header:Bool) {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength:count,maximumLength:count) { [weak self] data,_,ended,error in
            Task { @MainActor in
                guard let self,!self.closed else { return }
                if let error { self.finish(self.networkFailure(error)); return }
                guard let data,data.count == count else { self.close(because:.peerClosed); return }
                do {
                    if header {
                        let length = try Message.length(data)
                        if !ended { self.read(length,header:false) }
                    }
                    else {
                        let message:Message
                        do { message = try Message.read(data,from:self.pin) }
                        catch {
                            self.finish(.rejectedFrame(data,expectedID:String(self.pin.prefix(32)),version:3))
                            return
                        }
                        try self.accept(message)
                        if !ended { self.read(4,header:true) }
                    }
                    if ended { self.close(because:.peerClosed) }
                } catch let failure as Failure { self.finish(failure) }
                catch { self.close(because:.malformed) }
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
        guard readers.count < 4 else { throw Failure(stage:.confirm,reason:.busy) }
        guard readers[key] == nil,let onRequest else { throw Failure(stage:.confirm,reason:.malformed) }
        readers[key] = Task { @MainActor [weak self] in
            guard let self,!self.closed else { return }
            defer { self.readers[key] = nil }
            do {
                var reply = try await onRequest(self,message)
                guard !self.closed,!Task.isCancelled else { return }
                reply.requestId = ""
                reply.replyTo = key
                self.write(try reply.frame())
            } catch is CancellationError { self.close() }
            catch let error as Failure { self.finish(error) }
            catch let issue as NearbyPolicy.Issue {
                switch issue {
                case .invalid:self.close(because:.malformed)
                case .expired:self.close(because:.expired)
                case .unavailable:self.close(because:.unavailable)
                }
            } catch { self.finish(.classify(error,stage:.confirm)) }
        }
    }
    func close() { finish(nil) }
    func close(because reason:Failure.Reason) { finish(Failure(stage:stage,reason:reason)) }
    private func finish(_ cause:Failure?) {
        guard !closed else { return }
        // First close wins. Manual cancellation stays silent and a late
        // callback from this socket cannot affect its replacement.
        if let cause,cause.reason != .cancelled { failure = cause }
        let terminal:Error
        if let failure { terminal = failure } else { terminal = CancellationError() }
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
        start?.resume(throwing:terminal)
        for item in remaining.values { item.resume(throwing:terminal) }
        onClose?(self)
        onOpen = nil
        onClose = nil
        onRequest = nil
    }
}
