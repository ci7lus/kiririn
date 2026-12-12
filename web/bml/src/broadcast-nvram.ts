import areas from "../../../kiririn/Features/Player/DataBroadcast/HybridcastNVRAMAreas.json";
import {
    BinaryTableType, BinaryTableUnit, parseBinaryStructure, readBinaryFields, writeBinaryFields,
} from "../../web-bml/client/binary_table";

type Address = { prefix: string; block: number; affiliation?: number; network?: number };
type BroadcastAuthority = {
    network?: number | null;
    affiliations?: number[] | null;
};
type Access = { kind: "shared"; key: string; size: number } | { kind: "denied" | "legacy" };

function parseAddress(uri: unknown): Address | undefined {
    if (typeof uri !== "string" || uri.length > 96) return;
    const match = /^nvram:\/\/(?:(?<aff>[\da-fA-F]{2});)?(?:(?<onid>[\da-fA-F]{4});)?(?<prefix>[\w~]+(?:\/\w+)?)\/(?<block>\d+)$/.exec(uri);
    const fields = match?.groups;
    if (!fields || match[0] !== uri) return;
    return {
        prefix: fields.prefix, block: Number(fields.block),
        affiliation: fields.aff === undefined ? undefined : Number.parseInt(fields.aff, 16),
        network: fields.onid === undefined ? undefined : Number.parseInt(fields.onid, 16),
    };
}

export function canonicalNVRAMURI(uri: unknown, network: number): string | undefined {
    if (uri === "nvram://receiverinfo/zipcode" || uri === "nvram://receiverinfo/prefecture" || uri === "nvram://receiverinfo/regioncode") return uri;
    const address = parseAddress(uri);
    if (!address || (address.network !== undefined && address.network !== network)) return;
    const affiliation = address.affiliation?.toString(16).padStart(2, "0");
    return `nvram://${affiliation === undefined ? "" : affiliation + ";"}${address.prefix}/${address.block}`;
}

export function resolveBMLNVRAM(uri: string, authority: BroadcastAuthority): Access {
    if (typeof uri !== "string" || !uri.startsWith("nvram://")) return { kind: "legacy" };
    const slash = uri.indexOf("/", "nvram://".length);
    const namespace = uri.slice("nvram://".length, slash === -1 ? uri.length : slash);
    const prefix = namespace.slice(namespace.lastIndexOf(";") + 1);
    const area = areas.find(area => area.prefix === prefix);
    if (!area) return { kind: "legacy" };
    const address = parseAddress(uri);
    if (!address || address.prefix !== prefix || address.block < area.first || address.block > area.last ||
        (address.network !== undefined && address.network !== authority.network)) return { kind: "denied" };
    let id: number | null | undefined;
    if (area.namespace === "affiliation_id") {
        id = address.affiliation;
        if (id === undefined || !authority.affiliations?.includes(id)) return { kind: "denied" };
    } else {
        if (address.affiliation !== undefined) return { kind: "denied" };
        id = authority.network;
        if (id == null) return { kind: "denied" };
    }
    const key = new URLSearchParams({ [area.namespace]: String(id), prefix: area.prefix, block: String(address.block) });
    return { kind: "shared", key: key.toString(), size: area.size };
}

function boundedFields(structure: unknown, size: number) {
    if (typeof structure !== "string" || structure.length > 512) return;
    const fields = parseBinaryStructure(structure);
    if (!fields || fields.length > 64) return;
    let bits = 0;
    for (const field of fields) {
        if (field.unit === BinaryTableUnit.Variable && (field.length > 4 ||
            (field.type !== BinaryTableType.String && field.type !== BinaryTableType.ZipCode))) return;
        bits += field.length * (field.unit === BinaryTableUnit.Bit ? 1 : 8);
        if (bits > size * 8) return;
    }
    return fields;
}

export function readPersistentFields(
    bytes: Uint8Array, structure: unknown, decode: Parameters<typeof readBinaryFields>[2],
): unknown[] | null {
    const fields = boundedFields(structure, bytes.length);
    if (!fields) return null;
    let end = 0;
    for (const field of fields) {
        if (field.unit === BinaryTableUnit.Variable) {
            if (end % 8 !== 0 || end / 8 + field.length > bytes.length) return null;
            let length = 0;
            for (let byte = 0; byte < field.length; byte++) length = length * 256 + bytes[end / 8 + byte];
            end += (field.length + length) * 8;
        } else {
            end += field.length * (field.unit === BinaryTableUnit.Bit ? 1 : 8);
        }
        if (end > bytes.length * 8) return null;
    }
    try { return readBinaryFields(bytes, fields, decode)[0]; } catch { return null; }
}

export function writePersistentFields(
    data: unknown, structure: unknown, size: number, encode: Parameters<typeof writeBinaryFields>[2],
): Uint8Array | undefined {
    const fields = boundedFields(structure, size);
    if (!fields || !Array.isArray(data) || data.length > 64 ||
        fields.filter(field => field.type !== BinaryTableType.Pad).length > data.length || data.some(value =>
        typeof value === "string" ? value.length > 4096 : typeof value === "number" ? !Number.isFinite(value) : typeof value !== "boolean")) return;
    try {
        const bytes = writeBinaryFields(data, fields, encode);
        if (bytes.length <= size) return bytes;
    } catch {}
}

export function decodeNVRAM(value: unknown, maxSize: number): Uint8Array | undefined {
    if (typeof value !== "string" || value.length > Math.ceil(maxSize / 3) * 4) return;
    try {
        const decoded = atob(value);
        if (decoded.length <= maxSize) return Uint8Array.from(decoded, character => character.charCodeAt(0));
    } catch {}
}
