module.exports = function enableNativeBroadcastNavigation(source) {
    const patches = [
        [
            'if (!k(q, i.location.href))\n    throw new Error(`Broadcast base URL must be same-origin: ${q.href}`);',
            'if (!k(q, i.location.href) && q.protocol !== "kiririn-mmt:")\n    throw new Error(`Broadcast base URL must be same-origin: ${q.href}`);',
        ],
        [
            'const q = this.resolveRuntimeUrl(e), t = k(q, this.target.location.href);\n      return !/^https?:$/.test(q.protocol) && !t || !t && !this.allowExternalNetwork ? null :',
            'const q = this.resolveRuntimeUrl(e), t = k(q, this.target.location.href), nativeBroadcast = q.protocol === "kiririn-mmt:" && _e(q, this.boundary.broadcastBaseUrl);\n      return !/^https?:$/.test(q.protocol) && !t && !nativeBroadcast || !t && !nativeBroadcast && !this.allowExternalNetwork ? null :',
        ],
        [
            'startDocument() {\n    const e = this.target.nhksh;',
            'startDocument() {\n    if (!k(this.boundary.broadcastBaseUrl, this.target.location.href)) return;\n    const e = this.target.nhksh;',
        ],
    ];
    for (const [before, after] of patches) {
        if (source.split(before).length !== 2) {
            throw new Error('libaribhtml5 native navigation integration changed');
        }
        source = source.replace(before, after);
    }
    return source;
};
