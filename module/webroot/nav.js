'use strict';

// Tabs, their pages, and Back. The part of the address after "#" names the
// page: a tab ("settings"), a page of it ("settings/dns"), or one part of a
// tab's own page ("activity/log"), whose elements carry data-part.
//
// The history never holds more than Home, a tab and a page of it, so Back
// goes from a page to its tab, to Home, and out: not through every tab
// looked at. history.state.depth says how deep the current entry is.
const Nav = (() => {
  const sections = new Map([...document.querySelectorAll('.page')].map((s) => [s.dataset.page, s]));
  const parts = [...document.querySelectorAll('.part')];
  const opened = [];              // who wants to know
  const scrolled = new Map();     // where a page was left, for Back
  let page = null;
  let wanted = null;              // to be opened once Back has got to its place

  const tabOf = (p) => p.split('/')[0];
  const isPart = (p) => parts.some((e) => e.dataset.part === p);
  const known = (p) => sections.has(p) || isPart(p);
  const level = (p) => (p === 'home' ? 0 : p.startsWith('home/') || !p.includes('/') || isPart(p) ? 1 : 2);
  const here = () => { const p = location.hash.slice(1); return known(p) ? p : 'home'; };
  const depth = () => (history.state && history.state.depth) || 0;

  function show(p, back) {
    const before = page;
    const section = sections.get(p) || sections.get(tabOf(p));
    const same = before !== null && !section.hidden;
    if (before !== null) scrolled.set(before, scrollY);
    page = p;
    for (const s of sections.values()) s.hidden = s !== section;
    for (const e of parts) e.hidden = e.dataset.part !== p;
    for (const a of document.querySelectorAll('.page a.seg')) a.setAttribute('aria-selected', String(a.hash === `#${p}`));
    for (const a of document.querySelectorAll('#tabs a')) {
      if (a.hash === `#${tabOf(p)}`) a.setAttribute('aria-current', 'page');
      else a.removeAttribute('aria-current');
    }
    $('page-title').textContent = section.dataset.title;
    document.title = section.dataset.title;
    $('back-link').hidden = section.dataset.page === tabOf(p);
    if (!same) {
      $('apply-error').hidden = true;
      scrollTo(0, (back && scrolled.get(p)) || 0);
      // Screen readers say where one is now.
      if (before !== null) $('page-title').focus({ preventScroll: true });
    }
    for (const f of opened) f(p, before);
  }

  function go(p) {
    if (wanted !== null) { wanted = p; return; }
    if (p === page) { scrollTo({ top: 0, behavior: 'smooth' }); return; }
    place(p);
  }

  // Show P at its own level of the history, going back to it first if need be.
  function place(p) {
    const to = level(p);
    const now = depth();
    if (to < now) { wanted = p; history.go(to - now); return; }
    if (to > now) history.pushState({ depth: now + 1 }, '', `#${p}`);
    else history.replaceState({ depth: now }, '', `#${p}`);
    show(p, false);
  }

  addEventListener('popstate', () => {
    const p = wanted;
    wanted = null;
    // It may be another page than the one Back was for (a quick second tap).
    if (p !== null) place(p);
    else show(here(), true);
  });

  // The arrow goes where Back does; to the tab where there is nothing to go
  // back to.
  function up() {
    if (depth() > 1 || tabOf(page) === 'home') history.back();
    else go(tabOf(page));
  }

  // A tap on the tab one is in goes to its own page, then to the top.
  document.addEventListener('click', (ev) => {
    const a = ev.target.closest('a[href^="#"]');
    if (!a) return;
    ev.preventDefault();
    go(a.hash.slice(1));
  });

  // The keyboard is open when a field is being typed in and the page has got
  // clearly lower than it was at this width: the tabs would sit on the field.
  let width = 0;
  let tallest = 0;
  function typing() {
    const h = window.visualViewport ? visualViewport.height : innerHeight;
    if (innerWidth !== width) { width = innerWidth; tallest = 0; }
    tallest = Math.max(tallest, h);
    const f = document.activeElement;
    const field = f && f.matches('textarea, input:not([type=checkbox]):not([type=radio])');
    document.body.classList.toggle('typing', !!field && h < tallest - 120);
  }
  for (const t of [window, window.visualViewport]) if (t) t.addEventListener('resize', typing);
  document.addEventListener('focusin', typing);
  document.addEventListener('focusout', () => setTimeout(typing));

  function start() {
    $('back-link').addEventListener('click', up);
    history.scrollRestoration = 'manual';
    typing();
    const first = here();
    // Opened at a page: put what Back should find under it.
    if (!history.state) {
      history.replaceState({ depth: 0 }, '', '#home');
      if (level(first) === 2) history.pushState({ depth: 1 }, '', `#${tabOf(first)}`);
      if (level(first) > 0) history.pushState({ depth: level(first) }, '', `#${first}`);
    }
    opened.push((p) => { for (const s of sources) s.opened(p); });
    show(first, false);
  }
  // Once every tab's script has run.
  addEventListener('DOMContentLoaded', start);

  return {
    get page() { return page; },
    get tab() { return tabOf(page); },
    go, up,
    onShow(fn) { opened.push(fn); },
  };
})();
