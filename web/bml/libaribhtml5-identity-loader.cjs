module.exports = function removeDemoReceiverIdentity(source) {
    const identifier = '"4194c4ae4730"';
    if (source.split(identifier).length !== 2) {
        throw new Error("libaribhtml5 demo receiver identity changed");
    }
    return source.replace(identifier, "null");
};
