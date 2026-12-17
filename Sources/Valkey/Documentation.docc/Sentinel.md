# Valkey Sentinel

Connecting to a Valkey Sentinel deployment.

## Overview

Valkey Sentinel provides high availability when not using Valkey Cluster. It monitors your primary and replica instances to check they are working as expected, if your primary instance is not working then it will perform automatic failover where a replica is promoted to primary and all the other replicas will link to the new primary.

It is a distributed system and is designed to run in a configuration involving multiple processes cooperating together. A primary is considered to have failed only when multiple Sentinel instances agree it has. Sentinel can continue running even when one of the Sentinel instances fails. 

A Sentinel system can monitor multiple Valkey primaries. Each primary is identified by a human readable name.

There is more detailed documentation on Valkey Sentinel in the [Valkey documentation](https://valkey.io/topics/sentinel/).

## Sentinel Client

Valkey Swift has an internal Sentinel client that manages connections to the Sentinel instances, keeps the local list of Sentinel instances up to date and returns primary and replica addresses for given primary names. 

``ValkeyClient`` uses this internal Sentinel client to ensure we are creating connections to the correct primary instance. 

## Setup

To enable connection to Sentinel we initialize the client with details of how to discover at least one of the Sentinel instances and the name of the primary it wants to connect to.

@Snippet(path: "valkey-swift/Snippets/Docc/Sentinel", slice: "sentinel-init")

In the above we provide a static address to one of the Sentinel instances. The client then uses this one instance to discover the full Sentinel system.

### Configuration

When setting up `ValkeyClient` to connect to Sentinel we are setting up two clients: one for the Sentinel system and one for running Valkey commands on your primary and replica instances. Each has a different configuration setup. Most options are available to both eg TLS, connection pool setup, retry parameters etc. 

Sentinel has a couple of extra options:
- `defaultSentinelRefreshInterval`: Interval between regular refreshes of the Sentinel instance list.
- `circuitBreakerTripAfter`: If Sentinel discovery fails it will automatically retry the discovery process without sending errors back to the client. The circuit breaker indicates how long it should attempt discovery until it reports errors back to the client.

@Snippet(path: "valkey-swift/Snippets/Docc/Sentinel", slice: "sentinel-config")

## Usage

Using a client connected to Sentinel is invisible to the user after initialization. The user runs commands on the client in the same way as they would when connected directly to a primary instance.

@Snippet(path: "valkey-swift/Snippets/Docc/Sentinel", slice: "sentinel-execute")
