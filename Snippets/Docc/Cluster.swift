// snippet.hide
import Logging
import NIOCore
import ServiceLifecycle
import Valkey

let logger = Logger(label: "cluster")

@available(macOS 15.0, *)
func clusterExamples() async throws {
    do {
        // snippet.show
        // snippet.cluster-init
        let clusterClient = ValkeyClusterClient(
            nodeDiscovery: ValkeyStaticNodeDiscovery([.init(endpoint: "127.0.0.1", port: 9000)]),
            configuration: .init(
                client: .init(
                    commandTimeout: .seconds(10),
                    readOnlyCommandNodeSelection: .cycleReplicas
                ),
                maximumRedirects: 4,
                clusterConsensusCircuitBreaker: .seconds(15)
            ),
            logger: logger
        )
        // run client in the background
        async let _ = clusterClient.run()
        // snippet.hide

        // snippet.show
        // snippet.cluster-execute
        let messages = try await clusterClient.xread(
            milliseconds: 10000,
            streams: .init(keys: ["events"], ids: ["0-0"])
        )
        // snippet.hide
        _ = messages

        do {
            // snippet.show
            // snippet.cluster-cross-slot-fail
            let value = try await clusterClient.rpoplpush(
                source: "MyList",
                destination: "MyOtherList"
            )
            // snippet.hide
            _ = value
        }
        do {
            // snippet.show
            // snippet.cluster-cross-slot-works
            let value = try await clusterClient.rpoplpush(
                source: "MyList{abc}",
                destination: "MyOtherList{abc}"
            )
            // snippet.hide
            _ = value
        }
    }
}
