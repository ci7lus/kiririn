export type HybridcastAITOperation =
    | { operation: "prefetch" | "query"; uri: string }
    | { operation: "launch"; uri: string; organization: string; application: string; greg?: string[] };

export type HybridcastAITMessage =
    | { operation: "document"; document: number }
    | (HybridcastAITOperation & { document: number });

let documentIdentity = 0;
let registration = Promise.resolve<unknown>(null);
let enabled = false;

export function setHybridcastAvailability(available: boolean): void {
    enabled = available;
}

export function currentHybridcastDocument(): number {
    return documentIdentity;
}

export function isHybridcastAvailable(document: number): boolean {
    return document > 0 && document === documentIdentity && enabled &&
        window.kiririnBMLConfig?.internetAccess === true &&
        window.webkit?.messageHandlers?.hybridcastAIT != null;
}

async function postAIT(message: HybridcastAITMessage): Promise<unknown> {
    try {
        return await window.webkit?.messageHandlers?.hybridcastAIT?.postMessage(message);
    } catch {
        return null;
    }
}

export function advanceHybridcastDocument(): void {
    registration = postAIT({ operation: "document", document: ++documentIdentity });
}

export async function requestHybridcastAIT(document: number, operation: HybridcastAITOperation): Promise<unknown> {
    await registration;
    if (!isHybridcastAvailable(document)) return null;
    return await postAIT({ ...operation, document });
}
