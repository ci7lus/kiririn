(() => {
    const { organizationID, applicationID, originalNetworkID, transportStreamID, serviceID } = window.__kiririnHybridcastConfig;
    delete window.__kiririnHybridcastConfig;
    const documentID = crypto.getRandomValues(new Uint32Array(4)).join("-");
    Object.defineProperty(window, "__kiririnHybridcastDocument", {value: documentID});
    const post = data => window.webkit.messageHandlers.hybridcastHost.postMessage({
        ...data, document: documentID
    });
    Object.defineProperty(window, "__kiririnHybridcastBridgeSend", {value: post});
    const groups = {RED:1, GREEN:2, YELLOW:4, BLUE:8, NAVIGATION:16, NUMERIC:32, VCR:64, DBUTTON:128};
    const defaultKeys = groups.RED | groups.GREEN | groups.YELLOW | groups.BLUE | groups.NAVIGATION | groups.DBUTTON;
    let keyMask = defaultKeys;
    const keySet = Object.freeze({
        ...groups,
        get value() { return keyMask; },
        setValue(value) {
            if (!Number.isInteger(value) || value < 0 || value > 0xffffffff) throw new TypeError("Invalid key mask");
            keyMask = value & 255;
            return keyMask;
        }
    });
    const owner = Object.freeze({
        type: "ISDB-HTML",
        organization_id: organizationID,
        application_id: applicationID,
        keySet,
        destroyApplication: () => post({operation: "close"})
    });
    const service = {
        original_network_id: originalNetworkID,
        transport_stream_id: transportStreamID,
        service_id: serviceID
    };
    const serviceFields = Object.keys(service);
    const knownFields = new Set([...serviceFields, "content_id", "event_id", "channel_id",
        "component_tag", "module_id", "module_name", "resource_name"]);
    const integer = (value, max) => Number.isInteger(value) && value >= 0 && value <= max;
    Object.defineProperty(navigator, "applicationManager", {value: Object.freeze({
        getOwnerApplication: () => owner,
        launchDataBroadcastingBrowser: (startup = {}) => {
            if (!startup || typeof startup !== "object" || Array.isArray(startup) ||
                Object.keys(startup).some(field => !knownFields.has(field))) throw new TypeError("Invalid startup");
            const selected = Object.fromEntries(serviceFields
                .filter(field => startup[field] !== undefined).map(field => [field, startup[field]]));
            if (Object.keys(selected).length && serviceFields.some(field => selected[field] !== service[field])) {
                throw new TypeError("Unsupported startup service");
            }
            const { component_tag, module_id, module_name, resource_name } = startup;
            if (module_name !== undefined) throw new TypeError("Named startup modules are unsupported");
            if ((component_tag !== undefined && !integer(component_tag, 255)) ||
                (module_id !== undefined && (component_tag === undefined || !integer(module_id, 65535))) ||
                (resource_name !== undefined && (module_id === undefined || typeof resource_name !== "string" ||
                    !resource_name || resource_name.length > 255 || new TextEncoder().encode(resource_name).length > 255 ||
                    resource_name === "." || resource_name === ".." ||
                    [...resource_name].some(char => char.charCodeAt(0) < 32 || char.charCodeAt(0) === 127 ||
                        "/\\%?#".includes(char))))) throw new TypeError("Invalid startup target");
            if (component_tag !== undefined) selected.component_tag = component_tag;
            if (module_id !== undefined) selected.module_id = module_id;
            if (resource_name !== undefined) selected.resource_name = resource_name;
            post({operation: "bml", startup: selected});
        }
    })});
    const keys = {VK_UP:38, VK_DOWN:40, VK_LEFT:37, VK_RIGHT:39, VK_ENTER:13,
                  VK_BACK:461, VK_DBUTTON:68, VK_RED:403, VK_GREEN:404, VK_YELLOW:405, VK_BLUE:406,
                  VK_10:480, VK_11:481, VK_12:482, VK_PLAY:415, VK_PAUSE:19,
                  VK_PLAY_PAUSE:463, VK_STOP:413, VK_FAST_FWD:417, VK_REWIND:412, VK_VCR_OTHER:460};
    for (let i = 0; i <= 9; i++) keys["VK_" + i] = 48 + i;
    const groupByCode = new Map();
    for (const [group, names] of [
        [groups.RED, ["RED"]], [groups.GREEN, ["GREEN"]], [groups.YELLOW, ["YELLOW"]], [groups.BLUE, ["BLUE"]],
        [groups.NAVIGATION, ["UP", "DOWN", "LEFT", "RIGHT", "ENTER", "BACK"]],
        [groups.NUMERIC, Array.from({length: 13}, (_, index) => index)],
        [groups.VCR, ["PLAY", "PAUSE", "PLAY_PAUSE", "STOP", "FAST_FWD", "REWIND", "VCR_OTHER"]],
        [groups.DBUTTON, ["DBUTTON"]]
    ]) {
        for (const name of names) groupByCode.set(keys["VK_" + name], group);
    }
    // PC用スクリプトによる受信機のキー定数の上書きを防ぐ。
    for (const [name, value] of Object.entries(keys)) {
        Object.defineProperty(window, name, {value, enumerable: true});
    }
    window.__kiririnHybridcastKey = (identity, down, key, code) => {
        if (identity !== documentID || !(keyMask & groupByCode.get(code))) return;
        const event = new KeyboardEvent(down ? "keydown" : "keyup", {
            key, bubbles: true, cancelable: true
        });
        Object.defineProperties(event, {keyCode: {value: code}, which: {value: code}});
        (document.activeElement ?? document.body ?? document).dispatchEvent(event);
    };
    const defaults = new CSSStyleSheet();
    defaults.replaceSync(`
        body { font-family: "Hiragino Maru Gothic ProN", "Hiragino Sans", "Source Han Sans VF", sans-serif; }
        :where(object[type="video/x-iptvf-broadcast" i]) { display: inline-block; }
    `);
    document.adoptedStyleSheets = [...document.adoptedStyleSheets, defaults];
    const broadcastTypes = ["video/x-arib-mpeg2", "video/broadcast", "video/x-iptvf-broadcast"];
    const fitViewport = () => {
        // Reject viewport-dependent declarations without trying to reproduce the CSS cascade.
        const responsive = new Set();
        const candidates = [document.documentElement, document.body,
            ...Array.from(document.body?.children ?? [])].filter(Boolean);
        const geometryProperty = /^(?:(?:min-|max-)?(?:width|height|inline-size|block-size)|(?:inset|margin|padding|offset)(?:-.+)?|border(?:-.+)?-width|top|right|bottom|left|transform(?:-origin)?|translate|perspective(?:-origin)?|font-size|line-height)$/;
        const check = (element, style) => {
            if (Array.from(style).some(property => {
                if (!geometryProperty.test(property)) return false;
                const value = style.getPropertyValue(property);
                return /var[(]|(?:[sld]?v(?:w|h|i|b|min|max))/i.test(value) ||
                    (!/^(?:font-size|line-height)$/.test(property) && value.includes("%"));
            })) responsive.add(element);
        };
        const dependsOnViewport = element => {
            for (let ancestor = element; ancestor; ancestor = ancestor.parentElement) {
                if (responsive.has(ancestor)) return true;
            }
            return false;
        };
        for (const element of candidates) if (element.style?.getPropertyValue) check(element, element.style);
        const visit = rules => {
            for (const rule of rules) {
                if (rule.selectorText && rule.style) {
                    for (const element of candidates) {
                        if (element.matches(rule.selectorText)) check(element, rule.style);
                    }
                }
                if (rule.cssRules) visit(rule.cssRules);
            }
        };
        let readable = true;
        for (const sheet of [...(document.styleSheets ?? []), ...document.adoptedStyleSheets]) {
            try { visit(sheet.cssRules); } catch { readable = false; }
        }
        const root = document.documentElement;
        let canvas;
        for (const element of candidates) {
            if (!readable || dependsOnViewport(element) || !element?.computedStyleMap) continue;
            const style = getComputedStyle(element);
            if (style.display === "none" || [style.overflowX, style.overflowY].some(value =>
                value === "auto" || value === "scroll")) continue;
            if (element !== root && element !== document.body) {
                if (canvas || !["absolute", "fixed", "relative"].includes(style.position) ||
                    !Array.from(element.querySelectorAll("object[type]")).some(object =>
                        broadcastTypes.includes(object.type.toLowerCase()))) continue;
            }
            const dimensions = element.computedStyleMap();
            const width = dimensions.get("width"), height = dimensions.get("height");
            if (width?.unit !== "px" || height?.unit !== "px" || width.value <= 0 || height.value <= 0) continue;
            const rect = element.getBoundingClientRect();
            if (rect.width <= 0 || rect.height <= 0 || rect.left < 0 || rect.top < 0) continue;
            const size = {element, width: rect.right, height: rect.bottom};
            if (!canvas || size.width * size.height > canvas.width * canvas.height) canvas = size;
        }
        if (!canvas) {
            const metadata = document.querySelector('meta[name="viewport" i]')?.content ?? "";
            const dimension = name => Number(new RegExp("(?:^|[,;]) *" + name + " *= *([0-9]+(?:[.][0-9]+)?) *(?:[,;]|$)", "i").exec(metadata)?.[1]);
            const width = dimension("width"), height = dimension("height");
            if (width > 0 && height > 0) {
                const rect = root.getBoundingClientRect();
                const scaleX = root.offsetWidth > 0 ? rect.width / root.offsetWidth : 1;
                const scaleY = root.offsetHeight > 0 ? rect.height / root.offsetHeight : scaleX;
                canvas = {element: root, width: width * scaleX, height: height * scaleY};
            }
        }
        return canvas;
    };
    let allowsBroadcast = false;
    let observedCanvas;
    let observedObject;
    let scheduled = false;
    let previous;
    const layout = () => {
        scheduled = false;
        const canvas = fitViewport();
        if (canvas?.element !== observedCanvas) {
            if (observedCanvas && observedCanvas !== document.documentElement && observedCanvas !== document.body) {
                resizeObserver.unobserve(observedCanvas);
            }
            if (canvas) resizeObserver.observe(canvas.element);
            observedCanvas = canvas?.element;
        }
        let element, rect;
        for (const object of document.querySelectorAll("object[type]")) {
            if (!broadcastTypes.includes(object.type.toLowerCase()) ||
                getComputedStyle(object).visibility !== "visible") continue;
            const bounds = object.getBoundingClientRect();
            if (bounds.width <= 0 || bounds.height <= 0) continue;
            element = object;
            rect = bounds;
            break;
        }
        if (element !== observedObject) {
            if (observedObject) resizeObserver.unobserve(observedObject);
            if (element) resizeObserver.observe(element);
            observedObject = element;
        }
        const next = rect
            ? {operation: "layout", x: rect.x, y: rect.y, width: rect.width, height: rect.height,
               viewportWidth: visualViewport?.width ?? innerWidth, viewportHeight: visualViewport?.height ?? innerHeight}
            : {operation: "layout"};
        if (canvas) {
            next.canvasWidth = canvas.width;
            next.canvasHeight = canvas.height;
        }
        const encoded = JSON.stringify(next);
        if (encoded !== previous) {
            previous = encoded;
            post(next);
        }
        window.__kiririnHybridcastBroadcastPlane.update(allowsBroadcast ? element ?? null : null);
    };
    const schedule = () => {
        if (!scheduled) {
            scheduled = true;
            requestAnimationFrame(layout);
        }
    };
    const resizeObserver = new ResizeObserver(schedule);
    window.__kiririnHybridcastLayout = permission => {
        if (typeof permission === "boolean") allowsBroadcast = permission;
        previous = undefined;
        layout();
    };
    addEventListener("resize", schedule);
    addEventListener("load", schedule, true);
    addEventListener("scroll", schedule, {capture: true, passive: true});
    addEventListener("animationstart", schedule, true);
    addEventListener("animationend", schedule, true);
    addEventListener("animationcancel", schedule, true);
    addEventListener("DOMContentLoaded", () => {
        new MutationObserver(records => {
            if (records.some(record => record.attributeName !== "data-kiririn-broadcast-plane")) schedule();
        }).observe(document.documentElement, {
            subtree: true, childList: true, attributes: true, characterData: true
        });
        resizeObserver.observe(document.documentElement);
        if (document.body) resizeObserver.observe(document.body);
        layout();
    }, {once: true});
})();
