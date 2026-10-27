// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { renderGreeting } from "../../src/web/js/greeting.js";

describe("renderGreeting", () => {
  it("ValidName_RendersGreetingAlert", () => {
    // Arrange
    const container = document.createElement("div");

    // Act
    renderGreeting(container, " Ada ");

    // Assert
    expect(container.querySelector(".alert")?.textContent).toBe("Hello, Ada!");
  });

  it("NameWithMarkup_RendersItAsText", () => {
    // Arrange
    const container = document.createElement("div");

    // Act
    renderGreeting(container, "<b>x</b>");

    // Assert
    expect(container.querySelector("b")).toBeNull();
  });

  it("ExistingContent_IsReplaced", () => {
    // Arrange
    const container = document.createElement("div");
    container.textContent = "old";

    // Act
    renderGreeting(container, "Ada");

    // Assert
    expect(container.children).toHaveLength(1);
  });

  it.each([null, {}, "div"])("ContainerIsNotAnElement_Throws (%s)", (container) => {
    // Arrange / Act / Assert
    expect(() => renderGreeting(container, "Ada")).toThrow(TypeError);
  });

  it.each([undefined, 42, "", "   "])("NameIsNotAUsableString_Throws (%s)", (name) => {
    // Arrange
    const container = document.createElement("div");

    // Act / Assert
    expect(() => renderGreeting(container, name)).toThrow(TypeError);
  });
});
