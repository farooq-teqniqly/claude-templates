// Dev-only static file server for src/web, built on Node built-ins so the front-end needs no
// dependency or build step. Usage: node scripts/serve.js [port]
import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, join, normalize, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = resolve(fileURLToPath(new URL("../src/web", import.meta.url)));
const PORT = Number(process.argv[2] ?? process.env.PORT ?? 8080);
const CONTENT_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".ico": "image/x-icon",
};

const server = createServer(async (request, response) => {
  const { pathname } = new URL(request.url, "http://localhost");
  let decoded;
  try {
    decoded = decodeURIComponent(pathname);
  } catch {
    response.writeHead(400).end("Bad request");
    return;
  }
  const relative = normalize(decoded).replace(/^[/\\]+/, "");
  const file = resolve(join(ROOT, relative === "" ? "index.html" : relative));

  // Refuse anything that resolves outside the served root (path traversal).
  if (file !== ROOT && !file.startsWith(ROOT + sep)) {
    response.writeHead(403).end("Forbidden");
    return;
  }

  try {
    const body = await readFile(file);
    response.writeHead(200, {
      "Content-Type": CONTENT_TYPES[extname(file)] ?? "application/octet-stream",
    });
    response.end(body);
  } catch (error) {
    console.warn(`not found: ${pathname}`, error.code);
    response.writeHead(404).end("Not found");
  }
});

server.listen(PORT, () => {
  console.log(`Serving ${ROOT} at http://localhost:${PORT}`);
});
