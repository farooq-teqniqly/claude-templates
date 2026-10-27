// Runs from the npm `prepare` script: points git at the versioned hooks. Outside a git
// checkout (a tarball, a CI cache restore) there is nothing to configure, so a failure is
// reported and swallowed instead of failing `npm install`.
import { spawnSync } from "node:child_process";

const result = spawnSync("git", ["config", "core.hooksPath", ".githooks"], { stdio: "ignore" });

if (result.status !== 0) {
  console.warn("install-hooks: not a git checkout, core.hooksPath left unset.");
}
