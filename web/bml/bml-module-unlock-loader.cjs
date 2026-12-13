module.exports = function removeEmptyModuleRequests(source) {
    // web-bmlではmoduleRequests.sizeで受信中か判定されるため、
    // unlockModuleとunlockModulesで最後の要求が取り消されたらキーも削除する。
    for (const map of ["component.moduleRequests", "moduleRequests"]) {
        const target = ` ${map}.set(moduleId, moduleReq.filter(`;
        if (source.split(target).length !== 2) {
            throw new Error(`web-bml module cancellation changed: ${map}`);
        }
        source = source.replace(target, ` storeModuleRequests(${map}, moduleId, moduleReq.filter(`);
    }
    return source + `
function storeModuleRequests(requests: Map<number, ModuleRequest[]>, moduleId: number, remaining: ModuleRequest[]) {
    if (remaining.length === 0) requests.delete(moduleId);
    else requests.set(moduleId, remaining);
}
`;
};
