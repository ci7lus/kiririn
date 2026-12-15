const assert = require("node:assert/strict");
const { before, after, test } = require("node:test");
const { loadRuntime } = require("./build-fixture.cjs");

let runtime;
let logger;
before(async () => {
    global.localStorage = { getItem: () => null };
    runtime = await loadRuntime(`
        export { ES2Interpreter } from "../../web-bml/client/interpreter/es2_interpreter";
        export { Resources } from "../../web-bml/client/resource";
        export { Logger } from "../../web-bml/client/util/logger";
        export { advanceHybridcastDocument, setHybridcastAvailability } from "../src/hybridcast-bridge";
        export { HybridcastBMLStartup } from "../src/hybridcast-bml-startup";
        export { resolveBMLNVRAM } from "../src/broadcast-nvram";
        export { installBMLNVRAM } from "../src/bml-nvram";
        export { NVRAM } from "../../web-bml/client/nvram";
    `);
    logger = new runtime.Logger("", "error");
});

after(() => {
    delete global.window;
    delete global.localStorage;
});

function interpreter(resources = {}, greg = []) {
    const instance = new runtime.ES2Interpreter(logger, logger);
    instance.setupEnvironment({
        getGreg: (index) => greg[index],
        browser: {
            Ureg: [],
            Greg: [],
            getBrowserSupport: (provider, name) => Number(provider === "ARIB" && name === "BMLversion"),
            getBrowserVersion: () => ["BMLHTML", "BMLHTML", "001", "000"],
        },
    }, resources instanceof runtime.Resources ? resources : {
        profile: 0x000c, activeDocument: "/40/0000/startup.bml", ...resources,
    }, { context: {}, bmlDocument: null }, {});
    return instance;
}

function valueOf(instance, name) {
    return instance.context.realm.globalObject.properties.get(name)?.value;
}

function startDocument(reply, { internetAccess = true, enabled = true, resources, greg } = {}) {
    const messages = [];
    global.window = {
        kiririnBMLConfig: { internetAccess },
        webkit: {
            messageHandlers: {
                hybridcastAIT: {
                    async postMessage(message) {
                        messages.push(message);
                        return message.operation === "document" ? null : reply(message);
                    },
                },
            },
        },
    };
    runtime.setHybridcastAvailability(enabled);
    runtime.advanceHybridcastDocument();
    return { instance: interpreter(resources, greg), messages, document: messages[0].document };
}

test("an unlisted live BML A-profile service sees phase zero with the default manufacturer ID", async () => {
    const { instance } = startDocument(() => 1, { resources: {
        profile: 0x000c, originalNetworkId: 0x7fed, serviceId: 1128, activeDocument: "/40/0000/startup.bml",
    } });
    await instance.addScript(`
        var maker = browser.getBrowserVersion()[0];
        var phase0 = browser.getBrowserSupport("ARIB", "AITControlledAppEngineFunction", "IPTV-F", "HTML5_ph0");
    `);
    assert.equal(valueOf(instance, "phase0"), 1);
    assert.equal(valueOf(instance, "maker"), "00");
});

test("BML resolves the same storage keys as native grants and checks current authority", () => {
    const { resolveBMLNVRAM: resolve } = runtime;
    const authority = { network: 32744, affiliations: [3] };
    assert.deepEqual(resolve("nvram://03;group/18", authority), {
        kind: "shared", key: "affiliation_id=3&prefix=group&block=18", size: 64,
    });
    assert.deepEqual(resolve("nvram://7fe8;local_web/31", authority), {
        kind: "shared", key: "original_network_id=32744&prefix=local_web&block=31", size: 64,
    });
    assert.equal(resolve("nvram://03;group/18", { network: 32744 }).kind, "denied");
    for (const uri of ["nvram://04;group/18", "nvram://7fe7;local_web/31", "nvram://local_web/32", "nvram://03;local/4"]) {
        assert.equal(resolve(uri, authority).kind, "denied");
    }
});

test("installing the GR A-profile adapter leaves historical BS and other BML storage visible", () => {
    const originalWindow = global.window;
    const originalStorage = global.localStorage;
    global.window = { atob, btoa };
    global.localStorage = { getItem: key => [
        "nvram_original_network_id=4&prefix=local_web&block=0",
        "nvram_affiliation_id=3&prefix=group&block=18",
    ].includes(key) ? Buffer.from("G").toString("base64") : null };
    try {
        for (const profile of [0x0007, 0x000b, 0x000d]) {
            const resources = { profile, originalNetworkId: 4, serviceId: 101 };
            const database = {
                getBroadcasterId: () => 1, getAffiliationIdList: () => [3],
            };
            const nvram = new runtime.NVRAM(resources, database, logger);
            const read = uri => nvram.readPersistentArray(uri, "S:1B");
            const uris = ["nvram://local_web/0", "nvram://03;group/18"];
            for (const uri of uris) assert.deepEqual(read(uri), ["G"]);
            runtime.installBMLNVRAM(nvram, resources, database);
            for (const uri of uris) assert.deepEqual(read(uri), ["G"]);
        }
    } finally {
        global.window = originalWindow;
        global.localStorage = originalStorage;
    }
});

test("a GR A-profile group URI alias cannot bypass missing affiliation authority", () => {
    const originalWindow = global.window;
    const originalStorage = global.localStorage;
    const key = "nvram_affiliation_id=3&prefix=group&block=18";
    const stored = new Map([[key, Buffer.from("G").toString("base64")]]);
    global.window = { atob, btoa };
    global.localStorage = { getItem: key => stored.get(key) ?? null, setItem: (key, value) => stored.set(key, value) };
    try {
        let affiliations = null;
        const resources = { profile: 0x000c, originalNetworkId: 32744, serviceId: 101 };
        const database = {
            getBroadcasterId: () => 1, getAffiliationIdList: () => affiliations,
        };
        const nvram = new runtime.NVRAM(resources, database, logger);
        runtime.installBMLNVRAM(nvram, resources, database);
        for (const block of ["18", "000000000018", "0".repeat(100) + "18", "18\n"]) {
            const uri = "nvram://03;group/" + block;
            assert.equal(nvram.readPersistentArray(uri, "S:1B"), null);
            assert.ok(Number.isNaN(nvram.writePersistentArray(uri, "S:1B", ["H"])));
            assert.deepEqual([...stored], [[key, Buffer.from("G").toString("base64")]]);
        }
        affiliations = [3];
        assert.deepEqual(nvram.readPersistentArray("nvram://03;group/000000000018", "S:1B"), ["G"]);
        assert.equal(nvram.writePersistentArray("nvram://03;group/000000000018", "S:1B", ["H"]), 1);
        assert.deepEqual([...stored], [[key, Buffer.from("H").toString("base64")]]);
    } finally {
        global.window = originalWindow;
        global.localStorage = originalStorage;
    }
});

test("BML return waits for the selected generation and rejects wrong service or missing document", () => {
    const service = { originalNetworkID: 32744, transportStreamID: 2, serviceID: 3 };
    const requested = { service, componentTag: 0x61, moduleID: 19, resourceName: "menu.bml" };
    const program = { type: "programInfo", originalNetworkId: 32744, transportStreamId: 2, serviceId: 3 };
    const pmt = { type: "pmt", components: [0x40, 0x61].map(componentId => ({ componentId, streamType: 0x0d, pid: componentId })) };
    const list = { type: "moduleListUpdated", componentId: 0x61, dataEventId: 2, modules: [{ id: 19, version: 4 }] };
    const exact = { type: "moduleDownloaded", componentId: 0x61, moduleId: 19, dataEventId: 2, version: 4,
        files: [{ contentLocation: "menu.bml" }] };
    const result = [];
    const start = () => new runtime.HybridcastBMLStartup(requested, () => 0x40,
        path => result.push(path), status => result.push(status), () => true);
    const accepted = start();
    for (const message of [program, pmt, list, { ...exact, componentId: 0x40 }, { ...exact, dataEventId: 1 }]) accepted.receive(message);
    assert.deepEqual(result, []);
    accepted.receive(exact);
    accepted.receive(exact);
    assert.deepEqual(result, ["/61/0013/menu.bml"]);
    assert.equal(accepted.didLoad("/40/0000/startup.bml"), false);
    assert.equal(accepted.didLoad("/61/0013/menu.bml"), true);
    assert.equal(accepted.didLoad("/61/0013/menu.bml"), false);
    assert.deepEqual(result.splice(0), ["/61/0013/menu.bml", true]);
    for (const messages of [
        [{ ...program, serviceId: 4 }, pmt, list, exact],
        [program, pmt, { ...list, modules: [] }, exact],
        [program, pmt, list, { ...exact, files: [{ contentLocation: "other.bml" }] }, exact],
    ]) {
        const denied = start();
        for (const message of messages) denied.receive(message);
        assert.deepEqual(result.splice(0), [false]);
    }
    const timedOut = start();
    timedOut.receive(pmt);
    timedOut.fail();
    for (const message of [program, list, exact]) timedOut.receive(message);
    assert.deepEqual(result.splice(0), [false]);
    const expiredBeforeLoad = start();
    for (const message of [program, pmt, list, exact]) expiredBeforeLoad.receive(message);
    expiredBeforeLoad.fail();
    assert.equal(expiredBeforeLoad.didLoad("/61/0013/menu.bml"), false);
    assert.deepEqual(result, ["/61/0013/menu.bml", false]);
});

test("Hybridcast launch carries all BML Greg positions into the receiver", async () => {
    const greg = Array(64).fill("");
    greg[5] = "ex:launch:/61/0000/topmenu.bml";
    greg[63] = "番組";
    const { instance, messages } = startDocument(() => 1, {greg});
    await instance.addScript('browser.startAITControlledApp("0", "0", "/40/9fff/default.ait");');
    assert.deepEqual(messages.at(-1).greg, greg);
});

test("ES2 returns pending state and the native XML and section AIT rows", async () => {
    const uri = "https://example.test/current.ait";
    const carousel = "/40/9fff/default.ait";
    const entry = "https://example.test/program/start.html";
    const replies = [1, 0, [[0x10], ["1234", "80000001", 1, entry]], [[0x10], ["5678", "80000002", 1, 7]], -1];
    const { instance, messages, document } = startDocument(() => replies.shift());

    assert.equal(await instance.addScript(`
        var accepted = browser.startReceivingAIT("${uri}");
        var pending = browser.getReceivedAIT("${uri}");
        var xml = browser.getReceivedAIT("${uri}");
        var applicationType = xml[0][0];
        var org = xml[1][0];
        var app = xml[1][1];
        var control = xml[1][2];
        var url = xml[1][3];
        var section = browser.getReceivedAIT("${carousel}");
        var priority = section[1][3];
        var failed = browser.getReceivedAIT("${uri}");
    `), false);

    assert.deepEqual(
        ["accepted", "pending", "applicationType", "org", "app", "control", "url", "priority", "failed"]
            .map((name) => valueOf(instance, name)),
        [1, 0, 0x10, "1234", "80000001", 1, entry, 7, -1],
    );
    assert.deepEqual(messages, [
        { operation: "document", document },
        { operation: "prefetch", document, uri },
        { operation: "query", document, uri },
        { operation: "query", document, uri },
        { operation: "query", document, uri: carousel },
        { operation: "query", document, uri },
    ]);
});

test("a failed or omitted-URI launch returns NaN and keeps the script running", async () => {
    const uri = "https://example.test/current.ait";
    const { instance, messages, document } = startDocument(() => null);
    assert.equal(await instance.addScript(`
        var failed = browser.startAITControlledApp("0", "0", "${uri}");
        var omitted = browser.startAITControlledApp("0", "0");
        var continued = 1;
    `), false);
    assert.ok(Number.isNaN(valueOf(instance, "failed")));
    assert.ok(Number.isNaN(valueOf(instance, "omitted")));
    assert.equal(valueOf(instance, "continued"), 1);
    assert.deepEqual(messages, [
        { operation: "document", document },
        { operation: "launch", document, uri, organization: "0", application: "0" },
    ]);
});

test("ES2 resolves an explicit shortened carousel name in the current broadcast document", async () => {
    const resources = new runtime.Resources(undefined, {}, logger);
    resources.activeDocument = "/40/0000/startup.bml";
    const { instance, messages, document } = startDocument(() => 0, { resources });
    await instance.addScript(`
        browser.startReceivingAIT("~/9FFF/DEFAULT.AIT");
        browser.getReceivedAIT("../9fff/default.ait");
        browser.startReceivingAIT("arib-dc://7fe0.-1.0400/40/9fff/default.ait");
    `);
    assert.deepEqual(messages, [
        { operation: "document", document },
        { operation: "prefetch", document, uri: "/40/9fff/default.ait" },
        { operation: "query", document, uri: "/40/9fff/default.ait" },
        { operation: "prefetch", document, uri: "arib-dc://7fe0.-1.0400/40/9fff/default.ait" },
    ]);
});

test("native launch success stops the old BML script", async () => {
    const uri = "arib-dc://-1.-1.-1/40/9fff/default.ait";
    const { instance, messages, document } = startDocument(() => 1);
    assert.equal(await instance.addScript(`
        var ran = 1;
        browser.startAITControlledApp("1234", "80000001", "${uri}");
        ran = 2;
    `), true);
    assert.equal(valueOf(instance, "ran"), 1);
    assert.deepEqual(messages, [
        { operation: "document", document },
        { operation: "launch", document, uri, organization: "1234", application: "80000001" },
    ]);
});

test("a response to a replaced document does not resume its script", async () => {
    const uri = "https://example.test/current.ait";
    const reply = Promise.withResolvers();
    const requested = Promise.withResolvers();
    const { instance, messages, document } = startDocument(() => {
        requested.resolve();
        return reply.promise;
    });
    const result = instance.addScript(`
        var ran = 1;
        browser.getReceivedAIT("${uri}");
        ran = 2;
    `);
    await Promise.race([requested.promise, result.then(() => assert.fail("BML did not wait for a reply"))]);
    runtime.advanceHybridcastDocument();
    const replacement = interpreter();
    reply.resolve([["1234", "80000001", 1]]);
    assert.equal(await result, true);
    assert.equal(valueOf(instance, "ran"), 1);

    assert.equal(await replacement.addScript(`
        var ready = browser.getBrowserSupport("ARIB", "APIGroup", "AITControlledApp.Start");
    `), false);
    assert.equal(valueOf(replacement, "ready"), 1);
    assert.deepEqual(messages, [
        { operation: "document", document },
        { operation: "query", document, uri },
        { operation: "document", document: document + 1 },
    ]);
});

test("ES2 advertises only the enabled AIT methods and transports", async () => {
    const { instance, messages } = startDocument(() => assert.fail("Capability queries must be local"));
    const supportScript = `
        var start = browser.getBrowserSupport("ARIB", "APIGroup", "AITControlledApp.Start");
        var xml = browser.getBrowserSupport("ARIB", "AITTransportMethod", "XML", "HTTP");
        var section = browser.getBrowserSupport("ARIB", "AITTransportMethod", "Section", "DataCarousel");
        var other = browser.getBrowserSupport("ARIB", "AITTransportMethod", "Section", "MMT");
        var phase0 = browser.getBrowserSupport("ARIB", "AITControlledAppEngineFunction", "IPTV-F", "HTML5_ph0");
        var phase1 = browser.getBrowserSupport("ARIB", "AITControlledAppEngineFunction", "IPTV-F", "HTML5_ph1");
        var phase2 = browser.getBrowserSupport("ARIB", "AITControlledAppEngineFunction", "IPTV-F", "HTML5_ph2");
        var base = browser.getBrowserSupport("ARIB", "BMLversion");
    `;
    const support = () => ["start", "xml", "section", "other", "phase0", "phase1", "phase2", "base"].map((name) => valueOf(instance, name));
    await instance.addScript(supportScript);
    assert.deepEqual(support(), [1, 1, 1, 0, 1, 0, 0, 1]);
    runtime.setHybridcastAvailability(false);
    await instance.addScript(supportScript);
    assert.deepEqual(support(), [0, 0, 0, 0, 0, 0, 0, 1]);
    await instance.addScript('var rejected = browser.startReceivingAIT("https://example.test/current.ait");');
    assert.ok(Number.isNaN(valueOf(instance, "rejected")));
    assert.equal(messages.length, 1);
});

test("internet access configuration gates the native enable flag", async () => {
    const { instance, messages } = startDocument(() => assert.fail("Internet access is off"), { internetAccess: false });
    await instance.addScript(`
        var support = browser.getBrowserSupport("ARIB", "APIGroup", "AITControlledApp.Start");
        var result = browser.startReceivingAIT("https://example.test/current.ait");
    `);
    assert.equal(valueOf(instance, "support"), 0);
    assert.ok(Number.isNaN(valueOf(instance, "result")));
    assert.equal(messages.length, 1);
});

test("maker compatibility is limited to Asahi's broadcast launch page", async (t) => {
    const documents = [
        ["Asahi launch page", { originalNetworkId: 0x7fe5, serviceId: 1064, activeDocument: "/61/a00b/step.bml" }, true],
        ["Asahi launch page with mixed case", { originalNetworkId: 0x7fe5, serviceId: 1064, activeDocument: "/61/A00B/step.bml" }, true],
        ["another Asahi document", { originalNetworkId: 0x7fe5, serviceId: 1064, activeDocument: "/61/a00b/about.bml" }],
        ["another service with the same path", { originalNetworkId: 0x7fe5, serviceId: 1065, activeDocument: "/61/a00b/step.bml" }],
        ["another network with the same path", { originalNetworkId: 0x7fe4, serviceId: 1064, activeDocument: "/61/a00b/step.bml" }],
        ["Asahi communication page", { originalNetworkId: 0x7fe5, serviceId: 1064, activeDocument: "https://asahi.test/61/a00b/step.bml", isInternetContent: true }],
        ["communication content with a broadcast path", { originalNetworkId: 0x7fe5, serviceId: 1064, activeDocument: "/61/a00b/step.bml", isInternetContent: true }],
    ];
    for (const [name, resources, compatible = false] of documents) {
        await t.test(name, async () => {
            for (const [enabled, internetAccess] of compatible ? [[true, true], [false, true], [true, false]] : [[true, true]]) {
                const { instance, messages } = startDocument(() => assert.fail("Capability queries must be local"), {
                    resources, enabled, internetAccess,
                });
                await instance.addScript(`
                    var version = browser.getBrowserVersion();
                    var length = version.length;
                    var maker = version[0], model = version[1], browserVersion = version[2], revision = version[3];
                    var phase0 = browser.getBrowserSupport("ARIB", "AITControlledAppEngineFunction", "IPTV-F", "HTML5_ph0");
                    var phase1 = browser.getBrowserSupport("ARIB", "AITControlledAppEngineFunction", "IPTV-F", "HTML5_ph1");
                `);
                assert.deepEqual(
                    ["length", "maker", "model", "browserVersion", "revision"].map((field) => valueOf(instance, field)),
                    [4, compatible && enabled && internetAccess ? "11" : "00", "BMLHTML", "001", "000"],
                    `Hybridcast enabled: ${enabled}, internet access: ${internetAccess}`,
                );
                assert.deepEqual(
                    ["phase0", "phase1"].map((field) => valueOf(instance, field)),
                    [Number(enabled && internetAccess), 0],
                );
                assert.equal(messages.length, 1);
            }
        });
    }
});

test("phase-zero support is limited to a supported live broadcast profile", async () => {
    const home = { originalNetworkId: 0x7fe4, serviceId: 1056, activeDocument: "/50/1001/home.bml" };
    for (const { resources, enabled, internetAccess } of [
        { resources: { ...home, profile: 0x0007 } },
        { resources: { ...home, profile: 0x000d } },
        { resources: { ...home, profile: undefined } },
        { resources: { ...home, activeDocument: null } },
        { resources: home, enabled: false },
        { resources: home, internetAccess: false },
    ]) {
        const { instance, messages } = startDocument(() => assert.fail("Capability queries must be local"), {
            resources, enabled, internetAccess,
        });
        await instance.addScript(`
            var maker = browser.getBrowserVersion()[0];
            var phase0 = browser.getBrowserSupport("ARIB", "AITControlledAppEngineFunction", "IPTV-F", "HTML5_ph0");
        `);
        assert.deepEqual([valueOf(instance, "maker"), valueOf(instance, "phase0")], ["00", 0]);
        assert.equal(messages.length, 1);
    }
});
