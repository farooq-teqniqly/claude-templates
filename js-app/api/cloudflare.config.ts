import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "{{PACKAGE_NAME}}",
    compatibilityDate: "2026-10-26",
    entrypoint: "src/index.js",
    observability: {
      enabled: true,
    },
  },
});
