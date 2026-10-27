/**
 * Renders a greeting into a container element.
 *
 * @param {Element} container Element whose content is replaced.
 * @param {string} name Name to greet.
 * @throws {TypeError} When container is not an element or name is not a non-empty string.
 */
export function renderGreeting(container, name) {
  if (!(container instanceof Element)) {
    throw new TypeError("container must be an Element.");
  }
  if (typeof name !== "string" || name.trim() === "") {
    throw new TypeError("name must be a non-empty string.");
  }

  const alert = container.ownerDocument.createElement("div");
  alert.className = "alert alert-primary";
  // textContent, never innerHTML: the name is data, not markup.
  alert.textContent = `Hello, ${name.trim()}!`;
  container.replaceChildren(alert);
}
