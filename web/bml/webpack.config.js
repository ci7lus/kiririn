const path = require("path");
const webpack = require("webpack");

module.exports = {
  entry: {
    bml: "./src/index.ts",
  },
  output: {
    path: path.resolve(__dirname, "dist"),
    filename: "[name].js",
  },
  module: {
    rules: [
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
  // hidden-source-map emits the .map without the sourceMappingURL comment, so
  // WKWebView's inspector doesn't try (and fail, on file:// origin) to load it.
  devtool: "hidden-source-map",
  plugins: [
    // The PMT section parser in @chinachu/aribts uses the global Buffer.
    new webpack.ProvidePlugin({ Buffer: ["buffer", "Buffer"] }),
  ],
};

if (process.env.NODE_ENV == null) {
  module.exports.mode = "development";
}
