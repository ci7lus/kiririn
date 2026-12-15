import type { BroadcasterDatabase } from "../../web-bml/client/broadcaster_database";
import type { NVRAM } from "../../web-bml/client/nvram";
import { Profile, type Resources } from "../../web-bml/client/resource";
import { getTextDecoder, getTextEncoder } from "../../web-bml/client/text";
import { decodeNVRAM, readPersistentFields, resolveBMLNVRAM, writePersistentFields } from "./broadcast-nvram";

export const nvramPrefix = "nvram_";

export function installBMLNVRAM(nvram: NVRAM, resources: Resources, broadcasterDatabase: BroadcasterDatabase): void {
    const resolve = (uri: string) => {
        if (resources.profile !== Profile.TrProfileA) return { kind: "legacy" } as const;
        const network = resources.originalNetworkId;
        const affiliations = broadcasterDatabase.getAffiliationIdList(network, 255);
        return resolveBMLNVRAM(uri, { network, affiliations });
    };
    const read = nvram.readPersistentArray.bind(nvram);
    nvram.readPersistentArray = (uri, structure) => {
        const access = resolve(uri);
        if (access.kind === "legacy") return read(uri, structure);
        if (access.kind !== "shared") return null;
        try {
            const bytes = new Uint8Array(access.size);
            const stored = decodeNVRAM(localStorage.getItem(nvramPrefix + access.key), access.size);
            if (stored) bytes.set(stored);
            return readPersistentFields(bytes, structure, getTextDecoder(resources.profile));
        } catch { return null; }
    };
    const write = nvram.writePersistentArray.bind(nvram);
    nvram.writePersistentArray = (uri, structure, data, period, force) => {
        const access = resolve(uri);
        if (access.kind === "legacy") return write(uri, structure, data, period, force);
        if (access.kind !== "shared") return NaN;
        const bytes = writePersistentFields(data, structure, access.size, getTextEncoder(resources.profile));
        if (!bytes) return NaN;
        try {
            localStorage.setItem(nvramPrefix + access.key, btoa(String.fromCharCode(...bytes)));
            return bytes.length;
        } catch { return NaN; }
    };
    const check = nvram.checkAccessInfoOfPersistentArray.bind(nvram);
    nvram.checkAccessInfoOfPersistentArray = uri => {
        const access = resolve(uri);
        return access.kind === "legacy" ? check(uri) : access.kind === "shared" ? 2 : 0;
    };
}
