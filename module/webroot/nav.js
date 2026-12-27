'use strict';

// Tabs, their pages, and Back. The part of the address after "#" names the
// page: a tab ("settings"), a page of it ("settings/dns"), or one part of a
// tab's own page ("activity/log"), whose elements carry data-part.
//
// The history never holds more than Home, a tab and a page of it, so Back
// goes from a page to its tab, to Home, and out: not through every tab
// looked at. history.state.depth says how deep the current entry is.
const Nav = (() => {
  const sections = new Map([...document.querySelectorAll('.page')].map((section) => [section.dataset.page, section]));
  const parts = [...document.querySelectorAll('.part')];
  const listeners = [];              // who wants to know
  const scrolled = new Map();     // where a page was left, for Back
  let page = null;
  let wanted = null;              // to be opened once Back has got to its place

  const tabOf = (path) => path.split('/')[0];
  const isPart = (path) => parts.some((part) => part.dataset.part === path);
  const known = (path) => sections.has(path) || isPart(path);
  // How deep a page is in the history: Home, a tab (or part of one), a page of it.
  const level = (path) => {
    if (path === 'home') return 0;
    return path.startsWith('home/') || !path.includes('/') || isPart(path) ? 1 : 2;
  };
  const here = () => { const path = location.hash.slice(1); return known(path) ? path : 'home'; };
  const depth = () => (history.state && history.state.depth) || 0;

  function show(path, back) {
    const before = page;
    const section = sections.get(path) || sections.get(tabOf(path));
    const same = before !== null && !section.hidden;
    if (before !== null) scrolled.set(before, scrollY);
    page = path;
    for (const other of sections.values()) other.hidden = other !== section;
    for (const part of parts) part.hidden = part.dataset.part !== path;
    for (const link of document.querySelectorAll('.page a.seg')) link.setAttribute('aria-selected', String(link.hash === `#${path}`));
    for (const link of document.querySelectorAll('#tabs a')) {
      if (link.hash === `#${tabOf(path)}`) link.setAttribute('aria-current', 'page');
      else link.removeAttribute('aria-current');
    }
    $('page-title').textContent = section.dataset.title;
    document.title = section.dataset.title;
    $('back-link').hidden = section.dataset.page === tabOf(path);
    if (!same) {
      $('apply-error').hidden = true;
      scrollTo(0, (back && scrolled.get(path)) || 0);
      // Screen readers say where one is now.
      if (before !== null) $('page-title').focus({ preventScroll: true });
    }
    for (const listener of listeners) listener(path, before);
  }

  function go(path) {
    if (wanted !== null) { wanted = path; return; }
    if (path === page) { scrollTo({ top: 0, behavior: 'smooth' }); return; }
    place(path);
  }

  // Show PATH at its own level of the history, going back to it first if need be.
  function place(path) {
    const newDepth = level(path);
    const oldDepth = depth();
    if (newDepth < oldDepth) { wanted = path; history.go(newDepth - oldDepth); return; }
    if (newDepth > oldDepth) history.pushState({ depth: oldDepth + 1 }, '', `#${path}`);
    else history.replaceState({ depth: oldDepth }, '', `#${path}`);
    show(path, false);
  }

  addEventListener('popstate', () => {
    const path = wanted;
    wanted = null;
    // It may be another page than the one Back was for (a quick second tap).
    if (path !== null) place(path);
    else show(here(), true);
  });

  // The arrow goes where Back does; to the tab where there is nothing to go
  // back to.
  function up() {
    if (depth() > 1 || tabOf(page) === 'home') history.back();
    else go(tabOf(page));
  }

  // A tap on the tab one is in goes to its own page, then to the top.
  document.addEventListener('click', (event) => {
    const link = event.target.closest('a[href^="#"]');
    if (!link) return;
    event.preventDefault();
    go(link.hash.slice(1));
  });

  // The keyboard is open when a field is being typed in and the page has got
  // clearly lower than it was at this width: the tabs would sit on the field.
  let width = 0;
  let tallest = 0;
  function typing() {
    const height = window.visualViewport ? visualViewport.height : innerHeight;
    if (innerWidth !== width) { width = innerWidth; tallest = 0; }
    tallest = Math.max(tallest, height);
    const focused = document.activeElement;
    const field = focused && focused.matches('textarea, input:not([type=checkbox]):not([type=radio])');
    document.body.classList.toggle('typing', !!field && height < tallest - 120);
  }
  for (const target of [window, window.visualViewport]) if (target) target.addEventListener('resize', typing);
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
    listeners.push((path) => { for (const reader of sources) reader.opened(path); });
    show(first, false);
  }
  // Once every tab's script has run.
  addEventListener('DOMContentLoaded', start);

  return {
    get page() { return page; },
    get tab() { return tabOf(page); },
    go, up,
    onShow(listener) { listeners.push(listener); },
  };
})();
