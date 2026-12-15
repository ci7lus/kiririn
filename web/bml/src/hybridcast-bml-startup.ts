import type { ComponentPMT, ModuleDownloadedMessage, ModuleListUpdatedMessage, ProgramInfoMessage, ResponseMessage } from "../../web-bml/server/ws_api";

export type BMLStartup = {
    service: { originalNetworkID: number; transportStreamID: number; serviceID: number };
    componentTag?: number;
    moduleID?: number;
    resourceName?: string;
};

type Download = Pick<ModuleDownloadedMessage, "dataEventId" | "version"> & {
    names: (string | null)[];
};
type StartupState = { kind: "waiting" } | { kind: "loading"; document: string } | { kind: "complete" };

export class HybridcastBMLStartup {
    private program?: ProgramInfoMessage;
    private components?: ComponentPMT[];
    private lists = new Map<number, ModuleListUpdatedMessage>();
    private downloads = new Map<number, Download>();
    private state: StartupState = { kind: "waiting" };

    constructor(
        private readonly target: BMLStartup,
        private readonly entryComponent: () => number,
        private readonly launch: (document: string) => void,
        private readonly complete: (succeeded: boolean) => void,
        private readonly cached: (document: string) => boolean,
    ) {}

    receive(message: ResponseMessage): void {
        if (this.state.kind !== "waiting") return;
        const moduleID = this.target.moduleID ?? 0;
        switch (message.type) {
            case "programInfo": this.program = message; break;
            case "pmt":
                for (const previous of this.components ?? []) {
                    if (!message.components.some(component => component.componentId === previous.componentId && component.pid === previous.pid)) {
                        this.lists.delete(previous.componentId);
                        this.downloads.delete(previous.componentId);
                    }
                }
                this.components = message.components;
                break;
            case "moduleListUpdated": this.lists.set(message.componentId, message); break;
            case "moduleDownloaded":
                if (message.moduleId === moduleID) {
                    this.downloads.set(message.componentId, {
                        dataEventId: message.dataEventId, version: message.version,
                        names: message.files.map(file => file.contentLocation?.toLowerCase() ?? null),
                    });
                }
                break;
            default: return;
        }
        const program = this.program;
        if (program?.originalNetworkId == null || program.serviceId == null) return;
        const { originalNetworkID, transportStreamID, serviceID } = this.target.service;
        if (program.originalNetworkId !== originalNetworkID || program.serviceId !== serviceID ||
            (program.transportStreamId != null && program.transportStreamId !== transportStreamID)) {
            this.fail();
            return;
        }
        if (!this.components) return;
        const componentTag = this.target.componentTag ?? this.entryComponent();
        if (!this.components.some(component => component.componentId === componentTag && component.streamType === 0x0d)) {
            this.fail();
            return;
        }
        const list = this.lists.get(componentTag);
        if (!list) return;
        const module = list.modules.find(entry => entry.id === moduleID);
        if (!module) {
            this.fail();
            return;
        }
        const download = this.downloads.get(componentTag);
        if (!download || download.version !== module.version || download.dataEventId !== list.dataEventId) return;
        const resource = this.target.resourceName?.toLowerCase() ?? (download.names.includes("startup.bml") ? "startup.bml" : null);
        if (!download.names.includes(resource)) {
            this.fail();
            return;
        }
        const path = `/${componentTag.toString(16).padStart(2, "0")}/${moduleID.toString(16).padStart(4, "0")}`;
        const document = resource === null ? path : `${path}/${encodeURIComponent(resource)}`;
        if (!this.cached(document)) return;
        this.state = { kind: "loading", document: decodeURI(document.toLowerCase()) };
        this.launch(document);
    }

    didLoad(document: string | null): boolean {
        if (this.state.kind !== "loading" || document !== this.state.document) return false;
        this.state = { kind: "complete" };
        this.complete(true);
        return true;
    }

    fail(): void {
        if (this.state.kind === "complete") return;
        this.state = { kind: "complete" };
        this.complete(false);
    }
}
