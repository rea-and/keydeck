import KeydeckCore
import Network

/// A Mac running Keydeck, found on the local network.
struct FoundMac: Equatable, Identifiable {
    var id: MacID
    var name: String
    var endpoint: NWEndpoint
}

/// Watches the local network for one kind of Keydeck service.
@MainActor
final class Discovery {
    private let type: String
    private let onChange: ([FoundMac]) -> Void
    private let onProblem: (String?) -> Void
    private var browser: NWBrowser?

    init(_ type: String, onChange: @escaping ([FoundMac]) -> Void, onProblem: @escaping (String?) -> Void = { _ in }) {
        self.type = type
        self.onChange = onChange
        self.onProblem = onProblem
        start()
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    private func start() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.onChange(Self.macs(in: results)) }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .ready: self.onProblem(nil)
                case .waiting(let error): self.onProblem(error.localizedDescription)
                case .failed(let error):
                    self.onProblem(error.localizedDescription)
                    browser.cancel()
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(2))
                        if self?.browser === browser { self?.start() }
                    }
                default: break
                }
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    private static func macs(in results: Set<NWBrowser.Result>) -> [FoundMac] {
        results.compactMap { result in
            guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                  let id = record["id"].flatMap(MacID.init) else { return nil }
            return FoundMac(id: id, name: name, endpoint: result.endpoint)
        }.sorted { $0.name < $1.name }
    }
}

/// Announces this Mac on the local network and accepts connections, restarting after failures.
@MainActor
final class Announcement {
    private let type: String
    private let device: PairingHandshake.Device
    private let parameters: () -> NWParameters
    private let onConnection: (NWConnection) -> Void
    private let onProblem: (String?) -> Void
    private var listener: NWListener?

    init(_ type: String, device: PairingHandshake.Device, parameters: @escaping () -> NWParameters,
         onConnection: @escaping (NWConnection) -> Void, onProblem: @escaping (String?) -> Void = { _ in }) {
        self.type = type
        self.device = device
        self.parameters = parameters
        self.onConnection = onConnection
        self.onProblem = onProblem
        start()
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func start() {
        guard let listener = try? NWListener(using: parameters()) else { return retry(after: nil) }
        listener.service = NWListener.Service(name: device.name, type: type,
                                              txtRecord: NWTXTRecord(["id": device.id.uuidString]))
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.onConnection(connection) }
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready: self.onProblem(nil)
                case .waiting(let error): self.onProblem(error.localizedDescription)
                case .failed(let error):
                    self.onProblem(error.localizedDescription)
                    listener.cancel()
                    self.retry(after: listener)
                default: break
                }
            }
        }
        self.listener = listener
        listener.start(queue: .main)
    }

    private func retry(after failed: NWListener?) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if let self, self.listener === failed { self.start() }
        }
    }
}
