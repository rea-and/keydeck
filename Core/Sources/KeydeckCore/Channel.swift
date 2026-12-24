import Foundation
import Network

public enum KeydeckService {
    /// Encrypted connections from paired main Macs.
    public static let input = "_keydeck._tcp"
    /// Advertised only while a receiver accepts pairing requests.
    public static let pairing = "_keydeck-pair._tcp"
}

/// Sends and receives length-prefixed frames over one connection.
/// Safe to use from any thread. Handlers run on the channel's own queue.
public final class Channel: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case ready
        case closed(String?)
    }

    private let connection: NWConnection
    private let bodyLimit: Int
    private let queue = DispatchQueue(label: "keydeck.channel", qos: .userInteractive)
    // Only touched on `queue`.
    private var isClosed = false
    private var onState: (@Sendable (State) -> Void)?
    private var onFrame: (@Sendable (Data) -> Void)?

    public init(_ connection: NWConnection, bodyLimit: Int) {
        self.connection = connection
        self.bodyLimit = bodyLimit
    }

    public func start(onState: @escaping @Sendable (State) -> Void, onFrame: @escaping @Sendable (Data) -> Void) {
        queue.async { [self] in
            self.onState = onState
            self.onFrame = onFrame
            connection.stateUpdateHandler = { [weak self] in self?.handle($0) }
            connection.start(queue: queue)
        }
    }

    /// `completion` runs once the network stack has taken the data, which paces large transfers.
    public func send(_ body: Data, completion: (@Sendable () -> Void)? = nil) {
        connection.send(content: Frame.wrap(body), completion: .contentProcessed { error in
            if error == nil { completion?() }
        })
    }

    /// Delivers what was already sent, then closes.
    public func close(reason: String? = nil) {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [self] _ in queue.async { self.finish(reason) } })
        queue.asyncAfter(deadline: .now() + 0.5) { self.finish(reason) }
    }

    public func cancel(reason: String? = nil) {
        queue.async { self.finish(reason) }
    }

    private func finish(_ reason: String?) {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
        onState?(.closed(reason))
        // The handlers may hold their owner; let go of them.
        onState = nil
        onFrame = nil
    }

    private func handle(_ state: NWConnection.State) {
        guard !isClosed else { return }
        switch state {
        case .ready:
            onState?(.ready)
            receiveFrame()
        case .failed(let error), .waiting(let error):
            finish(error.localizedDescription)
        case .cancelled:
            finish(nil)
        default:
            break
        }
    }

    private func receiveFrame() {
        receive(Frame.headerLength) { [self] header in
            guard let length = Frame.bodyLength(header: header, limit: bodyLimit) else {
                return finish("Received a malformed message")
            }
            receive(length) { [self] body in
                onFrame?(body)
                receiveFrame()
            }
        }
    }

    private func receive(_ length: Int, then next: @escaping @Sendable (Data) -> Void) {
        guard !isClosed else { return }
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            if let data, data.count == length {
                next(data)
            } else {
                self?.finish(error?.localizedDescription ?? "The other Mac disconnected")
            }
        }
    }
}

/// An encrypted connection to a paired Mac.
public final class Peer: Sendable {
    /// Small enough that a clipboard image never holds up mouse movement for long.
    static let chunkSize = 64 * 1024

    private let channel: Channel
    private let latestTransfer = Locked(UInt32(0))

    public init(_ connection: NWConnection) {
        channel = Channel(connection, bodyLimit: 1 << 20)
    }

    public func start(onState: @escaping @Sendable (Channel.State) -> Void,
                      onMessage: @escaping @Sendable (Message) -> Void) {
        channel.start(onState: onState) { [weak channel] body in
            guard let message = try? Frame.decode(body) else {
                channel?.cancel(reason: "Received a message this version does not understand")
                return
            }
            onMessage(message)
        }
    }

    public func send(_ message: Message) {
        guard let body = try? Frame.encode(message) else { return }
        channel.send(body)
    }

    /// Sends in chunks, so input can be interleaved. A newer clipboard replaces one still being sent.
    public func send(_ content: ClipboardContent) {
        guard let data = content.encoded() else { return }
        let id = latestTransfer.withLock { id in
            id &+= 1
            return id
        }
        send(.clipboardStart(ClipboardTransfer(id: id, size: data.count)))
        sendChunk(of: data, at: 0, transfer: id)
    }

    public func close() { channel.close() }
    public func cancel(reason: String? = nil) { channel.cancel(reason: reason) }

    private func sendChunk(of data: Data, at offset: Int, transfer: UInt32) {
        guard offset < data.count, latestTransfer.withLock({ $0 }) == transfer else { return }
        let end = min(offset + Self.chunkSize, data.count)
        let chunk = ClipboardAssembler.chunk(data[data.startIndex + offset ..< data.startIndex + end], transfer: transfer)
        guard let body = try? Frame.encode(.clipboardChunk(chunk)) else { return }
        channel.send(body) { [weak self] in
            self?.sendChunk(of: data, at: end, transfer: transfer)
        }
    }
}
