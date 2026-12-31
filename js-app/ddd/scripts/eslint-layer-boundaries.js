import path from "node:path";

const SHARED_KERNEL = "shared-kernel";

// Layers each layer may import from, within its own bounded context.
const ALLOWED_LAYERS = {
  domain: ["domain"],
  application: ["domain", "application"],
  infrastructure: ["domain", "application", "infrastructure"],
};

/**
 * Finds the bounded context and layer a file belongs to: the first folder under src/ named
 * after a layer (or shared-kernel) is the layer, and everything above it is the context.
 *
 * @param {string} cwd The project root.
 * @param {string} file Absolute path of the file.
 * @returns {{ context: string, layer: string } | undefined} Undefined for a file in no layer.
 */
function locate(cwd, file) {
  const folders = path.relative(cwd, file).split(path.sep).slice(0, -1);
  if (folders[0] !== "src") {
    return undefined;
  }
  const at = folders.findIndex(
    (name) => name === SHARED_KERNEL || Object.hasOwn(ALLOWED_LAYERS, name),
  );
  return at === -1 ? undefined : { context: folders.slice(0, at).join("/"), layer: folders[at] };
}

/**
 * Decides whether a layered file may import a module by relative path.
 *
 * @param {{ context: string, layer: string }} from The importing file's location.
 * @param {{ context: string, layer: string } | undefined} to The imported file's location.
 * @returns {string | undefined} The message id of the broken rule, or undefined when allowed.
 */
function findViolation(from, to) {
  if (to?.layer === SHARED_KERNEL) {
    return undefined;
  }
  if (from.layer === SHARED_KERNEL) {
    return "sharedKernel";
  }
  if (!to) {
    return "unlayered";
  }
  if (to.context !== from.context) {
    return "context";
  }
  return ALLOWED_LAYERS[from.layer].includes(to.layer) ? undefined : "layer";
}

const rule = {
  meta: {
    type: "problem",
    schema: [],
    messages: {
      package:
        "The domain layer must not import '{{specifier}}'. Pass the capability in, or put it behind a port.",
      sharedKernel: "The shared kernel must not import '{{specifier}}' from outside itself.",
      unlayered:
        "'{{specifier}}' is in no layer of this context. Pass it in from the composition root.",
      context:
        "'{{specifier}}' belongs to another bounded context. Share an identifier as a value, or define a port.",
      layer: "The {{layer}} layer must not import '{{specifier}}'. Dependencies point inward.",
    },
  },
  create(context) {
    const from = locate(context.cwd, context.filename);
    if (!from) {
      return {};
    }

    const check = ({ source }) => {
      // Absent on `export const x`; not a string on `import(variable)`.
      const specifier = source?.value;
      if (typeof specifier !== "string") {
        return;
      }
      const isRelative = /^\.\.?(\/|$)/.test(specifier);
      if (!isRelative && from.layer !== "domain") {
        return;
      }
      const target = path.resolve(path.dirname(context.filename), specifier);
      const messageId = isRelative ? findViolation(from, locate(context.cwd, target)) : "package";
      if (messageId) {
        context.report({ node: source, messageId, data: { specifier, layer: from.layer } });
      }
    };

    return {
      ImportDeclaration: check,
      ImportExpression: check,
      ExportNamedDeclaration: check,
      ExportAllDeclaration: check,
    };
  },
};

/**
 * ESLint config that enforces the layer and bounded-context rules described in
 * CLAUDE-domain-driven-design-js.md.
 */
export const layerBoundaries = {
  files: ["src/**/*.js"],
  plugins: { ddd: { rules: { "layer-boundaries": rule } } },
  rules: { "ddd/layer-boundaries": "error" },
};
