const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const { test } = require("node:test");

const host = fs.readFileSync(path.resolve(__dirname, "../src/hybridcast-host.js"), "utf8");

test("an unlisted application subscribes to numeric keys in its own document", () => {
    const { context } = start();
    const keySet = context.navigator.applicationManager.getOwnerApplication().keySet;
    assert.ok(keySet);
    assert.equal(keySet.value, keySet.NAVIGATION | keySet.RED | keySet.GREEN | keySet.YELLOW | keySet.BLUE | keySet.DBUTTON);
    const events = [];
    context.document.activeElement = { dispatchEvent: event => events.push([event.type, event.keyCode]) };
    const send = (down, key, code) => context.__kiririnHybridcastKey(context.__kiririnHybridcastDocument, down, key, code);
    send(true, "1", context.VK_1);
    assert.deepEqual(events, []);
    assert.equal(keySet.setValue(keySet.NUMERIC), keySet.NUMERIC);
    send(true, "ArrowRight", context.VK_RIGHT);
    send(true, "12", context.VK_12);
    send(false, "12", context.VK_12);
    assert.deepEqual(events, [["keydown", context.VK_12], ["keyup", context.VK_12]]);
    const fresh = start().context.navigator.applicationManager.getOwnerApplication().keySet;
    assert.equal(fresh.value & fresh.NUMERIC, 0);
});

test("an unlisted application sends the exact service, component, module and resource", () => {
    const { context, messages } = start();
    const startup = { original_network_id: 32768, transport_stream_id: 2, service_id: 3,
        component_tag: 0x60, module_id: 17, resource_name: "welcome.bml" };
    context.navigator.applicationManager.launchDataBroadcastingBrowser(startup);
    assert.deepEqual(JSON.parse(JSON.stringify(messages.at(-1))), {
        operation: "bml", document: context.__kiririnHybridcastDocument, startup,
    });
});

test("BML startup resource names allow at most 255 UTF-8 bytes", () => {
    const { context, messages } = start();
    const launch = context.navigator.applicationManager.launchDataBroadcastingBrowser;
    const resource = "あ".repeat(83) + "ab.bml";
    const startup = { component_tag: 0x60, module_id: 17, resource_name: resource };
    assert.equal(Buffer.byteLength(resource), 255);
    launch(startup);
    assert.equal(messages[0].startup.resource_name, resource);
    assert.throws(() => launch({ ...startup, resource_name: "c" + resource }), /Invalid startup target/);
    assert.equal(messages.length, 1);
});

function start(videoRect = null) {
    const messages = [];
    const listeners = {};
    const broadcastUpdates = [];
    const video = videoRect && { type: "video/x-iptvf-broadcast", rect: videoRect, hidden: false,
        getBoundingClientRect() { return this.rect; } };
    let objects = video ? [video] : [];
    let observer;
    const context = vm.createContext({
        crypto: require("node:crypto").webcrypto,
        TextEncoder,
        webkit: { messageHandlers: { hybridcastHost: { postMessage: (message) => messages.push(message) } } },
        navigator: {},
        document: { adoptedStyleSheets: [], documentElement: { style: {} }, querySelector: () => null,
            querySelectorAll: () => objects },
        getComputedStyle: (element) => ({ visibility: element.hidden ? "hidden" : "visible" }),
        innerWidth: 1280, innerHeight: 720, visualViewport: null,
        MutationObserver: class { constructor(callback) { observer = callback; } observe() {} },
        ResizeObserver: class { observe() {} unobserve() {} },
        KeyboardEvent: class { constructor(type, properties) { Object.assign(this, {type}, properties); } },
        requestAnimationFrame: (callback) => callback(),
        CSSStyleSheet: class { text = ""; replaceSync(text) { this.text = text; } insertRule(text) { this.text += text; } },
        addEventListener: (name, listener) => { listeners[name] = listener; },
        __kiririnHybridcastBroadcastPlane: {update: (object) => broadcastUpdates.push(object)},
    });
    context.window = context;
    context.__kiririnHybridcastConfig = {
        organizationID: 300, applicationID: 5,
        originalNetworkID: 32768, transportStreamID: 2, serviceID: 3,
    };
    vm.runInContext(host, context);
    return { context, messages, listeners, video, broadcastUpdates,
        mutate: (records) => observer(records),
        setObjects: (value) => { objects = value; } };
}

test("invalid, named and foreign startup targets fail without posting", () => {
    const { context, messages } = start();
    const launch = context.navigator.applicationManager.launchDataBroadcastingBrowser;
    for (const startup of [
        { service_id: 3 }, { original_network_id: 32768, transport_stream_id: 2, service_id: 4 },
        { component_tag: 0x40, module_name: "startup" }, { component_tag: 0x100 },
        { module_id: 0 }, { component_tag: 0x40, module_id: 0, resource_name: "../escape.bml" },
        { component_tag: 0x40, resource_name: "unbound.bml" },
    ]) assert.throws(() => launch(startup), /startup/i);
    assert.equal(messages.length, 0);
    launch({ component_tag: 0x61, content_id: 1, event_id: 2, channel_id: 3 });
    assert.deepEqual(JSON.parse(JSON.stringify(messages.at(-1).startup)), { component_tag: 0x61 });
});

test("remote control keys retain document scoping and per-group filtering", () => {
    const { context } = start();
    const events = [];
    context.document.activeElement = {dispatchEvent: (event) => events.push(event)};
    const documentID = context.__kiririnHybridcastDocument;
    context.__kiririnHybridcastKey("old-document", true, "Enter", 13);
    context.__kiririnHybridcastKey(documentID, true, "1", 49);
    context.__kiririnHybridcastKey(documentID, true, "MediaPlay", context.VK_PLAY);
    context.__kiririnHybridcastKey(documentID, false, "ColorF2Yellow", 405);
    assert.deepEqual(events.map(event => event.keyCode), [405]);
    assert.equal(events[0].type, "keyup");
    assert.equal(events[0].key, "ColorF2Yellow");
    const keySet = context.navigator.applicationManager.getOwnerApplication().keySet;
    keySet.setValue(keySet.VCR);
    context.__kiririnHybridcastKey(documentID, true, "MediaPlay", context.VK_PLAY);
    assert.deepEqual(events.map(event => event.keyCode), [405, context.VK_PLAY]);
});

test("compositing picks the visible broadcast object after layout", () => {
    const rect = { x: 24, y: 64, width: 800, height: 450 };
    const { context, messages, listeners, video, broadcastUpdates, setObjects } =
        start(rect);
    setObjects([{ type: "video/x-arib-mpeg2", getBoundingClientRect: () => ({width: 0, height: 0}) }, video]);
    listeners.DOMContentLoaded();
    assert.equal(broadcastUpdates.at(-1), null);
    context.__kiririnHybridcastLayout(true);
    assert.equal(broadcastUpdates.at(-1), video);
    assert.equal(messages.at(-1).x, rect.x);
    assert.equal(messages.at(-1).y, rect.y);
    assert.equal(messages.at(-1).width, rect.width);
    assert.equal(messages.at(-1).height, rect.height);
});

test("style updates recompose without sending a duplicate native video rectangle", () => {
    const rect = { x: 24, y: 64, width: 800, height: 450 };
    const { context, messages, listeners, video, broadcastUpdates, mutate, setObjects } = start(rect);
    listeners.DOMContentLoaded();
    context.__kiririnHybridcastLayout(true);
    const before = { posts: messages.length, updates: broadcastUpdates.length };
    mutate([{attributeName: "style"}]);
    assert.equal(messages.length, before.posts);
    assert.equal(broadcastUpdates.length, before.updates + 1);
    assert.equal(broadcastUpdates.at(-1), video);
    mutate([{attributeName: "data-kiririn-broadcast-plane"}]);
    assert.equal(broadcastUpdates.length, before.updates + 1);

    video.rect = { x: 24, y: 60, width: 600, height: 337.5 };
    listeners.resize();
    assert.equal(messages.at(-1).width, 600);
    video.hidden = true;
    mutate([{attributeName: "style"}]);
    assert.equal(broadcastUpdates.at(-1), null);
    assert.equal(messages.at(-1).width, undefined);

    video.hidden = false;
    mutate([{attributeName: "style"}]);
    assert.equal(broadcastUpdates.at(-1), video);
    setObjects([]);
    mutate([{attributeName: null}]);
    assert.equal(broadcastUpdates.at(-1), null);
    assert.equal(messages.at(-1).width, undefined);
});
