const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");
const ts = require("typescript");
const { loadRuntime } = require("./build-fixture.cjs");

const source = fs.readFileSync(path.join(__dirname, "../src/index.ts"), "utf8");
const compiled = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
}).outputText;

function createAdapter() {
    let browser;
    let now = 0;
    let nextTimer = 0;
    const timers = new Map();
    const keys = [];
    const messages = [];
    const listeners = new Map();
    const stage = {
        style: {},
        getBoundingClientRect: () => ({ x: 0, y: 0, width: 960, height: 540 }),
    };
    class BMLBrowser {
        constructor(options) {
            this.indicator = options.indicator;
            this.content = {
                bmlDocument: { resources: {} },
                invisible: false,
                async exitDocument() { messages.push({ type: "exitDocument" }); },
                processKeyDown: (key) => keys.push(["down", key]),
                processKeyUp: (key) => keys.push(["up", key]),
            };
            browser = this;
        }
        addEventListener(name, callback) { listeners.set(name, callback); }
        getVideoElement() { return undefined; }
    }
    class Storage {
        setItem() {}
        removeItem() {}
    }
    const window = {
        innerWidth: 960,
        innerHeight: 540,
        addEventListener() {},
        setTimeout(callback, delay) {
            const id = ++nextTimer;
            timers.set(id, { callback, due: now + delay });
            return id;
        },
        clearTimeout(id) { timers.delete(id); },
    };
    const imports = {
        "../../web-bml/client/bml_browser": { BMLBrowser },
        "../../web-bml/client/content": { AribKeyCode: { DataButton: 100 } },
        "./bridge": {
            postToNative(message) { messages.push(JSON.parse(JSON.stringify(message))); },
            log() {},
        },
        "./hybridcast-bridge": {
            advanceHybridcastDocument: () => messages.push({ type: "hybridcastDocument" }),
            setHybridcastAvailability: (enabled) => messages.push({ type: "hybridcastAvailability", enabled }),
        },
        "./ip": { createIP() {} },
        "./bml-nvram": { nvramPrefix: "nvram_", installBMLNVRAM() {} },
        "./hybridcast-bml-startup": { HybridcastBMLStartup: class {} },
        "./mahiron": { MahironAdapter: class {} },
    };
    vm.runInNewContext(compiled, {
        exports: {},
        require(name) {
            if (name.endsWith(".woff2")) return "font.woff2";
            assert.ok(name in imports, `Unexpected dependency: ${name}`);
            return imports[name];
        },
        window,
        document: { getElementById: () => stage, createElement: () => ({}), documentElement: {} },
        Storage,
        localStorage: new Storage(),
        AudioContext: class {
            createGain() { return { gain: { value: 1 }, connect() {} }; }
        },
        ResizeObserver: class { observe() {} },
        requestAnimationFrame: (callback) => window.setTimeout(callback, 16),
        console: { info() {} },
    });
    return {
        keys,
        messages,
        indicator: browser.indicator,
        pressData: () => window.kiririnBML.onNativeMessage({ type: "dataButton" }),
        reset: () => window.kiririnBML.onNativeMessage({ type: "reset" }),
        exitDocument: () => browser.content.exitDocument(),
        setHybridcastAvailability: (enabled) =>
            window.kiririnBML.onNativeMessage({ type: "hybridcastAvailability", enabled }),
        load: () => listeners.get("load")({
            detail: { resolution: { width: 960, height: 540 }, profile: "A" },
        }),
        advance(milliseconds) {
            const end = now + milliseconds;
            while (true) {
                const next = [...timers].sort((a, b) => a[1].due - b[1].due)[0];
                if (next == null || next[1].due > end) break;
                now = next[1].due;
                timers.delete(next[0]);
                next[1].callback();
            }
            now = end;
        },
    };
}

test("repeated d presses while loading are discarded without a later replay", () => {
    const adapter = createAdapter();
    adapter.indicator.setUrl("/40/0000/start.bml", true);
    adapter.load();
    for (let i = 0; i < 20; i++) adapter.pressData();
    adapter.advance(10000);
    assert.deepEqual(adapter.keys, [], "d must not run while the document is loading");
    adapter.indicator.setUrl("/40/0000/start.bml", false);
    assert.deepEqual(adapter.keys, [], "loading-time d presses must not replay after completion");
    adapter.pressData();
    assert.deepEqual(adapter.keys, [["down", 100], ["up", 100]]);
});

for (const indicatorMethod of ["setReceivingStatus", "setNetworkingGetStatus", "setNetworkingPostStatus"]) {
    test(`repeated d presses during ${indicatorMethod} are discarded`, () => {
        const adapter = createAdapter();
        adapter.load();
        adapter.indicator.setUrl("/40/0000/start.bml", false);
        adapter.indicator[indicatorMethod](true);
        for (let i = 0; i < 20; i++) adapter.pressData();
        assert.deepEqual(adapter.keys, [], "d must not run during reception or networking");
        adapter.indicator[indicatorMethod](false);
        adapter.advance(10000);
        assert.deepEqual(adapter.keys, [], "busy-time d presses must not replay after completion");
        adapter.pressData();
        assert.deepEqual(adapter.keys, [["down", 100], ["up", 100]]);
    });
}

test("d becomes usable as soon as the last pending module lock is cancelled", async () => {
    const { Resources, Logger } = await loadRuntime(`
        export { Resources } from "../../web-bml/client/resource";
        export { Logger } from "../../web-bml/client/util/logger";
    `);
    const adapter = createAdapter();
    const resources = new Resources(adapter.indicator, {}, new Logger("", "error"));
    resources.activeDocument = "/40/0000/startup.bml";
    resources.onMessage({ type: "pmt", components: [{ componentId: 0x40, pid: 64, streamType: 13, dataComponentId: 12 }] });
    adapter.load();
    adapter.indicator.setUrl(resources.activeDocument, false);

    void resources.fetchResourceAsync("/40/0001", "lockModuleOnMemory");
    void resources.fetchResourceAsync("/40/0001", "lockModuleOnMemoryEx");
    resources.unlockModules("lockModuleOnMemory");
    assert.equal(adapter.pressData(), false);
    resources.unlockModules("lockModuleOnMemoryEx");
    assert.deepEqual(adapter.messages.at(-1), { type: "receiving", value: false });
    assert.equal(adapter.pressData(), true);
});

test("overlapping network operations both finish before d becomes usable", () => {
    const adapter = createAdapter();
    adapter.load();
    adapter.indicator.setUrl("/40/0000/start.bml", false);
    adapter.indicator.setNetworkingGetStatus(true);
    adapter.indicator.setNetworkingPostStatus(true);
    adapter.indicator.setNetworkingGetStatus(false);
    adapter.pressData();
    assert.deepEqual(adapter.keys, []);
    adapter.indicator.setNetworkingPostStatus(false);
    adapter.pressData();
    assert.deepEqual(adapter.keys, [["down", 100], ["up", 100]]);
});

test("document transitions discard new d presses until the next document is ready", () => {
    const adapter = createAdapter();
    adapter.load();
    adapter.indicator.setUrl("/40/0000/start.bml", false);
    adapter.pressData();
    adapter.indicator.setUrl("/60/0000/data.bml", true);
    for (let i = 0; i < 20; i++) adapter.pressData();
    adapter.load();
    adapter.indicator.setUrl("/60/0000/data.bml", false);
    assert.deepEqual(adapter.keys, [["down", 100], ["up", 100]]);
    adapter.pressData();
    assert.deepEqual(adapter.keys, [["down", 100], ["up", 100], ["down", 100], ["up", 100]]);
});

test("document readiness is sent to native through loading, initialization, and reset", () => {
    const adapter = createAdapter();
    adapter.indicator.setUrl("/40/0000/start.bml", true);
    adapter.load();
    adapter.indicator.setUrl("/40/0000/start.bml", false);
    adapter.reset();
    assert.deepEqual(
        adapter.messages.filter((message) => message.type === "documentReady"),
        [false, false, true, false].map((value) => ({ type: "documentReady", value })),
    );
});

test("reset prevents d until a new document initializes", () => {
    const adapter = createAdapter();
    adapter.load();
    adapter.indicator.setUrl("/40/0000/start.bml", false);
    adapter.reset();
    adapter.pressData();
    adapter.indicator.setUrl("/40/0000/start.bml", false);
    adapter.advance(10000);
    assert.deepEqual(adapter.keys, []);
});


test("native gets an explicit acceptance result for data button delivery", () => {
    const adapter = createAdapter();
    assert.equal(adapter.pressData(), false);
    adapter.load();
    adapter.indicator.setUrl("/40/0000/start.bml", false);
    adapter.indicator.setReceivingStatus(true);
    assert.equal(adapter.pressData(), false);
    assert.deepEqual(adapter.keys, []);
    adapter.indicator.setReceivingStatus(false);
    assert.equal(adapter.pressData(), true);
    assert.deepEqual(adapter.keys, [["down", 100], ["up", 100]]);
});

test("Hybridcast document scope advances on every navigation start and reset", () => {
    const adapter = createAdapter();
    adapter.setHybridcastAvailability(true);
    adapter.indicator.setUrl("/40/0000/start.bml", true);
    adapter.load();
    adapter.indicator.setUrl("/40/0000/start.bml", false);
    adapter.indicator.setUrl("/40/0000/start.bml", true);
    adapter.reset();
    assert.deepEqual(adapter.messages.filter((message) => message.type.startsWith("hybridcast")), [
        { type: "hybridcastAvailability", enabled: true },
        { type: "hybridcastDocument" },
        { type: "hybridcastDocument" },
        { type: "hybridcastDocument" },
    ]);
});

test("exiting BML without a replacement invalidates Hybridcast before unload", async () => {
    const adapter = createAdapter();
    await adapter.exitDocument();
    assert.deepEqual(adapter.messages, [{ type: "ready" }, { type: "hybridcastDocument" }, { type: "exitDocument" }]);
});
