import { isObject, newArray, newNativeFunction, toString } from "../../web-bml/es2";
import type { Context, NativeFunction, Value } from "../../web-bml/es2";
import { defineBrowserBinding as defineUpstreamBrowserBinding } from "../../web-bml/client/interpreter/es2_binding";
import { Profile } from "../../web-bml/client/resource";
import { receiverManufacturerID } from "./receiver-manufacturer";
import {
    currentHybridcastDocument,
    isHybridcastAvailable,
    requestHybridcastAIT,
} from "./hybridcast-bridge";
import type { HybridcastAITOperation } from "./hybridcast-bridge";

export { defineBinaryTableBinding, defineBuiltinBinding } from "../../web-bml/client/interpreter/es2_binding";

const documentTransition = { type: "launchDocumentCalled" };

function aitRows(ctx: Context, reply: unknown[]): Value {
    const [header, ...applications] = reply;
    if (!Array.isArray(header) || header.length !== 1 || typeof header[0] !== "number") {
        return NaN;
    }
    const rows = [newArray(ctx, [header[0]])];
    for (const row of applications) {
        if (!Array.isArray(row) || row.length !== 4) return NaN;
        const [organization, application, control, target]: unknown[] = row;
        if (typeof organization !== "string" || typeof application !== "string" ||
            typeof control !== "number" || (typeof target !== "number" && typeof target !== "string")) {
            return NaN;
        }
        rows.push(newArray(ctx, [organization, application, control, target]));
    }
    return newArray(ctx, rows);
}

export function defineBrowserBinding(...args: Parameters<typeof defineUpstreamBrowserBinding>): void {
    defineUpstreamBrowserBinding(...args);
    const [context, resources, browserAPI] = args;
    const browser = context.realm.globalObject.properties.get("browser")?.value;
    if (!isObject(browser)) return;

    const document = currentHybridcastDocument();
    const install = (name: string, arity: number, call: NativeFunction): void => {
        browser.properties.set(name, {
            readOnly: true,
            dontEnum: true,
            dontDelete: true,
            value: newNativeFunction(context.realm.intrinsics.FunctionPrototype, call, arity, name),
        });
    };

    function* request(operation: HybridcastAITOperation): Generator<unknown, unknown> {
        if (!isHybridcastAvailable(document)) return null;
        const uri = operation.uri;
        if (uri.length <= 255 && /^[a-z0-9.~/-]+$/i.test(uri) && !uri.startsWith("/") &&
            resources.activeDocument?.startsWith("/") && !resources.isInternetContent) {
            const { component, module, filename } = resources.parseURL(uri);
            if (component != null && /^[0-9a-f]{1,2}$/.test(component) &&
                module === "9fff" && filename === "default.ait") {
                operation = { ...operation, uri: `/${component}/9fff/default.ait` };
            }
        }
        const result: unknown = yield requestHybridcastAIT(document, operation);
        if (document !== currentHybridcastDocument()) yield documentTransition;
        return isHybridcastAvailable(document) ? result : null;
    }

    install("startReceivingAIT", 1, function* (ctx, _self, [uri], caller) {
        if (uri == null) return NaN;
        const reply = yield* request({ operation: "prefetch", uri: yield* toString(ctx, uri, caller) });
        return typeof reply === "number" ? reply : NaN;
    });

    install("getReceivedAIT", 1, function* (ctx, _self, [uri], caller) {
        if (uri == null) return NaN;
        const reply = yield* request({ operation: "query", uri: yield* toString(ctx, uri, caller) });
        if (Array.isArray(reply)) return aitRows(ctx, reply);
        return typeof reply === "number" ? reply : NaN;
    });

    install("startAITControlledApp", 3, function* (ctx, _self, [organization, application, uri], caller) {
        if (organization == null || application == null || uri == null) return NaN;
        const organizationID = yield* toString(ctx, organization, caller);
        const applicationID = yield* toString(ctx, application, caller);
        const reference = yield* toString(ctx, uri, caller);
        const greg = Array.from({length: 64}, (_, index) => browserAPI.getGreg(index) ?? "");
        const reply = yield* request({
            operation: "launch",
            organization: organizationID,
            application: applicationID,
            uri: reference,
            ...(greg.some(Boolean) ? {greg} : {}),
        });
        if (reply === 1) yield documentTransition;
        return NaN;
    });

    const supportsPhaseZero = () => isHybridcastAvailable(document) &&
        resources.profile === Profile.TrProfileA && resources.activeDocument != null;

    install("getBrowserVersion", 0, function* (ctx) {
        const version = browserAPI.browser.getBrowserVersion();
        // Asahi's launch BML checks a manufacturer allowlist before receiving AIT.
        const isAsahiLaunch = isHybridcastAvailable(document) &&
            resources.originalNetworkId === 0x7fe5 && resources.serviceId === 1064 &&
            !resources.isInternetContent &&
            resources.activeDocument?.toLowerCase() === "/61/a00b/step.bml";
        return newArray(ctx, [isAsahiLaunch ? "11" : receiverManufacturerID, ...version.slice(1)]);
    });

    const upstreamSupport = browser.properties.get("getBrowserSupport")?.value;
    const upstreamCall = isObject(upstreamSupport) ? upstreamSupport.internalProperties.call : undefined;
    if (upstreamCall == null) return;
    install("getBrowserSupport", 2, function* (ctx, self, [provider, name, ...additional], caller) {
        const sProvider = yield* toString(ctx, provider, caller);
        const functionName = yield* toString(ctx, name, caller);
        const options: string[] = [];
        for (const option of additional) options.push(yield* toString(ctx, option, caller));
        const [format, transport] = options;
        if (sProvider === "ARIB") {
            if (functionName === "AITControlledAppEngineFunction" && format === "IPTV-F" && transport === "HTML5_ph0") {
                return Number(supportsPhaseZero());
            }
            if (functionName === "APIGroup" && format === "AITControlledApp.Start") {
                return Number(isHybridcastAvailable(document));
            }
            if (functionName === "AITTransportMethod") {
                const supported = (format === "XML" && transport === "HTTP") ||
                    (format === "Section" && transport === "DataCarousel");
                return Number(supported && isHybridcastAvailable(document));
            }
        }
        return yield* upstreamCall(ctx, self, [sProvider, functionName, ...options], caller);
    });
}
