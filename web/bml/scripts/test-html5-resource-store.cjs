const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('typescript');

function setup() {
    const requests = [];
    const runtimeMessages = [];
    const pending = new Map();
    let options;
    const window = {
        addEventListener() {},
        postMessage(message) { runtimeMessages.push(message); },
        webkit: { messageHandlers: {
            html5Host: { postMessage() {} },
            html5Cache: { postMessage(message) {
                requests.push(message);
                if (message.operation !== 'store') return Promise.resolve(true);
                return new Promise((resolve, reject) => pending.set(message.request, { resolve, reject }));
            } },
        } },
    };
    const context = vm.createContext({
        window, location: { origin: 'kiririn-mmt://test', href: 'kiririn-mmt://test/data-broadcast/app/index.html' }, URL, AbortController, DOMException,
        navigator: { receiverDevice: { streamEvent: {
            addGeneralEventMessageListener() { return true; },
            removeGeneralEventMessageListener() { return true; },
        } } },
        fetch() { throw new Error('A directory must use the native cache API'); },
    });
    function load(file) {
        const source = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
            compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
        }).outputText;
        const exports = {};
        const requireModule = name => {
            if (name === 'libaribhtml5') return { installRuntime(_window, value) { options = value; } };
            if (name.startsWith('./')) return load(path.resolve(path.dirname(file), `${name}.ts`));
            throw new Error(`Unexpected import: ${name}`);
        };
        vm.runInContext(`(function(exports, require) { ${source}\n})`, context)(exports, requireModule);
        return exports;
    }
    load(path.join(__dirname, '../src/html5.ts'));
    window.kiririnHTML5.install({ document: 'document-1', broadcastBaseUrl: 'kiririn-mmt://test/data-broadcast/', allowsInternet: false });
    requests.length = 0;
    return { store: options.resourceStore, requests, pending, runtimeMessages, receive: window.kiririnHTML5.receive };
}

(async () => {
    const url = 'kiririn-mmt://test/data-broadcast/app/';
    {
        const { store, requests, pending } = setup();
        let completed = false;
        const result = store.store(url, { signal: new AbortController().signal }).then(() => { completed = true; });
        result.catch(() => {});
        await new Promise(setImmediate);
        assert.equal(requests.length, 1, 'directory storage must call the native API');
        assert.equal(requests[0].operation, 'store');
        assert.equal(requests[0].document, 'document-1');
        assert.equal(typeof requests[0].page, 'string');
        assert.equal(requests[0].url, url);
        await new Promise(setImmediate);
        assert.equal(completed, false, 'partial reception must not report completion');
        pending.get(requests[0].request).resolve(true);
        await result;
        assert.equal(completed, true);
        await store.release(url);
        assert.equal(requests.at(-1).operation, 'release');
    }
    {
        const { store, requests, pending } = setup();
        const result = store.store(url, { signal: new AbortController().signal });
        await new Promise(setImmediate);
        pending.get(requests[0].request).reject(new Error('limited'));
        await assert.rejects(result, /limited/);
    }
    {
        const { store, requests, pending } = setup();
        const controller = new AbortController();
        const result = store.store(url, { signal: controller.signal });
        await new Promise(setImmediate);
        const request = requests[0].request;
        controller.abort();
        await assert.rejects(result, { name: 'AbortError' });
        assert.equal(requests.at(-1).operation, 'cancel');
        assert.equal(requests.at(-1).request, request);
        pending.get(request).resolve(true);
    }
    {
        const { store, requests } = setup();
        const controller = new AbortController();
        controller.abort();
        await assert.rejects(store.store(url, { signal: controller.signal }), { name: 'AbortError' });
        assert.equal(requests.length, 0);
    }
    {
        const { receive, runtimeMessages } = setup();
        receive({ event: 'resource-change', path: url, change: 'deleted' });
        assert.equal(runtimeMessages.at(-1).change, 'deleted');
        assert.equal(runtimeMessages.at(-1).path, url);
    }
    console.log('HTML5 native resource retention, completion, failure, cancellation and release passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
