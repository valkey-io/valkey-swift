// snippet.hide
import Logging
import NIOCore
import ServiceLifecycle
import Valkey

let logger = Logger(label: "sentinel")

@available(macOS 15.0, *)
func sentinelExamples() async throws {
    do {
        // snippet.show
        // snippet.sentinel-init
        let valkeyClient = ValkeyClient(
            primaryName: "MyPrimary",
            sentinelNodeDiscovery: ValkeyStaticNodeDiscovery([.init(endpoint: "127.0.0.1", port: 9000)]),
            logger: logger
        )
        // snippet.hide
        _ = valkeyClient
    }

    do {
        // snippet.show
        // snippet.sentinel-config
        let valkeyClient = ValkeyClient(
            primaryName: "MyPrimary",
            sentinelNodeDiscovery: ValkeyStaticNodeDiscovery([.init(endpoint: "127.0.0.1", port: 9000)]),
            clientConfiguration: .init(enableClientCapaRedirect: true),
            sentinelConfiguration: .init(
                defaultSentinelRefreshInterval: .seconds(60),
                circuitBreakerTripAfter: .seconds(15)
            ),
            logger: logger
        )
        // run client background processes
        async let _ = valkeyClient.run()
        // snippet.hide

        // snippet.show
        // snippet.sentinel-execute
        let value = try await valkeyClient.get("MyKey")
        // snippet.hide
        _ = value
    }
}
