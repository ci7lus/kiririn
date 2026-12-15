const fs = require("node:fs");
const path = require("node:path");
const webpack = require("webpack");
const config = require("../webpack.config.js");

const root = path.resolve(__dirname, "..");

function compile(options) {
    return new Promise((resolve, reject) => {
        const compiler = webpack({ ...config, mode: "development", context: root, devtool: false, ...options });
        compiler.run((error, stats) => compiler.close(closeError => {
            if (error || closeError) return reject(error ?? closeError);
            if (stats.hasErrors()) return reject(new Error(stats.toString({ all: false, errors: true })));
            resolve();
        }));
    });
}

async function loadRuntime(source) {
    const directory = fs.mkdtempSync(path.join(root, ".runtime-"));
    try {
        const entry = path.join(directory, "entry.js");
        fs.writeFileSync(entry, source);
        await compile({ entry, output: { path: directory, filename: "runtime.cjs", library: { type: "commonjs2" } } });
        return require(path.join(directory, "runtime.cjs"));
    } finally {
        fs.rmSync(directory, { recursive: true, force: true });
    }
}

async function buildReceiverFixture(directory) {
    const filename = "hybridcast-receiver.js";
    await compile({
        entry: config.entry["hybridcast-receiver"],
        output: { path: path.resolve(directory), filename },
    });
    return path.join(directory, filename);
}

module.exports = { loadRuntime, buildReceiverFixture };
