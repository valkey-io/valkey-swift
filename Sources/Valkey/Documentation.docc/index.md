# ``Valkey``

Connect to and interact with a Valkey database from Swift.

## Overview

This package provides a Swift client for Valkey, the high-performance key-value data store.
It supports all the Valkey commands, pipelining, transactions, subscriptions, and Valkey clusters.

## Topics

### Introduction

- <doc:getting-started>
- <doc:Migrating-from-RediStack>

### Features

- <doc:Pipelining>
- <doc:RESPToken-Decoding>
- <doc:Pubsub>
- <doc:Transactions>

### Deployment

- <doc:Cluster>
- <doc:Sentinel>

### Client

- ``ValkeyClient``
- ``ValkeyClientConfiguration``
- ``ValkeyClientProtocol``
- ``ValkeyServerAddress``
- ``ValkeyConnection``
- ``ValkeyConnectionConfiguration``
- ``ValkeyMetricsConfiguration``
- ``ValkeySentinelClientConfiguration``
- ``ValkeyTracingConfiguration``

### Commands

- ``ValkeyCommand``
- ``ValkeyCommandEncoder``
- ``ValkeyKey``

### RESP Protocol

- ``RESPToken``
- ``RESPBulkString``
- ``RESPRenderable``
- ``RESPStringRenderable``
- ``RESPTokenDecodable``
- ``RESPTypeIdentifier``

### Subscriptions

- ``ValkeySubscription``
- ``ValkeySubscriptionMessage``
- ``ValkeySubscribeCommand``
- ``ValkeySubscriptionFilter``
- ``ValkeyClientSubscription``

### Errors

- ``ValkeyClientError``
- ``ValkeyClusterError``
- ``ValkeyTransactionError``
- ``ValkeySentinelError``
- ``RESPDecodeError``
- ``RESPParsingError``

### Cluster

- ``ValkeyClusterClient``
- ``ValkeyClusterClientConfiguration``
- ``ValkeyNodeDiscovery``
- ``ValkeyNodeDescriptionProtocol``
- ``ValkeyStaticNodeDiscovery``
- ``ValkeyClusterDescription``
- ``HashSlot``
- ``HashSlots``

### Command Outputs

- ``LatencyLatestEvent``
