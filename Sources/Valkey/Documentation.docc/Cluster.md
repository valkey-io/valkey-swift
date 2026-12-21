# Valkey Cluster

Connecting to a Valkey Cluster.

## Overview

Valkey Cluster is a deployment of Valkey that scales horizontally. Data is automatically sharded across multiple Valkey instances. Valkey Cluster also provides a level of availability during partitions and failovers. It monitors your Valkey instances and performs failovers when a primary instance is considered down by multiple instances.

The Cluster shards your data, by assigning a key to a hash slot. The hash slot is computed by creating a CRC16 hash of the key modulo 16384. Each instance in the Cluster is responsible for a subset of the 16384 hash slots.

There is more detailed documentation on Valkey Cluster in the [Valkey Documentation](https://valkey.io/topics/cluster-tutorial/).

## Cluster Client

Valkey Swift provides a separate client ``ValkeyClusterClient`` for interacting with a Valkey Cluster. The client includes support for
- Election based Cluster topology discovery and maintenance.
- Automatic command routing to the correct Valkey instance based on key hash slot.
- Handling of MOVED, ASK, TRYAGAIN errors during cluster resharding.
- Connection pooling for individual instances.
- Circuit breaking during cluster disruptions.
- Using replicas for readonly commands.

### Setup

The cluster client is initialized in a similar manner to the stand alone client. You create the client and run it in the background. Unlike the standard client the cluster client is not provided with a single network address, it is given a method to discover the address of at least one of the cluster instances. Once it has the address of that instance it can use it to discover the full cluster topology.

@Snippet(path: "valkey-swift/Snippets/Docc/Cluster", slice: "cluster-init")

The example code above use `async let` to run the cluster background process but as with the standard Valkey client you can use `TaskGroup` or `ServiceLifecycle` to run this.

### Considerations

In general running commands via the Valkey Cluster client works exactly in the same manner as using the standard Valkey client. All the same commands are available and pub/sub messaging works.

@Snippet(path: "valkey-swift/Snippets/Docc/Cluster", slice: "cluster-execute")

But due to the topology of a Valkey Cluster, where the key space is spread across multiple Valkey instances, it is possible for a command to use keys across multiple instances. But a command can only run on one instance. If a command affects keys across multiple instances Valkey returns an error. In actual fact Valkey will return a `CROSSSLOT` error if a command affects keys across multiple hash slots.

The following code, will most likely fail with a `CROSSSLOT` error as it is not easy finding keys that fall in the same hash slot.

@Snippet(path: "valkey-swift/Snippets/Docc/Cluster", slice: "cluster-cross-slot-fail")

You could work out if the two keys don't fall in the same slot and change their names until they do but this isn't really a viable solution. To get around this the Cluster hash key specification allows for using a sub string between `{}` to generate the hash key slot. You are guaranteed that `MyList{abc}` and `MyOtherList{abc}` are in the same hash slot and the following command will run successfully.

@Snippet(path: "valkey-swift/Snippets/Docc/Cluster", slice: "cluster-cross-slot-works")

### Client support

The Cluster client provides some additional help when dealing with cross hash slot situations.

#### Pipelining

A series of pipelined commands have to run on a single connection to a single Valkey instance. To guarantee the commands could all run on one connection they would all have to access keys from the same hash slot, otherwise some of your commands could end up being run on the wrong instance. 

Requiring all commands in a pipeline access keys from the same hash slot would be a very severe restriction in the cluster client. But instead when you send pipelined commands via the client it splits up the pipeline into multiple pipelines based on the hash slot allocation at that point and sends each of the resultant pipelines to its respective Valkey instance. Thus the user can send pipelined commands without consideration for which hash slots they affect.

#### Transactions

The keys affected by a transaction can only be from one hash slot. The `EXEC` command that runs the commands from the transaction can only run on one instance. Splitting up a transaction in the same way we describe above for pipelined commands would be breaking the contract that all the commands run in an atomic operation. So there is no way to avoid the requirement that all keys come from the same hash slot.

#### Publish/Subscribe

Subscribing to a channel can run on a connection to any instance in a cluster. Publish messages are distributed across all instances. Given this subscription and publish commands are allowed to run on connections to any instance.  

#### Multi key commands

Many commands take a list of keys as an argument. As with everything above these commands require that all the keys are from the same hash slot. For some common commands the Valkey Swift cluster client will split the command into multiple commands, one for each hash slot affected, and send the multiple commands as a split pipeline as detailed above. Currently the commands `MGET` and `MSET` are the only commands that support this.