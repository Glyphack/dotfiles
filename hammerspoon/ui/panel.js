"use strict";

const byId = (id) => document.getElementById(id);

const post = (message) => window.webkit.messageHandlers.panel.postMessage(message);

const element = (tag, className) => {
  const node = document.createElement(tag);
  node.className = className;
  return node;
};

// Returns the drawing of the symbol with the id "g-" and name.
const drawing = (name) => {
  const template = document.createElement("template");
  template.innerHTML = `<svg><use href="#g-${name}"/></svg>`;
  return template.content.firstChild;
};

// Focuses the search box and says when the page is painted. The second frame
// starts when the first one is on screen.
const reportPaint = () => {
  byId("input").focus();
  requestAnimationFrame(() => requestAnimationFrame(() => post({ type: "painted" })));
};
