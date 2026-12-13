/**
 * PermissionedResolver (ENSv2 v2.0.2 IRecordResolver) event handlers for DOS Name Service.
 *
 * In v2.0.2, PermissionedResolver stores records by uint256 recordId and links
 * domain nodes to recordIds via Linked(recordId, node, name). Each record
 * setter emits a recordId-indexed event, which we fan out to every node
 * currently linked to that recordId.
 */
import { Address, BigInt, Bytes, ethereum } from "@graphprotocol/graph-ts";

import {
  ABIUpdated as ABIUpdatedEvent,
  AddressUpdated as AddressUpdatedEvent,
  Cleared as ClearedEvent,
  ContenthashUpdated as ContenthashUpdatedEvent,
  InterfaceUpdated as InterfaceUpdatedEvent,
  Linked as LinkedEvent,
  NameUpdated as NameUpdatedEvent,
  TextUpdated as TextUpdatedEvent,
} from "./types/Resolver/PermissionedResolver";

import {
  AbiChanged,
  Account,
  AddrChanged,
  ContenthashChanged,
  Domain,
  InterfaceChanged,
  MulticoinAddrChanged,
  NameChanged,
  Resolver,
  ResolverNodeLink,
  ResolverRecord,
  TextChanged,
} from "./types/schema";

const COIN_TYPE_ETH = BigInt.fromI32(60);
const ZERO_BIGINT = BigInt.zero();

function createResolverID(nodeHex: string, resolver: Address): string {
  return resolver.toHexString().concat("-").concat(nodeHex);
}

function createRecordID(resolver: Address, recordId: BigInt): string {
  return resolver.toHexString().concat("-").concat(recordId.toString());
}

function createEventID(event: ethereum.Event, index: i32): string {
  let base = event.block.number
    .toString()
    .concat("-")
    .concat(event.logIndex.toString());
  if (index == 0) {
    return base;
  }
  return base.concat("-").concat(index.toString());
}

function getOrCreateResolver(nodeHex: string, address: Address): Resolver {
  let id = createResolverID(nodeHex, address);
  let resolver = Resolver.load(id);
  if (resolver === null) {
    resolver = new Resolver(id);
    resolver.domain = nodeHex;
    resolver.address = address;
  }
  return resolver as Resolver;
}

function clearResolverState(nodeHex: string, address: Address): void {
  let resolver = getOrCreateResolver(nodeHex, address);
  resolver.addr = null;
  resolver.contentHash = null;
  resolver.texts = null;
  resolver.coinTypes = null;
  resolver.save();

  let domain = Domain.load(nodeHex);
  if (domain && domain.resolver == resolver.id) {
    domain.resolvedAddress = null;
    domain.save();
  }
}

function removeNodeFromRecord(
  address: Address,
  recordId: BigInt,
  nodeHex: string,
): void {
  let recordEntity = ResolverRecord.load(createRecordID(address, recordId));
  if (recordEntity === null) {
    return;
  }
  let existing = recordEntity.nodes;
  let updated: string[] = [];
  for (let i = 0; i < existing.length; i++) {
    if (existing[i] != nodeHex) {
      updated.push(existing[i]);
    }
  }
  recordEntity.nodes = updated;
  recordEntity.save();
}

export function handleLinked(event: LinkedEvent): void {
  let nodeHex = event.params.node.toHexString();
  let newRecordId = event.params.recordId;
  let linkId = createResolverID(nodeHex, event.address);

  let link = ResolverNodeLink.load(linkId);
  if (link !== null) {
    let previousRecordId = link.recordId;
    if (
      !previousRecordId.equals(ZERO_BIGINT) &&
      !previousRecordId.equals(newRecordId)
    ) {
      removeNodeFromRecord(event.address, previousRecordId, nodeHex);
      clearResolverState(nodeHex, event.address);
    }
  } else {
    link = new ResolverNodeLink(linkId);
    link.resolver = event.address;
    link.node = event.params.node;
  }

  link.recordId = newRecordId;
  link.save();

  if (newRecordId.equals(ZERO_BIGINT)) {
    clearResolverState(nodeHex, event.address);
    return;
  }

  let recordKey = createRecordID(event.address, newRecordId);
  let recordEntity = ResolverRecord.load(recordKey);
  if (recordEntity === null) {
    recordEntity = new ResolverRecord(recordKey);
    recordEntity.resolver = event.address;
    recordEntity.recordId = newRecordId;
    recordEntity.nodes = [nodeHex];
  } else {
    let nodes = recordEntity.nodes;
    if (!nodes.includes(nodeHex)) {
      nodes.push(nodeHex);
      recordEntity.nodes = nodes;
    }
  }
  recordEntity.save();

  let resolver = getOrCreateResolver(nodeHex, event.address);
  resolver.save();
}

export function handleCleared(event: ClearedEvent): void {
  let recordEntity = ResolverRecord.load(
    createRecordID(event.address, event.params.recordId),
  );
  if (recordEntity === null) {
    return;
  }
  let nodes = recordEntity.nodes;
  for (let i = 0; i < nodes.length; i++) {
    clearResolverState(nodes[i], event.address);
  }
}

export function handleAddressUpdated(event: AddressUpdatedEvent): void {
  let recordEntity = ResolverRecord.load(
    createRecordID(event.address, event.params.recordId),
  );
  if (recordEntity === null) {
    return;
  }

  let coinType = event.params.coinType;
  let addressBytes = event.params.addressBytes;
  let isEthCoin = coinType.equals(COIN_TYPE_ETH);
  let ethAddressHex: string | null = null;
  if (isEthCoin && addressBytes.length == 20) {
    let parsedHex = Address.fromBytes(addressBytes).toHexString();
    ethAddressHex = parsedHex;
    let account = new Account(parsedHex);
    account.save();
  }

  let nodes = recordEntity.nodes;
  for (let i = 0; i < nodes.length; i++) {
    let nodeHex = nodes[i];
    let resolver = getOrCreateResolver(nodeHex, event.address);

    if (resolver.coinTypes == null) {
      resolver.coinTypes = [coinType];
    } else {
      let coinTypes = resolver.coinTypes!;
      if (!coinTypes.includes(coinType)) {
        coinTypes.push(coinType);
        resolver.coinTypes = coinTypes;
      }
    }

    if (isEthCoin) {
      if (ethAddressHex !== null) {
        resolver.addr = ethAddressHex;
        let domain = Domain.load(nodeHex);
        if (domain && domain.resolver == resolver.id) {
          domain.resolvedAddress = ethAddressHex;
          domain.save();
        }

        let addrEvent = new AddrChanged(createEventID(event, i));
        addrEvent.resolver = resolver.id;
        addrEvent.blockNumber = event.block.number.toI32();
        addrEvent.transactionID = event.transaction.hash;
        addrEvent.addr = ethAddressHex;
        addrEvent.save();
      } else if (addressBytes.length == 0) {
        resolver.addr = null;
        let domain = Domain.load(nodeHex);
        if (domain && domain.resolver == resolver.id) {
          domain.resolvedAddress = null;
          domain.save();
        }
      }
    }

    resolver.save();

    let multiEventId =
      isEthCoin && ethAddressHex !== null
        ? createEventID(event, i).concat("-multi")
        : createEventID(event, i);
    let multiEvent = new MulticoinAddrChanged(multiEventId);
    multiEvent.resolver = resolver.id;
    multiEvent.blockNumber = event.block.number.toI32();
    multiEvent.transactionID = event.transaction.hash;
    multiEvent.coinType = coinType;
    multiEvent.addr = addressBytes;
    multiEvent.save();
  }
}

export function handleTextUpdated(event: TextUpdatedEvent): void {
  let recordEntity = ResolverRecord.load(
    createRecordID(event.address, event.params.recordId),
  );
  if (recordEntity === null) {
    return;
  }

  let key = event.params.key;
  let nodes = recordEntity.nodes;
  for (let i = 0; i < nodes.length; i++) {
    let nodeHex = nodes[i];
    let resolver = getOrCreateResolver(nodeHex, event.address);

    if (resolver.texts == null) {
      resolver.texts = [key];
    } else {
      let texts = resolver.texts!;
      if (!texts.includes(key)) {
        texts.push(key);
        resolver.texts = texts;
      }
    }
    resolver.save();

    let resolverEvent = new TextChanged(createEventID(event, i));
    resolverEvent.resolver = resolver.id;
    resolverEvent.blockNumber = event.block.number.toI32();
    resolverEvent.transactionID = event.transaction.hash;
    resolverEvent.key = key;
    resolverEvent.value = event.params.value;
    resolverEvent.save();
  }
}

export function handleContentHashUpdated(event: ContenthashUpdatedEvent): void {
  let recordEntity = ResolverRecord.load(
    createRecordID(event.address, event.params.recordId),
  );
  if (recordEntity === null) {
    return;
  }

  let nodes = recordEntity.nodes;
  for (let i = 0; i < nodes.length; i++) {
    let nodeHex = nodes[i];
    let resolver = getOrCreateResolver(nodeHex, event.address);
    resolver.contentHash = event.params.hash;
    resolver.save();

    let resolverEvent = new ContenthashChanged(createEventID(event, i));
    resolverEvent.resolver = resolver.id;
    resolverEvent.blockNumber = event.block.number.toI32();
    resolverEvent.transactionID = event.transaction.hash;
    resolverEvent.hash = event.params.hash;
    resolverEvent.save();
  }
}

export function handleNameUpdated(event: NameUpdatedEvent): void {
  if (event.params.primaryName.indexOf("\u0000") != -1) return;

  let recordEntity = ResolverRecord.load(
    createRecordID(event.address, event.params.recordId),
  );
  if (recordEntity === null) {
    return;
  }

  let nodes = recordEntity.nodes;
  for (let i = 0; i < nodes.length; i++) {
    let nodeHex = nodes[i];
    let resolver = getOrCreateResolver(nodeHex, event.address);
    resolver.save();

    let resolverEvent = new NameChanged(createEventID(event, i));
    resolverEvent.resolver = resolver.id;
    resolverEvent.blockNumber = event.block.number.toI32();
    resolverEvent.transactionID = event.transaction.hash;
    resolverEvent.name = event.params.primaryName;
    resolverEvent.save();
  }
}

export function handleABIUpdated(event: ABIUpdatedEvent): void {
  let recordEntity = ResolverRecord.load(
    createRecordID(event.address, event.params.recordId),
  );
  if (recordEntity === null) {
    return;
  }

  let nodes = recordEntity.nodes;
  for (let i = 0; i < nodes.length; i++) {
    let nodeHex = nodes[i];
    let resolver = getOrCreateResolver(nodeHex, event.address);
    resolver.save();

    let resolverEvent = new AbiChanged(createEventID(event, i));
    resolverEvent.resolver = resolver.id;
    resolverEvent.blockNumber = event.block.number.toI32();
    resolverEvent.transactionID = event.transaction.hash;
    resolverEvent.contentType = event.params.contentType;
    resolverEvent.save();
  }
}

export function handleInterfaceUpdated(event: InterfaceUpdatedEvent): void {
  let recordEntity = ResolverRecord.load(
    createRecordID(event.address, event.params.recordId),
  );
  if (recordEntity === null) {
    return;
  }

  let nodes = recordEntity.nodes;
  for (let i = 0; i < nodes.length; i++) {
    let nodeHex = nodes[i];
    let resolver = getOrCreateResolver(nodeHex, event.address);
    resolver.save();

    let resolverEvent = new InterfaceChanged(createEventID(event, i));
    resolverEvent.resolver = resolver.id;
    resolverEvent.blockNumber = event.block.number.toI32();
    resolverEvent.transactionID = event.transaction.hash;
    resolverEvent.interfaceID = event.params.interfaceId;
    resolverEvent.implementer = event.params.implementer;
    resolverEvent.save();
  }
}
