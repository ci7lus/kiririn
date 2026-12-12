module.exports = function initialBMLStartup(source) {
    const gate = 'this.resources.addEventListener("moduleupdated", (event) => {\n' +
        '            const { componentId, moduleId } = event.detail;\n' +
        '            if (this.resources.activeDocument == null) {';
    if (source.split(gate).length !== 2) {
        throw new Error("web-bml initial startup changed");
    }
    return source.replace(gate, gate.replace("activeDocument == null", "activeDocument == null && window.kiririnBMLConfig?.startup == null"));
};
