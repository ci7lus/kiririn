const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const { after, before, test } = require("node:test");
const os = require("node:os");
const path = require("node:path");
const { buildReceiverFixture } = require("./build-fixture.cjs");

let scratch;
let bundle;
before(async () => {
    scratch = fs.mkdtempSync(path.join(os.tmpdir(), "kiririn-receiver-test-"));
    const bundlePath = await buildReceiverFixture(scratch);
    bundle = fs.readFileSync(bundlePath, "utf8");
});
after(() => { if (scratch) fs.rmSync(scratch, { recursive: true, force: true }); });
const callbackEvent = {
    document: "fixture",
    kind: "generalEvent",
    componentTag: 94,
    groupID: 1,
    packedMessageID: 0x342a,
    privateData: "xvzL3A==",
};

function receiver(overrides = {}, page = {}) {
    const bridge = [];
    const document = { createElement: () => ({ canPlayType: mime => mime === 'video/mp4;codecs="avc1.4d4028,mp4a.40.2"' ? "probably" : "" }) };
    const window = {};
    const navigator = page.navigator ?? {};
    const context = vm.createContext(Object.assign(window, {
        window, navigator, document,
        location: new URL(page.url ?? "https://station.test/index.html"),
        __kiririnHybridcastBridgeSend: value => bridge.push(value),
        atob, btoa, TextEncoder,
    }));
    vm.runInContext(bundle, context);
    const api = window.kiririnHybridcastReceiver;
    api.install({
        document: "fixture", originalNetworkID: 7, transportStreamID: 8, serviceID: 9,
        program: { event_id: 4, start_time: 1234, f_start_time: 5678 },
        greg: ["preserved"],
        storage: {
            "nvram://local_web/24": {
                size: 64, writable: true,
                value: Buffer.concat([Buffer.from("testdata" + "sample"), Buffer.alloc(50)]).toString("base64"),
            },
            "nvram://local_web/31": { size: 64, writable: true },
            "nvram://receiverinfo/zipcode": { size: 7, writable: false, value: Buffer.from("0000000").toString("base64") },
        },
        ...overrides,
    });
    return { api, bridge, navigator };
}

const plain = value => JSON.parse(JSON.stringify(value));

test("browser version follows the AppleWebKit token rather than Safari or Hybridcast versions", () => {
    for (const [userAgent, expected] of [
        ["Mozilla/5.0 AppleWebKit/605.1.15 (KHTML, like Gecko) Hybridcast/1.0 (;;KIRI-R1N;0.4.2;1;)", "605.1.15"],
        ["Mozilla/5.0 AppleWebKit/620.2.3 Version/26.1 Safari/605.1.15", "620.2.3"],
        ["Mozilla/5.0 Version/26.1 Safari/605.1.15", ""],
        ["", ""],
    ]) {
        const { navigator } = receiver({}, { navigator: { userAgent } });
        const info = navigator.receiverDevice.getSystemInformation(null);
        assert.deepEqual(plain(info), {
            makerid: "00", modelname: "KIRI-R1N", browsername: "WebKit", browserversion: expected,
        });
    }
});

test("unlisted broadcasters can write an authorized group block and cannot write another group", () => {
    const { navigator, bridge } = receiver({ organizationID: 301, applicationID: 5, storage: {
        "nvram://03;group/18": { key: "nvram_affiliation_id=3&prefix=group&block=18", size: 64, writable: true },
    } }, { url: "https://unlisted.test/home.html" });
    const { writePersistentArray: write, readPersistentArray: read } = navigator.bmlCompat.browserPseudo;
    assert.equal(write("nvram://03;group/18", "S:1V,U:1B", ["日本", 5]), 6);
    assert.deepEqual(plain(read("nvram://03;group/18", "S:1V,U:1B")), ["日本", 5]);
    assert.equal(read("nvram://04;group/18", "U:1B"), null);
    assert.ok(Number.isNaN(write("nvram://04;group/18", "U:1B", [5])));
    assert.equal(bridge.at(-1).uri, "nvram://03;group/18");
});

test("presented events use the packed ID and version, full ES selectors, and EUC-JP", () => {
    const { api, navigator } = receiver();
    const { streamEvent } = navigator.receiverDevice;
    const received = [];
    const selector = { es_ref: { original_network_id: 7, transport_stream_id: 8, service_id: 9, component_tag: 94 },
        message_group_id: 1, message_id: 52, message_version: 42 };
    const callback = event => received.push(plain(event));
    assert.equal(streamEvent.addGeneralEventMessageListener(selector, callback), true);
    streamEvent.addGeneralEventMessageListener(selector, callback);
    streamEvent.addGeneralEventMessageListener({ ...selector, es_ref: { ...selector.es_ref, service_id: 10 } },
        () => received.push("wrong service"));
    streamEvent.addGeneralEventMessageListener({ message_version: 99 }, () => received.push("wrong version"));
    api.receive({ ...callbackEvent, document: "old-document" });
    api.receive({ ...callbackEvent, groupID: 0 });
    api.receive({ ...callbackEvent, componentTag: 110 });
    api.receive({ ...callbackEvent, packedMessageID: 0x3429 });
    api.receive(callbackEvent);
    api.receive(callbackEvent);
    streamEvent.removeGeneralEventMessageListener({ ...selector, es_ref: { ...selector.es_ref } }, callback);
    api.receive(callbackEvent);
    assert.deepEqual(received, [{
        es_ref: { original_network_id: 7, transport_stream_id: 8, service_id: 9, component_tag: 94 },
        message_group_id: 1, message_id: 52, message_version: 42, private_data_byte: "日本",
    }]);
});

test("events track versions per component/group/ID, and reset stops delivery", () => {
    const { api, navigator } = receiver();
    const stream = navigator.receiverDevice.streamEvent;
    const received = [];
    stream.addGeneralEventMessageListener({}, () => { throw Error("broken station callback"); });
    stream.addGeneralEventMessageListener({}, event =>
        received.push([event.es_ref.component_tag, event.message_group_id, event.message_id, event.message_version]));
    api.receive(callbackEvent);
    api.receive({ ...callbackEvent, componentTag: 110 });
    api.receive({ ...callbackEvent, componentTag: 110, groupID: 2 });
    api.receive({ ...callbackEvent, packedMessageID: 0x352a });
    api.receive({ ...callbackEvent, componentTag: 95, groupID: 256 });
    api.receive({ ...callbackEvent, componentTag: 95, groupID: 0 });
    api.receive({ ...callbackEvent, packedMessageID: 0x342b });
    api.receive({ ...callbackEvent, packedMessageID: 0x342b });
    api.receive({ document: "fixture", kind: "reset" });
    api.receive({ ...callbackEvent, packedMessageID: 0x342c });
    assert.deepEqual(received, [[94, 1, 52, 42], [110, 1, 52, 42], [110, 2, 52, 42], [94, 1, 53, 42], [95, 256, 52, 42], [95, 0, 52, 42], [94, 1, 52, 43]]);
});

test("EIT API supplies independent Dates and only notifies an event ID change", () => {
    const { api, navigator } = receiver();
    const { streamEvent, getCurrentEventInformation } = navigator.receiverDevice;
    const read = () => { let program; getCurrentEventInformation(value => { program = value; }); return program; };
    const first = read();
    assert.equal(first.original_network_id, 7);
    assert.equal(first.start_time.toISOString(), "1970-01-01T00:00:01.234Z");
    assert.equal(first.f_start_time.toISOString(), "1970-01-01T00:00:05.678Z");
    first.start_time.setTime(0);
    assert.equal(+read().start_time, 1234);
    const updates = [];
    const callback = () => updates.push(read().event_id);
    streamEvent.addEventIDUpdateListener(callback);
    api.receive({ document: "fixture", kind: "program", program: { event_id: 4, start_time: 50 } });
    api.receive({ document: "fixture", kind: "program", program: { event_id: 5, start_time: 100 } });
    streamEvent.removeEventIDUpdateListener(callback);
    api.receive({ document: "fixture", kind: "program", program: { event_id: 6 } });
    assert.deepEqual(updates, [5]);
});

test("scoped NVRAM uses BML encoding and rejects foreign, oversized and postal writes", () => {
    const { navigator, bridge } = receiver();
    const { readPersistentArray: read, writePersistentArray: write } = navigator.bmlCompat.browserPseudo;
    const fields = "S:8B,S:56B";
    assert.deepEqual(plain(read("nvram://local_web/24", fields)), ["testdata", "sample"]);
    assert.deepEqual(plain(read("nvram://receiverinfo/zipcode", "S:7B")), ["0000000"]);
    for (const uri of ["nvram://local_web/32", "nvram://8;local_web/24", "nvram://receiverinfo/zipcode", "nvram://local/24"]) {
        assert.ok(Number.isNaN(write(uri, fields, ["abc", "def"])));
    }
    assert.equal(read("nvram://local_web/24", "S:999999999B"), null);
    assert.equal(write("nvram://local_web/31", fields, ["日本", "test"]), 64);
    assert.deepEqual(plain(read("nvram://local_web/31", fields)), ["日本    ", "test" + " ".repeat(52)]);
    const encoded = Buffer.concat([Buffer.from("c6fccbdc20202020", "hex"), Buffer.from("test"), Buffer.alloc(52, 0x20)]).toString("base64");
    assert.deepEqual(plain(bridge), [{ operation: "receiverStorage", uri: "nvram://local_web/31", value: encoded }]);
});

test("Asahi keeps its existing Greg array and invalid register writes are ignored", () => {
    const greg = [];
    const navigator = {};
    Object.defineProperty(navigator, "bmlCompat", { value: { browserPseudo: { Greg: greg } } });
    const { bridge } = receiver({ organizationID: 21, applicationID: 1 }, {
        navigator, url: "https://asahi.test/hctv/basic20170330/host/test.html",
    });
    assert.equal(navigator.bmlCompat.browserPseudo.Greg, greg);
    assert.equal(greg[0], "preserved");
    greg[5] = "ex:launch:/61/0000/topmenu.bml";
    greg[5] = greg[5];
    greg[6] = "あ".repeat(257);
    assert.equal(greg[6], "");
    assert.deepEqual(plain(bridge), [{ operation: "receiverGreg", index: 5, value: "ex:launch:/61/0000/topmenu.bml" }]);
});

test("capabilities reflect real media support for a recognized query only", () => {
    const { navigator } = receiver();
    const { hasCapability } = navigator.capabilities;
    const media = 'video/mp4;codecs="avc1.4d4028,mp4a.40.2"';
    assert.equal(hasCapability("VideoElement", "CanPlay", media), true);
    assert.equal(hasCapability("VideoElement", "CanPlay", 'video/mp4;codecs="unsupported"'), false);
    assert.equal(hasCapability("VideoElement", "CanRecord", media), false);
});


test("NHK startup keeps own receiver identity, onair lifetime and bounded group14 storage", () => {
    const structure = "U:1B,U:2B,U:2B,U:1B,S:1V,S:1V,U:1B,U:1B,U:2B,U:2B,S:1V,S:1V";
    const initial = [15, 0, 0, 0, "", "", 0, 0, 0, 0, "", ""];
    const uri = "nvram://00;group/14";
    const grant = { size: 64, writable: true };
    const { navigator, bridge, api } = receiver({ organizationID: 16, applicationID: 1,
        storage: { [uri]: grant }, greg: Array(64).fill("") },
        { url: "http://nhk-legacy.test/p/index.html" });
    const info = navigator.receiverDevice.getSystemInformation(null);
    assert.equal(info.makerid, "00"); assert.equal(info.modelname, "KIRI-R1N");
    assert.equal(navigator.receiverDevice.getSystemInformation("unsupported"), null);
    assert.equal(navigator.receiverDevice.streamEvent.sourceIs("onair"), true);
    assert.equal(navigator.receiverDevice.streamEvent.sourceIs("recorded"), false);
    const pseudo = navigator.bmlCompat.browserPseudo;
    assert.equal(pseudo.writePersistentArray("nvram://00;group/14", structure, initial), 16);
    assert.deepEqual(plain(pseudo.readPersistentArray("nvram://00;group/14", structure)), initial);
    const updated = [...initial]; updated[4] = "日本"; updated[11] = "261207";
    assert.equal(pseudo.writePersistentArray("nvram://00;group/14", structure, updated), 26);
    assert.deepEqual(plain(pseudo.readPersistentArray("nvram://00;group/14", structure)), updated);
    const restored = receiver({ organizationID: 16, applicationID: 1,
        storage: { [uri]: { ...grant, value: bridge.at(-1).value } } },
        { url: "https://nhk-home.test/hc-home/home/index.html" });
    const restoredStorage = restored.navigator.bmlCompat.browserPseudo;
    assert.deepEqual(plain(restoredStorage.readPersistentArray("nvram://00;group/14", "U:1B")), [15]);
    assert.deepEqual(plain(restoredStorage.readPersistentArray("nvram://00;group/14", structure)), updated);
    assert.deepEqual(restored.bridge, []);
    for (const uri of ["nvram://01;group/14", "nvram://00;group/15", "nvram://local_web/14", "nvram://receiverinfo/zipcode"]) {
        assert.equal(pseudo.readPersistentArray(uri, structure), null);
        assert.ok(Number.isNaN(pseudo.writePersistentArray(uri, structure, initial)));
    }
    const huge = [...initial]; huge[4] = "a".repeat(65);
    assert.ok(Number.isNaN(pseudo.writePersistentArray("nvram://00;group/14", structure, huge)));
    assert.deepEqual(bridge.map(value => value.operation), ["receiverStorage", "receiverStorage"]);
    assert.equal(Buffer.from(bridge[1].value, "base64").length, 64);
    api.receive({ document: "fixture", kind: "reset" });
    assert.equal(navigator.receiverDevice.streamEvent.sourceIs("onair"), false);
});

test("an unauthorized, malformed or stale storage request leaves granted values unchanged", () => {
    const uri = "nvram://00;group/14";
    const corrupted = Buffer.alloc(64); corrupted[0] = 255;
    const { navigator, bridge, api } = receiver({ organizationID: 16, applicationID: 1, storage: {
        [uri]: { size: 64, writable: true, value: corrupted.toString("base64") },
    } }, { url: "https://nhk-home.test/hc-home/home/index.html" });
    const pseudo = navigator.bmlCompat.browserPseudo;
    assert.equal(pseudo.readPersistentArray(uri, "S:1V"), null);
    assert.ok(Number.isNaN(pseudo.writePersistentArray(uri, "S:1V", ["a".repeat(64)])));
    assert.ok(Number.isNaN(pseudo.writePersistentArray(uri, "U:1B,U:1B", [1])));
    assert.ok(Number.isNaN(pseudo.writePersistentArray("nvram://00;0008;group/14", "U:1B", [1])));
    assert.deepEqual(plain(pseudo.readPersistentArray(uri, "U:1B")), [255]);
    assert.equal(bridge.length, 0);
    api.receive({ document: "fixture", kind: "reset" });
    assert.ok(Number.isNaN(pseudo.writePersistentArray(uri, "U:1B", [1])));
    assert.equal(pseudo.readPersistentArray(uri, "U:1B"), null);
    assert.equal(bridge.length, 0);
});
