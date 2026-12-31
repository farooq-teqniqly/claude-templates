import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "{{PACKAGE_NAME}}",
    compatibilityDate: "2026-10-26",
    entrypoint: "src/index.js",
    observability: {
      enabled: true,
    },
    // Static files are served directly; the Worker runs only for /api/*. The directory is set
    // in wrangler.config.ts.
    assets: {
      runWorkerFirst: ["/api/*"],
      // Unknown static paths return 404. SPA apps should add:
      // notFoundHandling: "single-page-application",
    },
  },
});
