import Foundation
import os.log

@MainActor
class SMCReaderConnection {
    private var connection: NSXPCConnection?
    private let serviceName: String
    private let logger = Logger(
        subsystem: "com.dinanathdash.stasis",
        category: "SMCReaderConnection"
    )

    private var reconnectAttempts = 0
    private var reconnectTask: Task<Void, Never>?
    private var stabilityTask: Task<Void, Never>?
    private static let maxReconnectAttempts = 5
    private static let baseReconnectDelay: TimeInterval = 1.0
    /// A connection that survives this long counts as healthy and earns back the full backoff budget.
    private static let stableConnectionDuration: Duration = .seconds(60)

    init(serviceName: String) {
        self.serviceName = serviceName
    }

    func getHelper(errorHandler: @escaping @Sendable (Error) -> Void) -> HelperProtocol? {
        guard let connection else { return nil }
        return connection.remoteObjectProxyWithErrorHandler(errorHandler)
            as? HelperProtocol
    }

    /// Entry point for a deliberate (re)connect; restores the full reconnect budget.
    func connect() {
        reconnectAttempts = 0
        openConnection()
    }

    private func openConnection() {
        logger.info("Setting up XPC connection to \(self.serviceName)")
        if let previous = connection {
            previous.invalidationHandler = nil
            previous.interruptionHandler = nil
            previous.invalidate()
        }
        let newConnection = NSXPCConnection(serviceName: serviceName)
        newConnection.remoteObjectInterface = NSXPCInterface(
            with: HelperProtocol.self
        )

        newConnection.invalidationHandler = { [weak self, weak newConnection] in
            Task { @MainActor in
                guard let self, self.connection === newConnection else { return }
                self.logger.error("XPC connection invalidated")
                self.connection = nil
                self.stabilityTask?.cancel()
                self.scheduleReconnect()
            }
        }

        newConnection.interruptionHandler = { [weak self, weak newConnection] in
            Task { @MainActor in
                guard let self, self.connection === newConnection else { return }
                self.logger.warning("XPC connection interrupted")
                self.connection = nil
                self.stabilityTask?.cancel()
                self.scheduleReconnect()
            }
        }

        connection = newConnection
        newConnection.resume()
        logger.info("XPC connection resumed")

        stabilityTask?.cancel()
        stabilityTask = Task { [weak self] in
            try? await Task.sleep(for: Self.stableConnectionDuration)
            guard !Task.isCancelled, let self, self.connection === newConnection else { return }
            self.reconnectAttempts = 0
        }
    }

    private func scheduleReconnect() {
        guard reconnectTask == nil else { return }
        guard reconnectAttempts < Self.maxReconnectAttempts else {
            logger.error(
                "Exceeded max reconnect attempts (\(Self.maxReconnectAttempts)), giving up"
            )
            return
        }

        reconnectAttempts += 1
        let delay =
            Self.baseReconnectDelay * pow(2.0, Double(reconnectAttempts - 1))
        logger.info(
            "Scheduling reconnect attempt \(self.reconnectAttempts) in \(delay)s"
        )

        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.reconnectTask = nil
            self.openConnection()
        }
    }

    func disconnect() {
        logger.info("Disconnecting XPC connection")
        reconnectTask?.cancel()
        reconnectTask = nil
        stabilityTask?.cancel()
        stabilityTask = nil
        // Clear first so the invalidation handler's reconnect path sees no live connection to resurrect.
        let closing = connection
        connection = nil
        closing?.invalidationHandler = nil
        closing?.interruptionHandler = nil
        closing?.invalidate()
    }
}
