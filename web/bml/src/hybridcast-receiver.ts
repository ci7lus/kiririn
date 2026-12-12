import { receiverManufacturerID } from "./receiver-manufacturer";
import { canonicalNVRAMURI, decodeNVRAM, readPersistentFields, writePersistentFields } from "./broadcast-nvram";
import { decodeEUCJP, encodeEUCJP } from "../../web-bml/client/euc_jp";

type ReceiverOperation =
    | { operation: "receiverStorage"; uri: string; value: string }
    | { operation: "receiverGreg"; index: number; value: string };
type Service = { original_network_id: number; transport_stream_id?: number; service_id: number };
type Program = Service & {
    event_id?: number;
    start_time?: number;
    f_start_time?: number;
    f_event_id?: number;
    duration?: number;
    f_duration?: number;
    name?: string;
    desc?: string;
    event_extended_text?: string;
    f_name?: string;
    f_desc?: string;
};
type EventSource = Service & { component_tag: number };
type GeneralEvent = {
    es_ref: EventSource;
    message_group_id: number;
    message_id: number;
    message_version: number;
    private_data_byte: string;
};
type Selector = Partial<EventSource> & {
    message_group_id?: number; message_id?: number; message_version?: number;
};
type GeneralListener = { selector: Selector; callback: (event: GeneralEvent) => void; versions: Map<number, number> };
type ProgramUpdate = (event: { event_id?: number }) => void;
type CompanionTextListener = (text: string | null, device: object) => void;
type Incoming =
    | { kind: "program"; program: Program }
    | { kind: "generalEvent"; event: GeneralEvent }
    | { kind: "reset" };

declare global {
    interface Window {
        __kiririnHybridcastBridgeSend?: (message: ReceiverOperation) => void;
        kiririnHybridcastReceiver: {
            install(configuration: unknown): void;
            receive(message: unknown): void;
        };
    }
    interface Navigator {
        bmlCompat?: { browserPseudo: { Greg: string[] } };
    }
}

function record(value: unknown): value is Record<string, unknown> {
    return value !== null && typeof value === "object" && !Array.isArray(value);
}

function uint(value: unknown, max: number): value is number {
    return typeof value === "number" && Number.isInteger(value) && value >= 0 && value <= max;
}

function parseProgram(value: unknown, service: Service): Program {
    const program: Program = { ...service };
    if (!record(value)) return program;
    for (const field of ["event_id", "f_event_id"] satisfies (keyof Program)[]) {
        const item = value[field];
        if (uint(item, 0xffff)) program[field] = item;
    }
    for (const field of ["start_time", "f_start_time", "duration", "f_duration"] satisfies (keyof Program)[]) {
        const item = value[field];
        if (typeof item === "number" && Number.isFinite(item)) program[field] = item;
    }
    for (const field of ["name", "desc", "event_extended_text", "f_name", "f_desc"] satisfies (keyof Program)[]) {
        const item = value[field];
        if (typeof item === "string") program[field] = item;
    }
    return program;
}

function decodeBase64(value: unknown, maxBytes: number): Uint8Array | undefined {
    if (typeof value !== "string" || value.length > Math.ceil(maxBytes / 3) * 4) return;
    try {
        const decoded = atob(value);
        if (decoded.length <= maxBytes) return Uint8Array.from(decoded, char => char.charCodeAt(0));
    } catch {}
}

function parseIncoming(value: unknown, documentID: string, service: Service): Incoming | undefined {
    if (!record(value) || value.document !== documentID) return;
    switch (value.kind) {
        case "program":
            return { kind: "program", program: parseProgram(value.program, service) };
        case "generalEvent": {
            if (!uint(value.componentTag, 255) || !uint(value.groupID, 0x0fff) || !uint(value.packedMessageID, 0xffff)) return;
            const bytes = decodeBase64(value.privateData, 4096);
            if (!bytes) return;
            return { kind: "generalEvent", event: {
                es_ref: { ...service, component_tag: value.componentTag },
                message_group_id: value.groupID,
                message_id: value.packedMessageID >> 8,
                message_version: value.packedMessageID & 255,
                private_data_byte: decodeEUCJP(bytes),
            } };
        }
        case "reset":
            return { kind: "reset" };
    }
}

function parseSelector(value: unknown): Selector | undefined {
    if (!record(value)) return;
    const selector: Selector = {};
    const ref = value.es_ref;
    if (ref !== undefined) {
        if (!record(ref)) return;
        const fields = ["original_network_id", "transport_stream_id", "service_id", "component_tag"] satisfies (keyof EventSource)[];
        if (Object.keys(ref).some(key => !fields.some(field => field === key))) return;
        for (const field of fields) {
            const item = ref[field];
            if (item === undefined) continue;
            if (!uint(item, field === "component_tag" ? 255 : 0xffff)) return;
            selector[field] = item;
        }
    }
    for (const field of ["message_group_id", "message_id", "message_version"] satisfies (keyof Selector)[]) {
        const item = value[field];
        if (item === undefined) continue;
        if (!uint(item, field === "message_group_id" ? 0x0fff : 255)) return;
        selector[field] = item;
    }
    return selector;
}

function matches(selector: Selector, event: Selector) {
    const fields = ["original_network_id", "transport_stream_id", "service_id", "component_tag",
        "message_group_id", "message_id", "message_version"] satisfies (keyof Selector)[];
    return fields.every(key => selector[key] === undefined || selector[key] === event[key]);
}

function invoke<T>(callback: (value: T) => void, value: T) {
    try { callback(value); } catch {}
}

function installReceiverDevice(getProgram: () => Program, isActive: () => boolean) {
    const generalListeners: GeneralListener[] = [];
    const programListeners = new Set<ProgramUpdate>();
    const companionListeners = new Set<CompanionTextListener>();
    Object.defineProperty(navigator, "receiverDevice", { value: Object.freeze({
        getSystemInformation(query: unknown) {
            return query === null ? {
                makerid: receiverManufacturerID, modelname: "KIRI-R1N", browsername: "WebKit",
                browserversion: /\bAppleWebKit\/([\d.]+)/.exec(navigator.userAgent)?.[1] ?? "",
            } : null;
        },
        getCurrentEventInformation(callback: (value: unknown) => void) {
            if (typeof callback !== "function") return;
            const { start_time, f_start_time, ...program } = getProgram();
            invoke(callback, {
                ...program,
                ...(start_time !== undefined ? { start_time: new Date(start_time) } : {}),
                ...(f_start_time !== undefined ? { f_start_time: new Date(f_start_time) } : {}),
            });
        },
        addCompanionDeviceTextMessageListener(listener: CompanionTextListener) {
            if (!isActive()) return;
            if (typeof listener !== "function") throw new TypeError("Invalid companion text listener");
            companionListeners.add(listener);
        },
        removeCompanionDeviceTextMessageListener(listener?: CompanionTextListener | null) {
            if (!isActive()) return;
            if (listener == null) {
                companionListeners.clear();
                return;
            }
            if (typeof listener !== "function") throw new TypeError("Invalid companion text listener");
            companionListeners.delete(listener);
        },
        streamEvent: Object.freeze({
            sourceIs(source: unknown) { return source === "onair" && isActive(); },
            addGeneralEventMessageListener(value: unknown, callback: GeneralListener["callback"]) {
                const selector = parseSelector(value);
                if (!selector || typeof callback !== "function") return false;
                if (!generalListeners.some(listener => listener.callback === callback
                    && matches(selector, listener.selector) && matches(listener.selector, selector))) {
                    generalListeners.push({ selector, callback, versions: new Map() });
                }
                return true;
            },
            removeGeneralEventMessageListener(value?: unknown, callback?: GeneralListener["callback"]) {
                const selector = value === undefined ? undefined : parseSelector(value);
                if (value !== undefined && !selector) return false;
                let removed = false;
                for (let index = generalListeners.length - 1; index >= 0; index--) {
                    const listener = generalListeners[index];
                    if (callback && callback !== listener.callback) continue;
                    if (selector && !(matches(selector, listener.selector) && matches(listener.selector, selector))) continue;
                    generalListeners.splice(index, 1);
                    removed = true;
                }
                return removed;
            },
            addEventIDUpdateListener(callback: ProgramUpdate) {
                if (typeof callback !== "function") return false;
                programListeners.add(callback);
                return true;
            },
            removeEventIDUpdateListener(callback: ProgramUpdate) {
                return programListeners.delete(callback);
            },
        }),
    }) });
    return {
        update(eventID: number | undefined) {
            for (const callback of [...programListeners]) {
                if (programListeners.has(callback)) invoke(callback, { event_id: eventID });
            }
        },
        event(event: GeneralEvent) {
            const { es_ref, private_data_byte, ...identifiers } = event;
            const fields = { ...es_ref, ...identifiers };
            const versionKey = (es_ref.component_tag << 20) | (event.message_group_id << 8) | event.message_id;
            for (const listener of [...generalListeners]) {
                if (!generalListeners.includes(listener) || !matches(listener.selector, fields)
                    || listener.versions.get(versionKey) === event.message_version) continue;
                listener.versions.set(versionKey, event.message_version);
                invoke(listener.callback, { ...event, es_ref: { ...es_ref } });
            }
        },
        reset() {
            programListeners.clear();
            generalListeners.length = 0;
            companionListeners.clear();
        },
    };
}

function installStorage(
    value: Record<string, unknown>, network: number, isActive: () => boolean,
    post: (message: ReceiverOperation) => void,
) {
    const pseudo = navigator.bmlCompat?.browserPseudo ?? { Greg: [] };
    const registers = Array.isArray(value.greg) ? value.greg : [];
    const utf8 = new TextEncoder();
    for (let index = 0; index < 64; index++) {
        const initial: unknown = registers[index];
        let current = typeof initial === "string" ? initial : "";
        Object.defineProperty(pseudo.Greg, index, {
            enumerable: true,
            get: () => current,
            set: (next: unknown) => {
                if (!isActive() || typeof next !== "string" || next === current || next.length > 768
                    || utf8.encode(next).length > 768) return;
                current = next;
                post({ operation: "receiverGreg", index, value: next });
            },
        });
    }
    const grants = new Map<string, { bytes?: Uint8Array; size: number; writable: boolean }>();
    if (record(value.storage)) {
        for (const [uri, grant] of Object.entries(value.storage)) {
            if (!record(grant) || !uint(grant.size, 64) || grant.size === 0 || typeof grant.writable !== "boolean") continue;
            const stored = decodeNVRAM(grant.value, grant.size);
            const bytes = grant.writable || stored ? new Uint8Array(grant.size) : undefined;
            if (stored && bytes) bytes.set(stored);
            grants.set(uri, { bytes, size: grant.size, writable: grant.writable });
        }
    }
    const format = new Map([
        ["nvram://receiverinfo/zipcode", "S:7B"],
        ["nvram://receiverinfo/prefecture", "U:1B"],
        ["nvram://receiverinfo/regioncode", "U:2B"],
    ]);
    const storage = {
        readPersistentArray(uri: unknown, structure?: unknown): unknown[] | null {
            if (!isActive()) return null;
            const key = canonicalNVRAMURI(uri, network);
            const bytes = key ? grants.get(key)?.bytes : undefined;
            return bytes && key ? readPersistentFields(bytes, structure ?? format.get(key), decodeEUCJP) : null;
        },
        writePersistentArray(uri: unknown, structure: unknown, data: unknown): number {
            if (!isActive()) return NaN;
            const key = canonicalNVRAMURI(uri, network);
            if (!key) return NaN;
            const grant = grants.get(key);
            if (!grant?.writable) return NaN;
            const bytes = writePersistentFields(data, structure, grant.size, encodeEUCJP);
            if (!bytes) return NaN;
            const padded = new Uint8Array(grant.size);
            padded.set(bytes);
            grant.bytes = padded;
            post({ operation: "receiverStorage", uri: key, value: btoa(String.fromCharCode(...padded)) });
            return bytes.length;
        },
    };
    Object.assign(pseudo, storage);
    if (!navigator.bmlCompat) Object.defineProperty(navigator, "bmlCompat", { value: { browserPseudo: pseudo } });
}

let receive: ((input: unknown) => void) | undefined;

Object.defineProperty(window, "kiririnHybridcastReceiver", { value: Object.freeze({
    install(value: unknown) {
        if (receive || !record(value) || typeof value.document !== "string" || !uint(value.originalNetworkID, 0xffff)
            || !uint(value.serviceID, 0xffff)) return;
        const service: Service = { original_network_id: value.originalNetworkID, service_id: value.serviceID };
        if (uint(value.transportStreamID, 0xffff)) service.transport_stream_id = value.transportStreamID;
        const documentID = value.document;
        let active = true;
        const post = (message: ReceiverOperation) => {
            if (active) window.__kiririnHybridcastBridgeSend?.(message);
        };
        let program = parseProgram(value.program, service);
        const events = installReceiverDevice(() => program, () => active);
        installStorage(value, service.original_network_id, () => active, post);
        Object.defineProperty(navigator, "capabilities", { value: Object.freeze({
            hasCapability(group: unknown, operation: unknown, mediaType: unknown) {
                if (group !== "VideoElement" || operation !== "CanPlay" || typeof mediaType !== "string") return false;
                return Boolean(document.createElement("video").canPlayType(mediaType));
            },
        }) });
        receive = input => {
            if (!active) return;
            const message = parseIncoming(input, documentID, service);
            if (!message) return;
            switch (message.kind) {
                case "program": {
                    const changed = message.program.event_id !== program.event_id;
                    program = message.program;
                    if (changed) events.update(program.event_id);
                    break;
                }
                case "generalEvent":
                    events.event(message.event);
                    break;
                case "reset":
                    events.reset();
                    active = false;
                    break;
                default: {
                    const unhandled: never = message;
                    return unhandled;
                }
            }
        };
    },
    receive(message: unknown) { receive?.(message); },
}) });
