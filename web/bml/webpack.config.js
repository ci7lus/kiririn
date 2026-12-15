const fs = require("fs");
const path = require("path");
const webpack = require("webpack");

const staticAssets = {
  "bml.html": "static/bml.html",
  "libaribhtml5.LICENSE.txt": "node_modules/libaribhtml5/LICENSE",
  "libaribhtml5.NOTICES.md": "node_modules/libaribhtml5/THIRD_PARTY_NOTICES.md",
};

module.exports = {
  entry: {
    bml: "./src/index.ts",
    html5: "./src/html5.ts",
    "hybridcast-host": ["./src/hybridcast-broadcast-plane.js", "./src/hybridcast-host.js"],
    "hybridcast-receiver": "./src/hybridcast-receiver.ts",
  },
  output: {
    path: path.resolve(__dirname, "dist"),
    filename: "[name].js",
    clean: true,
  },
  module: {
    rules: [
      {
        test: /libaribhtml5[\\/]dist[\\/]sdk[\\/]libaribhtml5\.mjs$/,
        enforce: "pre",
        use: [
          path.resolve(__dirname, "libaribhtml5-identity-loader.cjs"),
          path.resolve(__dirname, "libaribhtml5-native-navigation-loader.cjs"),
        ],
      },
      {
        test: /web-bml[\\/]client[\\/]content\.ts$/,
        enforce: "pre",
        use: path.resolve(__dirname, "initial-bml-startup-loader.cjs"),
      },
      {
        test: /web-bml[\\/]client[\\/]resource\.ts$/,
        enforce: "pre",
        use: path.resolve(__dirname, "bml-module-unlock-loader.cjs"),
      },
      {
        test: /\.tsx?$/,
        use: {
          loader: "ts-loader",
          options: {
            configFile: path.resolve(__dirname, "tsconfig.json"),
            // web-bml is vendored as-is; don't fail our build on its own type nuances.
            transpileOnly: true,
          },
        },
      },
      {
        test: /\.woff2$/,
        type: "asset/inline",
      },
    ],
  },
  resolve: {
    extensions: [".ts", ".tsx", ".js"],
    // web-bml's client/server sources live outside this package (in the
    // sibling ../web-bml submodule), so Node's default upward node_modules
    // walk from their directory never reaches ours - make it explicit.
    modules: [path.resolve(__dirname, "node_modules"), "node_modules"],
  },
  devtool: false,
  plugins: [
    function staticBroadcastAssets(compiler) {
      compiler.hooks.thisCompilation.tap("StaticBroadcastAssets", (compilation) => {
        for (const [name, file] of Object.entries(staticAssets)) {
          const source = path.resolve(__dirname, file);
          compilation.fileDependencies.add(source);
          compilation.emitAsset(name, new webpack.sources.RawSource(fs.readFileSync(source)));
        }
      });
    },
    // Extend the ES2 binding used by BMLBrowser without patching web-bml.
    new webpack.NormalModuleReplacementPlugin(/^\.\/es2_binding$/, (resource) => {
      const interpreter = path.resolve(__dirname, "../web-bml/client/interpreter/es2_interpreter.ts");
      if (resource.contextInfo.issuer === interpreter) {
        resource.request = path.resolve(__dirname, "src/hybridcast-es2-binding.ts");
      }
    }),
    // The PMT section parser in @chinachu/aribts uses the global Buffer.
    new webpack.ProvidePlugin({ Buffer: ["buffer", "Buffer"] }),
  ],
};

if (process.env.NODE_ENV == null) {
  module.exports.mode = "development";
}
