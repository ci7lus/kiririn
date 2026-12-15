import type { RuntimeOptions } from "libaribhtml5";

type ResourceCacheOperation =
    | { operation: "open" }
    | { operation: "store"; request: string; url: string }
    | { operation: "cancel"; request: string }
    | { operation: "release"; url: string };
export type ResourceCacheRequest = ResourceCacheOperation & { page: string };

export function createNativeResourceStore(
    post: (message: ResourceCacheRequest) => Promise<unknown>,
): NonNullable<RuntimeOptions["resourceStore"]> {
    let sequence = 0;
    const page = `${Date.now()}:${Math.random()}`;
    const send = (message: ResourceCacheOperation) => post({ ...message, page });
    const ready = send({ operation: "open" });
    void ready.catch(() => {});
    return {
        async store(url, { signal }) {
            if (signal.aborted) throw new DOMException("Resource storage cancelled", "AbortError");
            if (new URL(url).protocol !== "kiririn-mmt:") {
                const response = await fetch(url, { signal, cache: "no-store" });
                if (!response.ok) throw new Error(`Broadcast resource HTTP ${response.status}`);
                await response.arrayBuffer();
                return;
            }
            await ready;
            if (signal.aborted) throw new DOMException("Resource storage cancelled", "AbortError");
            const request = String(++sequence);
            await new Promise<void>((resolve, reject) => {
                const cleanup = () => signal.removeEventListener("abort", abort);
                const abort = () => {
                    cleanup();
                    reject(new DOMException("Resource storage cancelled", "AbortError"));
                    try { void send({ operation: "cancel", request }).catch(() => {}); } catch { /* The document may have closed. */ }
                };
                signal.addEventListener("abort", abort, { once: true });
                try {
                    void send({ operation: "store", request, url }).then(
                        () => { cleanup(); resolve(); },
                        error => { cleanup(); reject(error); },
                    );
                } catch (error) { cleanup(); reject(error); }
            });
        },
        async release(url) {
            if (new URL(url).protocol === "kiririn-mmt:") {
                await ready;
                await send({ operation: "release", url });
            }
        },
    };
}
