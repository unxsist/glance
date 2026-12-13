// Keep links visible when JavaScript is unavailable. The same menu is used on every page.
(() => {
  const bar = document.querySelector("header.top .wrap");
  const nav = bar.querySelector("nav");
  const toggle = document.createElement("button");
  toggle.className = "menu-toggle";
  toggle.type = "button";
  nav.id = "site-nav";
  toggle.setAttribute("aria-controls", nav.id);
  toggle.setAttribute("aria-label", "Navigation menu");
  bar.append(toggle);

  function open(on) {
    toggle.setAttribute("aria-expanded", String(on));
    toggle.textContent = on ? "×" : "☰";
    nav.classList.toggle("open", on);
  }
  open(false);
  toggle.addEventListener("click", event => {
    const expanded = !nav.classList.contains("open");
    open(expanded);
    if (expanded && event.detail === 0) nav.querySelector("a").focus();
  });
  document.addEventListener("click", event => {
    if (event.target !== toggle && nav.classList.contains("open")) open(false);
  });
  document.addEventListener("keydown", event => {
    if (event.key === "Escape" && nav.classList.contains("open")) {
      open(false);
      toggle.focus();
    }
  });
  bar.addEventListener("focusout", event => {
    if (event.relatedTarget && !bar.contains(event.relatedTarget)) open(false);
  });
  matchMedia("(max-width:980px)").addEventListener("change", () => open(false));
})();
