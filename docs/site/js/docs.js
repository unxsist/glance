// Glance, the documentation and case pages. No dependencies, nothing from other sites.
(() => {
  const side = document.querySelector(".side");
  const narrow = matchMedia("(max-width: 900px)");
  // On a phone the list of documents starts folded; on a wide screen it is always open.
  const fit = () => {
    if (!side) return;
    side.open = !narrow.matches;
    const link = side.querySelector('[aria-current="page"]');
    if (side.open && link) {
      const rail = side.closest(".doc-side");
      const offset = link.getBoundingClientRect().top - rail.getBoundingClientRect().top;
      if (offset > rail.clientHeight - 80) rail.scrollTop += offset - 48;
    }
  };
  fit();
  narrow.addEventListener("change", fit);
  side?.addEventListener("click", (e) => {
    if (narrow.matches && e.target.closest("nav a")) side.open = false;
  });

  // The section you are reading is marked in the list.
  const marks = [...document.querySelectorAll('.side ol a[href^="#"]')];
  if (marks.length && "IntersectionObserver" in window) {
    const byId = new Map(marks.map((a) => [decodeURIComponent(a.hash.slice(1)), a]));
    const seen = new Set();
    const io = new IntersectionObserver((entries) => {
      for (const e of entries) e.isIntersecting ? seen.add(e.target.id) : seen.delete(e.target.id);
      const heads = [...byId.keys()].map((id) => document.getElementById(id)).filter(Boolean);
      let cur = heads.find((h) => seen.has(h.id));
      if (!cur) cur = heads.filter((h) => h.getBoundingClientRect().top < 120).pop();
      for (const a of marks) a.classList.toggle("on", !!cur && byId.get(cur.id) === a);
    }, { rootMargin: "-80px 0px -55% 0px" });
    for (const id of byId.keys()) { const h = document.getElementById(id); if (h) io.observe(h); }
  }

  // The light on a card follows the pointer, as on the home page.
  addEventListener("pointermove", (e) => {
    const c = e.target.closest?.(".card");
    if (!c) return;
    const r = c.getBoundingClientRect();
    c.style.setProperty("--mx", e.clientX - r.left + "px");
    c.style.setProperty("--my", e.clientY - r.top + "px");
  }, { passive: true });
})();
