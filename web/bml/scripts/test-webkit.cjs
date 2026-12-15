const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");
const { execFileSync, execFile } = require("node:child_process");
const { promisify } = require("node:util");

const root = path.resolve(__dirname, "../../..");
const broadcast = "kiririn/Features/Player/DataBroadcast";
const run = promisify(execFile);

async function main() {
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), "kiririn-webkit-"));
    const server = http.createServer((_request, response) => {
        response.writeHead(200, { "Content-Type": "text/html" });
        response.end("<!doctype html><title>Communication fixture</title>");
    });
    async function check(name, args = [], sources = []) {
        const binary = path.join(directory, name);
        execFileSync("swiftc", ["-parse-as-library", "-module-cache-path", path.join(directory, "modules"),
            ...sources, `web/bml/tests/${name}.swift`, "-o", binary], { cwd: root, stdio: "inherit" });
        const { stdout } = await run(binary, args, { cwd: root, timeout: 60_000 });
        process.stdout.write(stdout);
    }

    try {
        await new Promise((resolve, reject) => {
            server.once("error", reject);
            server.listen(0, "127.0.0.1", resolve);
        });
        const entry = `http://127.0.0.1:${server.address().port}/communication.html`;
        await check("html5-navigation", ["web/bml/dist/html5.js", entry]);
        await check("hybridcast-bml-return");
        await check("hybridcast-compositing", [], [`${broadcast}/HybridcastHTMLView.swift`]);
    } finally {
        server.close();
        fs.rmSync(directory, { recursive: true, force: true });
    }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
