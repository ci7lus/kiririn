const assert = require("node:assert/strict");
const { before, test } = require("node:test");
const { loadRuntime } = require("./build-fixture.cjs");

let runtime;
before(async () => {
    runtime = await loadRuntime(`export { getDefaultReceiverIrdId, resolveReceiverDeviceIdentifier } from "libaribhtml5";`);
});

test("HTML5's BML compatibility API cannot return a demo CAS identifier", () => {
    assert.equal(runtime.getDefaultReceiverIrdId(5), null);
});

test("HTML5's asynchronous device identifier is empty without a card provider", async () => {
    assert.equal(await runtime.resolveReceiverDeviceIdentifier(5), "");
});
