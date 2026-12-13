import { Address, BigInt, Bytes, ethereum } from "@graphprotocol/graph-ts";
import {
  afterEach,
  assert,
  clearStore,
  newMockEvent,
  test,
} from "matchstick-as/assembly/index";

import {
  handleAddressUpdated,
  handleCleared,
  handleLinked,
  handleNameUpdated,
  handleTextUpdated,
} from "../src/resolver";
import {
  AddressUpdated,
  Cleared,
  Linked,
  NameUpdated,
  TextUpdated,
} from "../src/types/Resolver/PermissionedResolver";
import { Resolver } from "../src/types/schema";

const RESOLVER = "0x2222222222222222222222222222222222222222";
const OWNER = "0x89205a3a3b2a69de6dbf7f01ed13b2108b2c43e7";
const NODE =
  "0x424d8e54ceea7400cbef56f721accb0a42bf370777b1439bfaee1d4eb678040f";
const SECOND_NODE =
  "0x1111111111111111111111111111111111111111111111111111111111111111";

function linked(recordId: i32, node: string, logIndex: i32 = 0): Linked {
  let mock = newMockEvent();
  mock.address = Address.fromString(RESOLVER);
  mock.logIndex = BigInt.fromI32(logIndex);
  let event = new Linked(
    mock.address,
    mock.logIndex,
    mock.transactionLogIndex,
    mock.logType,
    mock.block,
    mock.transaction,
    mock.parameters,
    mock.receipt,
  );
  event.parameters = [
    new ethereum.EventParam(
      "recordId",
      ethereum.Value.fromUnsignedBigInt(BigInt.fromI32(recordId)),
    ),
    new ethereum.EventParam(
      "node",
      ethereum.Value.fromFixedBytes(Bytes.fromHexString(node)),
    ),
    new ethereum.EventParam("name", ethereum.Value.fromBytes(Bytes.empty())),
  ];
  return event;
}

function addressUpdated(
  recordId: i32,
  coinType: BigInt,
  addressHex: string,
  logIndex: i32 = 1,
): AddressUpdated {
  let mock = newMockEvent();
  mock.address = Address.fromString(RESOLVER);
  mock.logIndex = BigInt.fromI32(logIndex);
  let event = new AddressUpdated(
    mock.address,
    mock.logIndex,
    mock.transactionLogIndex,
    mock.logType,
    mock.block,
    mock.transaction,
    mock.parameters,
    mock.receipt,
  );
  event.parameters = [
    new ethereum.EventParam(
      "recordId",
      ethereum.Value.fromUnsignedBigInt(BigInt.fromI32(recordId)),
    ),
    new ethereum.EventParam(
      "coinType",
      ethereum.Value.fromUnsignedBigInt(coinType),
    ),
    new ethereum.EventParam(
      "addressBytes",
      ethereum.Value.fromBytes(Bytes.fromHexString(addressHex)),
    ),
  ];
  return event;
}

function textUpdated(recordId: i32, logIndex: i32 = 2): TextUpdated {
  let mock = newMockEvent();
  mock.address = Address.fromString(RESOLVER);
  mock.logIndex = BigInt.fromI32(logIndex);
  let event = new TextUpdated(
    mock.address,
    mock.logIndex,
    mock.transactionLogIndex,
    mock.logType,
    mock.block,
    mock.transaction,
    mock.parameters,
    mock.receipt,
  );
  event.parameters = [
    new ethereum.EventParam(
      "recordId",
      ethereum.Value.fromUnsignedBigInt(BigInt.fromI32(recordId)),
    ),
    new ethereum.EventParam("keyHash", ethereum.Value.fromString("url")),
    new ethereum.EventParam("key", ethereum.Value.fromString("url")),
    new ethereum.EventParam(
      "value",
      ethereum.Value.fromString("https://doschain.com"),
    ),
  ];
  return event;
}

function nameUpdated(recordId: i32, logIndex: i32 = 3): NameUpdated {
  let mock = newMockEvent();
  mock.address = Address.fromString(RESOLVER);
  mock.logIndex = BigInt.fromI32(logIndex);
  let event = new NameUpdated(
    mock.address,
    mock.logIndex,
    mock.transactionLogIndex,
    mock.logType,
    mock.block,
    mock.transaction,
    mock.parameters,
    mock.receipt,
  );
  event.parameters = [
    new ethereum.EventParam(
      "recordId",
      ethereum.Value.fromUnsignedBigInt(BigInt.fromI32(recordId)),
    ),
    new ethereum.EventParam(
      "primaryName",
      ethereum.Value.fromString("alice.dos"),
    ),
  ];
  return event;
}

function cleared(recordId: i32, logIndex: i32 = 4): Cleared {
  let mock = newMockEvent();
  mock.address = Address.fromString(RESOLVER);
  mock.logIndex = BigInt.fromI32(logIndex);
  let event = new Cleared(
    mock.address,
    mock.logIndex,
    mock.transactionLogIndex,
    mock.logType,
    mock.block,
    mock.transaction,
    mock.parameters,
    mock.receipt,
  );
  event.parameters = [
    new ethereum.EventParam(
      "recordId",
      ethereum.Value.fromUnsignedBigInt(BigInt.fromI32(recordId)),
    ),
  ];
  return event;
}

afterEach(() => {
  clearStore();
});

test("linked address and text records retain resolver state", () => {
  handleLinked(linked(1, NODE, 0));
  handleAddressUpdated(addressUpdated(1, BigInt.fromI32(60), OWNER, 1));
  handleTextUpdated(textUpdated(1, 2));

  let resolverId = RESOLVER.concat("-").concat(NODE);
  assert.fieldEquals("Resolver", resolverId, "addr", OWNER);
  assert.fieldEquals("Resolver", resolverId, "texts", "[url]");
  assert.fieldEquals("TextChanged", "1-2", "value", "https://doschain.com");
  assert.fieldEquals("AddrChanged", "1-1", "addr", OWNER);
});

test("name records update all nodes linked to the recordId", () => {
  handleLinked(linked(1, NODE, 0));
  handleLinked(linked(1, SECOND_NODE, 1));
  handleNameUpdated(nameUpdated(1, 3));

  let resolverId = RESOLVER.concat("-").concat(NODE);
  let secondResolverId = RESOLVER.concat("-").concat(SECOND_NODE);
  assert.fieldEquals("Resolver", resolverId, "address", RESOLVER);
  assert.fieldEquals("Resolver", secondResolverId, "address", RESOLVER);
  assert.fieldEquals("NameChanged", "1-3", "resolver", resolverId);
  assert.fieldEquals("NameChanged", "1-3", "name", "alice.dos");
  assert.fieldEquals("NameChanged", "1-3-1", "resolver", secondResolverId);
});

test("cleared and unlink reset cached resolver fields", () => {
  handleLinked(linked(1, NODE, 0));
  handleAddressUpdated(addressUpdated(1, BigInt.fromI32(60), OWNER, 1));
  handleCleared(cleared(1, 2));

  let resolverId = RESOLVER.concat("-").concat(NODE);
  assert.assertNull(
    Resolver.load(resolverId) !== null ? Resolver.load(resolverId)!.addr : null,
  );

  handleAddressUpdated(addressUpdated(1, BigInt.fromI32(60), OWNER, 3));
  handleLinked(linked(0, NODE, 4));
  assert.assertNull(
    Resolver.load(resolverId) !== null ? Resolver.load(resolverId)!.addr : null,
  );
});
