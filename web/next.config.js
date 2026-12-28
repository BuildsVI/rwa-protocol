/** @type {import('next').NextConfig} */
const nextConfig = {
  reactStrictMode: true,

  // NOTE — deliberately no custom `webpack` function.
  //
  // The wallet stack (RainbowKit -> wagmi -> @base-org/account ->
  // @coinbase/cdp-sdk) statically imports the @x402 payment adapters. They are
  // now real dependencies in package.json, which is why nothing needs to be
  // stubbed here.
  //
  // Adding a `webpack(config)` hook at all makes Next 15.5.23's
  // minify-webpack-plugin fail with "WebpackError is not a constructor" — an
  // error whose own reporter is broken, so it surfaces with no useful message.
  // The build compiles and prerenders fine; only minification dies. If you
  // ever need a webpack override here, verify `npm run build` still minifies
  // rather than trusting that compilation succeeded.

  eslint: {
    // Lint runs as its own step; a lint warning should not block a deploy.
    ignoreDuringBuilds: true
  },

  async headers() {
    return [
      {
        source: "/:path*",
        headers: [
          { key: "X-Content-Type-Options", value: "nosniff" },
          { key: "X-Frame-Options", value: "DENY" },
          { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
          {
            key: "Permissions-Policy",
            value: "camera=(), microphone=(), geolocation=(), payment=()"
          }
        ]
      }
    ];
  }
};

module.exports = nextConfig;
