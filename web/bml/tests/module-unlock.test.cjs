const assert = require("node:assert/strict");
const test = require("node:test");
const { loadRuntime } = require("./build-fixture.cjs");

test("module cancellation updates the receiving indicator", async (t) => {
    const { Resources, Logger } = await loadRuntime(`
        export { Resources } from "../../web-bml/client/resource";
        export { Logger } from "../../web-bml/client/util/logger";
    `);
    const componentId = 0x40;
    const lock = "lockModuleOnMemory";
    const lockEx = "lockModuleOnMemoryEx";
    function setup() {
        const statuses = [];
        const indicator = { setReceivingStatus(value) { statuses.push(value); } };
        const resources = new Resources(indicator, {}, new Logger("", "error"));
        resources.activeDocument = "/40/0000/startup.bml";
        resources.onMessage({ type: "pmt", components: [{ componentId, pid: 64, streamType: 13, dataComponentId: 12 }] });
        return { resources, statuses };
    }

    await t.test("individual and bulk cancellation need no subsequent download", () => {
        const { resources, statuses } = setup();
        for (const cancel of [
            () => resources.unlockModule(componentId, 1, lock),
            () => resources.unlockModules(lock),
            () => resources.unlockModules(),
        ]) {
            void resources.fetchResourceAsync("/40/0001", lock);
            assert.equal(statuses.at(-1), true);
            cancel();
            assert.equal(statuses.at(-1), false);
        }
    });

    await t.test("other locks and normal downloads of the same module are preserved", async () => {
        const { resources, statuses } = setup();
        void resources.fetchResourceAsync("/40/0001", lock);
        void resources.fetchResourceAsync("/40/0001", lockEx);
        resources.unlockModules(lock);
        assert.equal(statuses.at(-1), true);
        const download = resources.fetchResourceAsync("/40/0001");
        resources.unlockModule(componentId, 1, lockEx);
        assert.equal(statuses.at(-1), true);
        resources.onMessage({ type: "moduleDownloaded", componentId, moduleId: 1, version: 1, dataEventId: 1, files: [] });
        assert.equal(statuses.at(-1), false);
        assert.equal(await download, null);
    });
});
