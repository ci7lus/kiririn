import { installRuntime, type RuntimeOptions, type RuntimeWindow, type RuntimeEvent, type RuntimeEventSelector } from "libaribhtml5";
import { createNativeResourceStore } from "./resource-store";
import { receiverManufacturerID } from "./receiver-manufacturer";

type Configuration = {
    document: string;
    broadcastBaseUrl: string;
    broadcastSchemes?: RuntimeOptions["broadcastSchemes"];
    allowsInternet: boolean;
    recorded?: boolean;
    application: RuntimeOptions["application"];
};

declare global {
    interface Window {
        kiririnHTML5: {
            install(configuration: Configuration): void;
            receive(message: Record<string, unknown>): void;
            key(down: boolean, code: number): void;
        };
    }
}

let runtimeID: string | undefined;
let configuration: Configuration;
let broadcastTime: number | undefined;
const presentation = new Map<string, Record<string, unknown>>();
type EventCallback = (event: RuntimeEvent) => void;
const registrations = new Map<string, { selector: RuntimeEventSelector; callbacks: Set<EventCallback> }>();

function selectorKey(selector: RuntimeEventSelector) {
    return JSON.stringify([selector.source?.original_network_id, selector.source?.tlv_stream_id,
        selector.source?.service_id, selector.source?.event_message_tag,
        selector.message_group_id, selector.message_id, selector.message_version]);
}

function post(message: Record<string, unknown>) {
    const operation = message.operation;
    if (operation === "layout" || operation === "screen-size" || operation === "application-presentation" || operation === "stage-style") {
        presentation.set(operation, message);
    }
    window.webkit?.messageHandlers?.html5Host?.postMessage({ ...message, document: configuration.document });
}

function receive(message: Record<string, unknown>) {
    if (message.event === "refresh-presentation") {
        if (runtimeID !== undefined) post({ operation: "runtime-ready" });
        for (const operation of ["screen-size", "layout", "stage-style", "application-presentation"]) {
            const value = presentation.get(operation);
            if (value) post(value);
        }
        reportSubscriptions();
        return;
    }
    if (message.event === "clock") {
        broadcastTime = typeof message.milliseconds === "number" ? message.milliseconds : undefined;
        return;
    }
    if (message.event === "program-info" && message.value && typeof message.value === "object") {
        const value: Record<string, unknown> = { ...message.value };
        for (const key of ["start_time", "f_start_time"]) {
            const time = value[key];
            if (typeof time === "number") value[key] = new Date(time);
        }
        message = { ...message, value };
    }
    window.postMessage({ ...message, type: "arib-host", runtimeId: runtimeID }, location.origin);
}

function reportSubscriptions() {
    const tags = new Set<number>();
    let allTags = false;
    for (const { selector } of registrations.values()) {
        const tag = selector.source?.event_message_tag;
        if (tag === undefined) allTags = true;
        else tags.add(tag);
    }
    post({ operation: "events", tags: [...tags], allTags });
}

window.kiririnHTML5 = {
    receive,
    key(down, code) {
        const event = new KeyboardEvent(down ? "keydown" : "keyup", { bubbles: true, cancelable: true });
        Object.defineProperties(event, { keyCode: { value: code }, which: { value: code } });
        (document.activeElement ?? document.body ?? document).dispatchEvent(event);
    },
    install(value) {
        configuration = value;
        window.addEventListener("message", event => {
            if (event.source !== window || event.origin !== location.origin || event.data?.type !== "arib-runtime") return;
            const message = event.data;
            if (message.event === "installed") runtimeID = message.runtimeId;
            if (message.runtimeId !== runtimeID) return;
            post({ ...message, operation: message.event });
        });
        const options: RuntimeOptions = {
            broadcastBaseUrl: value.broadcastBaseUrl,
            broadcastSchemes: value.broadcastSchemes,
            allowExternalNetwork: value.allowsInternet,
            application: value.application,
            systemInformation: { makerid: receiverManufacturerID },
            getInputSource: () => value.recorded ? "recorded" : "onair",
            now: () => broadcastTime ?? Date.now(),
            mediaPlaneAdapter: {
                renderMode: "external",
                mountMediaPlane(_object, plane) { post({ operation: "layout", plane }); },
                updateMediaPlane(_object, plane) { post({ operation: "layout", plane }); },
                unmountMediaPlane() { post({ operation: "layout", plane: null }); },
            },
            resourceStore: createNativeResourceStore(message => {
                const bridge = window.webkit?.messageHandlers?.html5Cache;
                if (!bridge) return Promise.reject(new Error("Native resource cache unavailable"));
                return bridge.postMessage({ ...message, document: value.document });
            }),
        };
        installRuntime(window as RuntimeWindow, options);
        const stream = (navigator as Navigator & {
            receiverDevice: { streamEvent: {
                addGeneralEventMessageListener(selector: RuntimeEventSelector, callback: EventCallback): boolean;
                removeGeneralEventMessageListener(selector?: RuntimeEventSelector, callback?: EventCallback): boolean;
            } };
        }).receiverDevice.streamEvent;
        const add = stream.addGeneralEventMessageListener.bind(stream);
        const remove = stream.removeGeneralEventMessageListener.bind(stream);
        stream.addGeneralEventMessageListener = (selector, callback) => {
            if (!add(selector, callback)) return false;
            const key = selectorKey(selector);
            const callbacks = registrations.get(key)?.callbacks ?? new Set<EventCallback>();
            callbacks.add(callback);
            registrations.set(key, { selector, callbacks });
            reportSubscriptions();
            return true;
        };
        stream.removeGeneralEventMessageListener = (selector, callback) => {
            const result = remove(selector, callback);
            for (const [key, { callbacks }] of registrations) {
                if (selector && selectorKey(selector) !== key) continue;
                if (callback) callbacks.delete(callback);
                if (!callback || callbacks.size === 0) registrations.delete(key);
            }
            reportSubscriptions();
            return result;
        };
        receive({ event: "receiver-input-state", active: true });
    },
};
