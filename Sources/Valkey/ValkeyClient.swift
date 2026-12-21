//
// This source file is part of the valkey-swift project
// Copyright (c) 2025-2026 the valkey-swift project authors
//
// See LICENSE.txt for license information
// SPDX-License-Identifier: Apache-2.0
//

import AsyncAlgorithms
import Logging
import NIOCore
import NIOPosix
import NIOSSL
import NIOTransportServices
import Synchronization
import _ValkeyConnectionPool

#if ServiceLifecycleSupport
import ServiceLifecycle
#endif

/// A client that connects to a Valkey server.
///
/// `ValkeyClient` supports TLS using both NIOSSL and the Network framework.
@available(valkeySwift 1.0, *)
public final class ValkeyClient: Sendable {
    @usableFromInline
    typealias StateMachine = ValkeyClientStateMachine<ValkeyNodeClient, ValkeyNodeClientFactory, AsyncStream<Void>.Continuation>

    let nodeClientFactory: ValkeyNodeClientFactory
    /// single node
    @usableFromInline
    let stateMachine: Mutex<StateMachine>
    /// configuration
    @usableFromInline
    var configuration: ValkeyClientConfiguration { self.nodeClientFactory.configuration }
    @usableFromInline
    let clock = ContinuousClock()
    /// EventLoopGroup to use
    var eventLoopGroup: any EventLoopGroup { self.nodeClientFactory.eventLoopGroup }
    /// Logger
    let logger: Logger
    /// running atomic
    let runningAtomic: Atomic<Bool>

    #if MetricsSupport
    /// Metric handles created from the configured factory, or `nil` when metrics are disabled
    @usableFromInline
    let valkeyMetrics: ValkeyMetrics?
    #endif

    enum RunAction: Sendable {
        case runNodeClient(ValkeyNodeClient)
        case runTimer(ValkeyTimer)
        case runRole
        case runSentinelClient(ValkeySentinelClient)
        case processSentinelUpdates(AsyncStream<ValkeyNodeIDs<ValkeyServerAddress>>)
    }

    let actionStream: AsyncStream<RunAction>
    let actionStreamContinuation: AsyncStream<RunAction>.Continuation

    /// Creates a new Valkey client
    ///
    /// - Parameters:
    ///   - address: Valkey database address
    ///   - configuration: Valkey client configuration
    ///   - eventLoopGroup: EventLoopGroup to run the client on
    ///   - logger: Logger to use for the client. Defaults to the task-local logger.
    public convenience init(
        _ address: ValkeyServerAddress,
        configuration: ValkeyClientConfiguration = .init(),
        eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
        logger: Logger = .current
    ) {
        self.init(
            address,
            connectionIDGenerator: ConnectionIDGenerator(),
            connectionFactory: ValkeyConnectionFactory(configuration: configuration),
            eventLoopGroup: eventLoopGroup,
            logger: logger
        )
    }

    package convenience init(
        _ address: ValkeyServerAddress,
        customHandler: @escaping @Sendable (ValkeyServerAddress, any EventLoop) async throws -> any Channel,
        configuration: ValkeyClientConfiguration = .init(),
        eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
        logger: Logger
    ) {
        self.init(
            address,
            connectionIDGenerator: ConnectionIDGenerator(),
            connectionFactory: ValkeyConnectionFactory(
                configuration: configuration,
                customHandler: customHandler
            ),
            eventLoopGroup: eventLoopGroup,
            logger: logger
        )
    }

    /// Creates a new Valkey client connecting to Valkey Sentinel
    ///
    /// - Parameters:
    ///   - primaryName: Sentinel primary name
    ///   - sentinelNodeDiscovery: Node discovery for sentinel nodes
    ///   - clientConfiguration: Valkey client configuration
    ///   - sentinelConfiguration: Valkey sentinel client configuration
    ///   - eventLoopGroup: EventLoopGroup to run WebSocket client on
    ///   - logger: Logger
    public convenience init(
        primaryName: String,
        sentinelNodeDiscovery: any ValkeyNodeDiscovery,
        clientConfiguration: ValkeyClientConfiguration = .init(),
        sentinelConfiguration: ValkeySentinelClientConfiguration = .init(),
        eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
        logger: Logger
    ) {
        let sentinelClient = ValkeySentinelClient(
            primaryName: primaryName,
            nodeDiscovery: sentinelNodeDiscovery,
            configuration: sentinelConfiguration,
            eventLoopGroup: eventLoopGroup,
            logger: logger
        )
        let sentinelUpdates = AsyncStream.makeStream(of: ValkeyNodeIDs<ValkeyServerAddress>.self)
        let connectionFactory = ValkeyConnectionFactory(
            configuration: clientConfiguration,
            sentinelClient: sentinelClient,
            sentinelUpdatesContinuation: sentinelUpdates.continuation
        )
        self.init(
            .sentinelPrimary,
            connectionIDGenerator: ConnectionIDGenerator(),
            connectionFactory: connectionFactory,
            eventLoopGroup: eventLoopGroup,
            logger: logger
        )
        self.queueAction(.runSentinelClient(sentinelClient))
        self.queueAction(.processSentinelUpdates(sentinelUpdates.stream))
    }

    package convenience init(
        primaryName: String,
        sentinelNodeDiscovery: any ValkeyNodeDiscovery,
        customHandler: @escaping @Sendable (ValkeyServerAddress, any EventLoop) async throws -> any Channel,
        clientConfiguration: ValkeyClientConfiguration = .init(),
        sentinelConfiguration: ValkeySentinelClientConfiguration = .init(),
        eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton,
        logger: Logger
    ) {
        let sentinelClient = ValkeySentinelClient(
            primaryName: primaryName,
            nodeDiscovery: sentinelNodeDiscovery,
            customHandler: customHandler,
            configuration: sentinelConfiguration,
            eventLoopGroup: eventLoopGroup,
            logger: logger
        )
        let sentinelUpdates = AsyncStream.makeStream(of: ValkeyNodeIDs<ValkeyServerAddress>.self)
        let connectionFactory = ValkeyConnectionFactory(
            configuration: clientConfiguration,
            sentinelClient: sentinelClient,
            sentinelUpdatesContinuation: sentinelUpdates.continuation,
            customHandler: customHandler
        )
        self.init(
            .sentinelPrimary,
            connectionIDGenerator: ConnectionIDGenerator(),
            connectionFactory: connectionFactory,
            eventLoopGroup: eventLoopGroup,
            logger: logger
        )
        self.queueAction(.runSentinelClient(sentinelClient))
        self.queueAction(.processSentinelUpdates(sentinelUpdates.stream))
    }

    package init(
        _ address: ValkeyServerAddress,
        connectionIDGenerator: ConnectionIDGenerator,
        connectionFactory: ValkeyConnectionFactory,
        eventLoopGroup: any EventLoopGroup,
        logger: Logger
    ) {
        self.nodeClientFactory = ValkeyNodeClientFactory(
            logger: logger,
            configuration: connectionFactory.configuration,
            connectionFactory: connectionFactory,
            eventLoopGroup: eventLoopGroup
        )
        self.logger = logger
        self.runningAtomic = .init(false)
        #if MetricsSupport
        self.valkeyMetrics = ValkeyMetrics(
            configuration: connectionFactory.configuration.metrics,
            databaseNumber: connectionFactory.configuration.databaseNumber
        )
        #endif
        self.stateMachine = .init(.init(poolFactory: self.nodeClientFactory, configuration: connectionFactory.configuration))
        (self.actionStream, self.actionStreamContinuation) = AsyncStream.makeStream(of: RunAction.self)
        self.setPrimary(address)
    }
}

@available(valkeySwift 1.0, *)
extension ValkeyClient {
    /// Run ValkeyClient connection pool
    public func run() async {
        let atomicOp = self.runningAtomic.compareExchange(expected: false, desired: true, ordering: .relaxed)
        precondition(!atomicOp.original, "ValkeyClient.run() should just be called once!")
        #if ServiceLifecycleSupport
        await cancelWhenGracefulShutdown {
            await self._withTaskGroup()
        }
        #else
        await self._withTaskGroup()
        #endif
    }

    private func _withTaskGroup() async {
        /// Run discarding task group running actions
        await withDiscardingTaskGroup { group in
            for await action in self.actionStream {
                group.addTask {
                    await self.runAction(action)
                }
            }
        }
    }

    /// Get connection from connection pool and run operation using connection
    ///
    /// Commands run via the supplied `withConnection` do not emit metrics
    ///
    /// - Parameters:
    ///   - readOnly: Are operations in closure are read only
    ///   - operation: Closure handling Valkey connection
    /// - Returns: Value returned by closure
    @inlinable
    public func withConnection<Value>(
        readOnly: Bool = false,
        operation: (ValkeyConnection) async throws -> sending Value
    ) async throws -> Value {
        let node = self.getNode(readOnly: readOnly)
        return try await node.withConnection(operation: operation)
    }

    @inlinable
    func getNode(readOnly: Bool) -> ValkeyNodeClient {
        let selection =
            if readOnly {
                self.configuration.readOnlyCommandNodeSelection.nodeSelection
            } else {
                ValkeyNodeSelection.primary
            }
        return self.stateMachine.withLock { $0.getNode(selection) }
    }
}

// MARK: Actions

@available(valkeySwift 1.0, *)
extension ValkeyClient {
    func queueAction(_ action: RunAction) {
        self.actionStreamContinuation.yield(action)
    }

    private func runAction(_ action: RunAction) async {
        switch action {
        case .runNodeClient(let nodeClient):
            await nodeClient.run()

        case .runRole:
            await runRoleAction()

        case .runTimer(let timer):
            await runTimerAction(timer)

        case .runSentinelClient(let sentinelClient):
            await sentinelClient.run()

        case .processSentinelUpdates(let stream):
            await processSentinelUpdates(stream)
        }
    }

    /// Run ROLE command and update topology based on results
    private func runRoleAction() async {
        var topology: StateMachine.TopologyUpdateInput
        let nodeClient = self.getNode(readOnly: false)
        do {
            let role = try await nodeClient.execute(ROLE())
            switch role {
            case .primary(let primaryState):
                let replicas = primaryState.replicas.map { ValkeyServerAddress.hostname($0.ip, port: $0.port) }
                // add nodes primary found
                let action = self.stateMachine.withLock { $0.addNewReplicaNodesFromRefresh(replicas) }
                for replicaClient in action.clientsToRun {
                    self.queueAction(.runNodeClient(replicaClient))
                }
                // verify all replicas are replicas
                let verifiedReplicas = await self.verifyReplicas(action.replicaClients).map(\.serverAddress)

                topology = .primary(replicas: verifiedReplicas)
                self.logger.debug("Found replicas \(verifiedReplicas)")

            case .replica(let replica):
                if !self.configuration.connectingToReplica {
                    let primary = ValkeyServerAddress.hostname(replica.primaryIP, port: replica.primaryPort)
                    topology = .replica(primary: primary)
                    self.logger.debug("Redirect to primary \(primary)")
                } else {
                    topology = .primary(replicas: [])
                }
                break
            case .sentinel:
                // ValkeyClient is connected to a sentinel, don't attempt to find replicas
                topology = .primary(replicas: [])
            }

            let action = self.stateMachine.withLock { $0.topologyRefreshSucceeded(topology) }
            for node in action.updateActions.clientsToRun {
                self.queueAction(.runNodeClient(node))
            }
            for node in action.updateActions.clientsToShutdown {
                node.triggerGracefulShutdown()
            }
            switch action.nextAction {
            case .refreshTopology:
                self.queueAction(.runRole)
            case .startTimer(let timer):
                self.queueAction(.runTimer(timer))
            case .doNothing:
                break
            }
        } catch {
            let action = self.stateMachine.withLock { $0.topologyRefreshFailed() }
            if let timer = action.retryTimer {
                self.queueAction(.runTimer(timer))
            }
        }
    }

    private func processSentinelUpdates(_ stream: AsyncStream<ValkeyNodeIDs<ValkeyServerAddress>>) async {
        for try await nodes in stream {
            // add nodes primary found
            let action = self.stateMachine.withLock { $0.addNewReplicaNodes(nodes.replicas) }
            for replicaClient in action.clientsToRun {
                self.queueAction(.runNodeClient(replicaClient))
            }
            // verify all replicas are replicas
            let verifiedReplicas = await self.verifyReplicas(action.replicaClients).map(\.serverAddress)

            let updateAction = self.stateMachine.withLock { $0.topologyUpdate(.primary(replicas: verifiedReplicas)) }
            guard let updateActions = updateAction.updates else { continue }
            for node in updateActions.clientsToRun {
                self.queueAction(.runNodeClient(node))
            }
            for node in updateActions.clientsToShutdown {
                node.triggerGracefulShutdown()
            }
            self.logger.debug("Sentinel replicas found \(verifiedReplicas)")
        }
    }

    /// Run timer action
    ///
    /// Run timer task that triggers timer after specified time, register timer cancellation token with
    /// state machine and run second task waiting on cancellation token. Wait for one of these tasks to
    /// finish and cancel the other
    private func runTimerAction(_ timer: ValkeyTimer) async {
        await withTaskGroup(of: Void.self) { taskGroup in
            taskGroup.addTask {
                do {
                    try await self.clock.sleep(for: timer.duration)
                    // timer has hit
                    let timerFiredAction = self.stateMachine.withLock {
                        $0.timerFired(timer)
                    }
                    self.runTimerFiredAction(timerFiredAction)
                } catch {
                    // do nothing
                }
            }

            let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
            taskGroup.addTask {
                var iterator = stream.makeAsyncIterator()
                await iterator.next()
            }

            let action = self.stateMachine.withLock {
                $0.registerTimerCancellationToken(continuation, for: timer)
            }
            switch action {
            case .cancelTimer(let token):
                token.finish()
            case .doNothing:
                break
            }

            await taskGroup.next()
            taskGroup.cancelAll()
        }
    }

    private func runTimerFiredAction(_ action: StateMachine.TimerFiredAction) {
        switch action {
        case .runRole:
            self.queueAction(.runRole)

        case .doNothing:
            break
        }
    }

    private func verifyReplicas(_ replicas: [ValkeyNodeClient]) async -> [ValkeyNodeClient] {
        await withTaskGroup(of: ValkeyNodeClient?.self) { group in
            for replica in replicas {
                group.addTask {
                    do {
                        let role = try await replica.execute(ROLE())
                        guard case .replica(_) = role else {
                            return nil
                        }
                        return replica
                    } catch {
                        print(error)
                        return nil
                    }
                }
            }
            var replicas: [ValkeyNodeClient] = []
            for await replica in group.compacted() {
                replicas.append(replica)
            }
            return replicas
        }
    }
}

// MARK: ValkeyClientProtocol methods

/// Extend ValkeyClient so we can call commands directly from it
@available(valkeySwift 1.0, *)
extension ValkeyClient: ValkeyClientProtocol {
    /// Send command to Valkey connection from connection pool
    /// - Parameter command: Valkey command
    /// - Returns: Response from Valkey command
    @inlinable
    public func execute<Command: ValkeyCommand>(_ command: Command) async throws(ValkeyClientError) -> Command.Response {
        #if MetricsSupport
        let metricsStart = self.valkeyMetrics?.startTiming()
        var metricsError: ValkeyClientError?
        defer { self.valkeyMetrics?.record(Command.name, start: metricsStart, error: metricsError) }
        #endif
        var attempt = 0
        repeat {
            do {
                return try await self.withConnection(readOnly: command.isReadOnly) { connection in
                    try await connection.execute(command)
                }
            } catch let error as ValkeyClientError {
                switch self.getRetryAction(from: error) {
                case .redirect(let redirectError):
                    guard let wait = self.configuration.retryParameters.calculateWaitTime(attempt: attempt) else {
                        #if MetricsSupport
                        metricsError = error
                        #endif
                        throw error
                    }
                    try? await Task.sleep(for: wait)
                    attempt += 1
                    self.setPrimary(redirectError.address)
                case .tryAgain:
                    guard let wait = self.configuration.retryParameters.calculateWaitTime(attempt: attempt) else {
                        #if MetricsSupport
                        metricsError = error
                        #endif
                        throw error
                    }
                    try? await Task.sleep(for: wait)
                    attempt += 1

                case .dontRetry:
                    #if MetricsSupport
                    metricsError = error
                    #endif
                    throw error
                }
            } catch {
                #if MetricsSupport
                metricsError = ValkeyClientError(.unrecognisedError, error: error)
                #endif
                throw ValkeyClientError(.unrecognisedError, error: error)
            }
        } while !Task.isCancelled
        #if MetricsSupport
        metricsError = ValkeyClientError(.cancelled)
        #endif
        throw ValkeyClientError(.cancelled)
    }
}

@available(valkeySwift 1.0, *)
extension ValkeyClient {
    /// Pipeline a series of commands to Valkey connection
    ///
    /// Once all the responses for the commands have been received the function returns
    /// a parameter pack of Results, one for each command.
    ///
    /// - Parameter commands: Parameter pack of ValkeyCommands
    /// - Returns: Parameter pack holding the results of all the commands
    @inlinable
    public func execute<each Command: ValkeyCommand>(
        _ commands: repeat each Command
    ) async -> sending (repeat Result<(each Command).Response, ValkeyClientError>) {
        var readOnly = true
        for command in repeat each commands {
            readOnly = readOnly && command.isReadOnly
        }
        #if compiler(<6.2)
        let node = self.getNode(readOnly: readOnly)
        return await node.execute(repeat each commands)
        #else
        var attempt = 0
        var node = self.getNode(readOnly: readOnly)
        executeCommands: while true {
            let results = await node.execute(repeat each commands)
            if Task.isCancelled {
                return results
            }
            for result in repeat each results {
                if case .failure(let error) = result {
                    switch self.getRetryAction(from: error) {
                    case .redirect(let redirectError):
                        guard let wait = self.configuration.retryParameters.calculateWaitTime(attempt: attempt) else {
                            return results
                        }
                        try? await Task.sleep(for: wait)
                        attempt += 1
                        self.setPrimary(redirectError.address)
                        node = self.getNode(readOnly: false)
                        continue executeCommands
                    case .tryAgain:
                        guard let wait = self.configuration.retryParameters.calculateWaitTime(attempt: attempt) else {
                            return results
                        }
                        try? await Task.sleep(for: wait)
                        attempt += 1
                        node = self.getNode(readOnly: readOnly)
                        continue executeCommands

                    case .dontRetry:
                        break
                    }
                }
            }
            return results
        }
        #endif
    }

    /// Pipeline a series of commands to Valkey connection
    ///
    /// Once all the responses for the commands have been received the function returns
    /// an array of RESPToken Results, one for each command.
    ///
    /// This is an alternative version of the pipelining function ``ValkeyClient/execute(_:)->(_,_)``
    /// that allows for a collection of ValkeyCommands. It provides more flexibility but
    /// is more expensive to run and the command responses are returned as ``RESPToken``
    /// instead of the response type for the command.
    ///
    /// - Parameter commands: Collection of ValkeyCommands
    /// - Returns: Array holding the RESPToken responses of all the commands
    @inlinable
    public func execute<Commands: Collection>(
        _ commands: Commands
    ) async -> [Result<RESPToken, ValkeyClientError>] where Commands.Element == any ValkeyCommand {
        let readOnly =
            if self.configuration.readOnlyCommandNodeSelection == .primary {
                false
            } else {
                commands.reduce(true) { $0 && $1.isReadOnly }
            }
        // get node client and execute commands
        var node = self.getNode(readOnly: readOnly)
        var results = await node.execute(commands)

        var attempt = 0
        var startIndex = commands.startIndex
        var resultIndex = results.startIndex

        // Process results, If we find one that needs a retry, then retry command and all the commands that follow
        while !Task.isCancelled {
            // loop through results that haven't been checked
            resultLoop: for result in results[resultIndex...] {
                if case .failure(let error) = result {
                    switch self.getRetryAction(from: error) {
                    case .redirect(let redirectError):
                        guard let wait = self.configuration.retryParameters.calculateWaitTime(attempt: attempt) else {
                            return results
                        }
                        try? await Task.sleep(for: wait)
                        attempt += 1
                        self.setPrimary(redirectError.address)
                        node = self.getNode(readOnly: false)
                        break resultLoop
                    case .tryAgain:
                        guard let wait = self.configuration.retryParameters.calculateWaitTime(attempt: attempt) else {
                            return results
                        }
                        try? await Task.sleep(for: wait)
                        attempt += 1
                        node = self.getNode(readOnly: readOnly)
                        break resultLoop

                    case .dontRetry:
                        break
                    }
                }
                resultIndex += 1
                startIndex = commands.index(after: startIndex)
            }
            // if no results require a retry break out of loop
            if resultIndex == results.count {
                break
            }
            // Retry commands that failed and all subsequent commands
            let newResults = await node.execute(commands[startIndex...])
            // Replace old results with new results
            results.removeLast(newResults.count)
            results.append(contentsOf: newResults)
        }
        return results
    }
    /// Pipeline a series of commands as a transaction to Valkey connection
    ///
    /// Another client will never be served in the middle of the execution of these
    /// commands. See https://valkey.io/topics/transactions/ for more information.
    ///
    /// EXEC and MULTI commands are added to the pipelined commands and the output
    /// of the EXEC command is transformed into a parameter pack of Results, one
    /// for each command.
    ///
    /// - Parameter commands: Parameter pack of ValkeyCommands
    /// - Returns: Parameter pack holding the responses of all the commands
    @inlinable
    public func transaction<each Command: ValkeyCommand>(
        _ commands: repeat each Command
    ) async throws -> sending (repeat Result<(each Command).Response, ValkeyClientError>) {
        var readOnly = true
        for command in repeat each commands {
            readOnly = readOnly && command.isReadOnly
        }
        var attempt = 0
        outsideLoop: repeat {
            let node = self.getNode(readOnly: readOnly)
            do {
                return try await node.transaction(repeat each commands)
            } catch let error as ValkeyTransactionError {
                if case .transactionErrors(let results, _) = error {
                    for result in results {
                        if case .failure(let error) = result {
                            switch self.getRetryAction(from: error) {
                            case .redirect(let redirectError):
                                guard let wait = self.configuration.retryParameters.calculateWaitTime(attempt: attempt) else {
                                    break
                                }
                                try? await Task.sleep(for: wait)
                                attempt += 1
                                self.setPrimary(redirectError.address)
                                continue outsideLoop
                            case .tryAgain:
                                guard let wait = self.configuration.retryParameters.calculateWaitTime(attempt: attempt) else {
                                    break
                                }
                                try? await Task.sleep(for: wait)
                                attempt += 1
                                continue outsideLoop

                            case .dontRetry:
                                break
                            }
                        }
                    }
                }
                throw error
            }
        } while !Task.isCancelled
        throw ValkeyClientError(.cancelled)
    }

    /// Pipeline a series of commands as a transaction to Valkey connection
    ///
    /// Another client will never be served in the middle of the execution of these
    /// commands. See https://valkey.io/topics/transactions/ for more information.
    ///
    /// EXEC and MULTI commands are added to the pipelined commands and the output
    /// of the EXEC command is transformed into an array of RESPToken Results, one for
    /// each command.
    ///
    /// This is an alternative version of the transaction function ``ValkeyClient/transaction(_:)->(_,_)``
    /// that allows for a collection of ValkeyCommands. It provides more flexibility but the command
    /// responses are returned as ``RESPToken`` instead of the response type for the command.
    ///
    /// - Parameter commands: Collection of ValkeyCommands
    /// - Returns: Array holding the RESPToken responses of all the commands
    @inlinable
    public func transaction<Commands: Collection>(
        _ commands: Commands
    ) async throws -> [Result<RESPToken, ValkeyClientError>] where Commands.Element == any ValkeyCommand {
        let readOnly =
            if self.configuration.readOnlyCommandNodeSelection == .primary {
                false
            } else {
                commands.reduce(true) { $0 && $1.isReadOnly }
            }
        var attempt = 0
        outsideLoop: repeat {
            let node = self.getNode(readOnly: readOnly)
            do {
                return try await node.transaction(commands)
            } catch let error as ValkeyTransactionError {
                if case .transactionErrors(let results, _) = error {
                    for result in results {
                        if case .failure(let error) = result {
                            switch self.getRetryAction(from: error) {
                            case .redirect(let redirectError):
                                guard let wait = self.configuration.retryParameters.calculateWaitTime(attempt: attempt) else {
                                    break
                                }
                                try? await Task.sleep(for: wait)
                                attempt += 1
                                self.setPrimary(redirectError.address)
                                continue outsideLoop
                            case .tryAgain:
                                guard let wait = self.configuration.retryParameters.calculateWaitTime(attempt: attempt) else {
                                    break
                                }
                                try? await Task.sleep(for: wait)
                                attempt += 1
                                continue outsideLoop
                            case .dontRetry:
                                break
                            }
                        }
                    }
                }
                throw error
            }
        } while !Task.isCancelled
        throw ValkeyClientError(.cancelled)
    }
}

// MARK: Private methods
@available(valkeySwift 1.0, *)
extension ValkeyClient {
    @usableFromInline
    /* private */ func setPrimary(_ address: ValkeyServerAddress) {
        let action = self.stateMachine.withLock { $0.setPrimary(address) }
        if let node = action.nodeToRun {
            self.queueAction(.runNodeClient(node))
        }
        switch action.nextAction {
        case .refreshTopology(let cancelTimer):
            cancelTimer?.yield()
            self.queueAction(.runRole)
        case .doNothing:
            break
        }
    }

    @usableFromInline
    enum RetryAction {
        case redirect(ValkeyRedirectError)
        case tryAgain
        case dontRetry
    }

    @usableFromInline
    /* private */ func getRetryAction(from error: ValkeyClientError) -> RetryAction {
        switch error.errorCode {
        case .commandError:
            guard let errorMessage = error.message else {
                return .dontRetry
            }
            if let redirectError = ValkeyRedirectError(errorMessage) {
                self.logger.trace("Received redirect error", metadata: ["error": "\(redirectError)"])
                return .redirect(redirectError)
            } else {
                let prefix = errorMessage.prefix { $0 != " " }
                switch prefix {
                case "LOADING", "BUSY":
                    self.logger.trace("Received cluster error", metadata: ["error": "\(prefix)"])
                    return .tryAgain
                default:
                    return .dontRetry
                }
            }
        case .connectionClosed, .connectionClosing, .connectionClosedDueToCancellation:
            return .tryAgain
        default:
            return .dontRetry
        }
    }
}

#if ServiceLifecycleSupport
@available(valkeySwift 1.0, *)
extension ValkeyClient: Service {}
#endif  // ServiceLifecycle
