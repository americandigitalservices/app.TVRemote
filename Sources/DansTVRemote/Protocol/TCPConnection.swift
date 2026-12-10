import Foundation
import Network

/// Clean async/await TCP socket built on Apple's Network.framework.
final class TCPConnection: @unchecked Sendable {
    let host: String
    let port: UInt16

    private let connection: NWConnection?
    private let queue: DispatchQueue
    private var onData: ((Data) -> Void)?
    private var onClosed: ((Error?) -> Void)?
    private var isReceiving = false
    private var didNotifyClosed = false

    var localIP: String {
        if let local = connection?.currentPath?.localEndpoint,
           case .hostPort(let h, _) = local {
            return "\(h)".components(separatedBy: "%").first ?? "127.0.0.1"
        }
        return "127.0.0.1"
    }

    init(host: String, port: UInt16, label: String = "tcp") {
        self.host = host
        self.port = port
        self.queue = DispatchQueue(label: "com.danstvremote.\(label).\(UUID().uuidString)")
        if let nwPort = NWEndpoint.Port(rawValue: port) {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            self.connection = NWConnection(
                host: NWEndpoint.Host(host),
                port: nwPort,
                using: params
            )
        } else {
            self.connection = nil
        }
    }

    func setHandlers(onData: @escaping (Data) -> Void, onClosed: @escaping (Error?) -> Void) {
        queue.sync {
            self.onData = onData
            self.onClosed = onClosed
        }
    }

    func connect(timeoutSeconds: TimeInterval = 5.0) async throws {
        guard let connection else {
            throw HAPError.protocolError("Invalid port \(port) for \(host)")
        }

        final class OnceFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func tryAcquire() -> Bool {
                lock.withLock {
                    guard !done else { return false }
                    done = true
                    return true
                }
            }
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            let finish: @Sendable (Result<Void, Error>) -> Void = { result in
                if once.tryAcquire() {
                    cont.resume(with: result)
                }
            }

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler { [weak self] in
                connection.cancel()
                finish(.failure(HAPError.protocolError("Connection timed out to \(self?.host ?? ""):\(self?.port ?? 0)")))
            }
            timer.resume()

            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    timer.cancel()
                    finish(.success(()))
                    self?.startReceiveLoop()
                case .failed(let error):
                    timer.cancel()
                    finish(.failure(error))
                    self?.notifyClosedOnce(error)
                case .cancelled:
                    timer.cancel()
                    finish(.failure(HAPError.protocolError("Connection cancelled")))
                    self?.notifyClosedOnce(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ data: Data) async throws {
        guard let connection else {
            throw HAPError.protocolError("Socket not initialized")
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            })
        }
    }

    func sendFireAndForget(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    func close() {
        connection?.cancel()
    }

    private func notifyClosedOnce(_ error: Error?) {
        // Always invoked on `queue`
        guard !didNotifyClosed else { return }
        didNotifyClosed = true
        onClosed?(error)
    }

    private func startReceiveLoop() {
        guard !isReceiving else { return }
        isReceiving = true
        receiveNext()
    }

    private func receiveNext() {
        guard let connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.onData?(data)
            }
            if let error {
                self.notifyClosedOnce(error)
                return
            }
            if isComplete {
                self.notifyClosedOnce(nil)
                return
            }
            self.receiveNext()
        }
    }
}
