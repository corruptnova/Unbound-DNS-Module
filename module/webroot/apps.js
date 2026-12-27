'use strict';

// Blocking > Apps without blocking.
(() => {
  let apps = []; // {package, system, on, installed, label}, in the order shown
  let supported = true; // this phone's kernel can do it
  const busy = new Map(); // package: the state being applied

  // The manager's own list knows the apps' names and icons (KernelSU and some
  // of its forks); elsewhere the package names have to do.
  function appApi() {
    const ksu = window.ksu;
    if (!ksu) return null;
    if (typeof ksu.getPackagesInfo === 'function') return ksu;
    try {
      const pm = typeof ksu.pm === 'function' ? ksu.pm() : null;
      return pm && typeof pm.getPackagesInfo === 'function' ? pm : null;
    } catch {
      return null;
    }
  }

  function addLabels(list) {
    const api = appApi();
    if (!api) return;
    try {
      const info = JSON.parse(api.getPackagesInfo(JSON.stringify(list.filter((app) => app.installed).map((app) => app.package))));
      const names = new Map(info.filter((entry) => entry.appLabel).map((entry) => [entry.packageName, String(entry.appLabel)]));
      for (const app of list) app.label = names.get(app.package) || '';
    } catch {
      // Package names, then.
    }
  }

  const nameOf = (app) => app.label || app.package;

  function appRow(app) {
    const main = el('span', { class: 'item-main' }, el('span', { class: 'item-title block' }, nameOf(app)));
    if (app.label && app.label !== app.package) main.append(el('span', { class: 'item-sub block' }, app.package));
    if (!app.installed) main.append(el('span', { class: 'item-sub block' }, 'Not installed'));
    const checkbox = el('input', { type: 'checkbox', 'aria-label': `${nameOf(app)} without blocking` });
    checkbox.checked = busy.has(app.package) ? busy.get(app.package) : app.on;
    checkbox.disabled = busy.has(app.package) || (!supported && !app.on);
    checkbox.addEventListener('change', () => choose(app, checkbox));
    const label = el('label', { class: 'app-row' });
    if (appApi() && app.installed) {
      const appIcon = el('img', { class: 'app-icon', src: `ksu://icon/${app.package}`, alt: '', loading: 'lazy' });
      appIcon.addEventListener('error', () => appIcon.remove());
      label.append(appIcon);
    }
    label.append(main, el('span', { class: 'switch' }, checkbox, el('span')));
    return el('li', {}, label);
  }

  function render() {
    const search = $('apps-search').value.trim().toLowerCase();
    const system = $('apps-system').checked;
    const shown = apps.filter((app) => (app.on || app.pinned || system || !app.system)
      && (!search || nameOf(app).toLowerCase().includes(search) || app.package.toLowerCase().includes(search)));
    $('apps-list').replaceChildren(...shown.map(appRow));
    $('apps-empty').hidden = shown.length > 0;
    $('apps-empty').textContent = apps.length ? 'No app matches.' : 'Android lists no apps.';
  }

  async function choose(app, checkbox) {
    const on = checkbox.checked;
    checkbox.disabled = true;
    busy.set(app.package, on);
    try {
      const result = await ctlResult(on ? 'app-add' : 'app-remove', app.package);
      if (!result.ok) throw new Error(result.error || 'Could not change the app');
      app.on = on;
      toast(result.applied ? 'Applied' : 'Saved; used once DNS goes to Unbound');
    } catch (error) {
      toast(error.message, true);
    } finally {
      busy.delete(app.package);
      checkbox.checked = app.on;
      checkbox.disabled = !supported && !app.on;
      if (!checkbox.isConnected) render(); // a search meanwhile drew the row anew
    }
  }

  async function load() {
    try {
      const answer = await ctlJson('apps');
      addLabels(answer.apps);
      // The chosen ones first; they keep their place while this page is open.
      for (const app of answer.apps) app.pinned = app.on;
      apps = answer.apps.sort((a, b) => (b.on - a.on) || nameOf(a).localeCompare(nameOf(b)));
      supported = answer.supported !== false;
      $('apps-unsupported').hidden = supported;
      $('apps-old').hidden = !supported || !answer.sdk || answer.sdk >= 30;
      render();
    } catch (error) {
      $('apps-empty').textContent = 'The apps could not be read.';
      toast(error.message, true);
    }
  }

  $('apps-search').addEventListener('input', render);
  $('apps-system').addEventListener('change', render);
  Nav.onShow((page) => { if (page === 'blocking/apps') load(); });
})();
