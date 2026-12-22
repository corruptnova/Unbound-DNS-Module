'use strict';

let apps = []; // {package, system, on, installed, label}, in the order shown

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
    const info = JSON.parse(api.getPackagesInfo(JSON.stringify(list.filter((a) => a.installed).map((a) => a.package))));
    const names = new Map(info.filter((i) => i.appLabel).map((i) => [i.packageName, String(i.appLabel)]));
    for (const a of list) a.label = names.get(a.package) || '';
  } catch {
    // Package names, then.
  }
}

const nameOf = (a) => a.label || a.package;

function row(a) {
  const main = el('span', { class: 'item-main' }, el('span', { class: 'item-title block' }, nameOf(a)));
  if (a.label && a.label !== a.package) main.append(el('span', { class: 'item-sub block' }, a.package));
  if (!a.installed) main.append(el('span', { class: 'item-sub block' }, 'Not installed'));
  const box = el('input', { type: 'checkbox', 'aria-label': `${nameOf(a)} without blocking` });
  box.checked = a.on;
  box.addEventListener('change', () => choose(a, box));
  const label = el('label', { class: 'app-row' });
  if (appApi() && a.installed) {
    const img = el('img', { class: 'app-icon', src: `ksu://icon/${a.package}`, alt: '', loading: 'lazy' });
    img.addEventListener('error', () => img.remove());
    label.append(img);
  }
  label.append(main, el('span', { class: 'switch' }, box, el('span')));
  return el('li', {}, label);
}

function render() {
  const q = $('apps-search').value.trim().toLowerCase();
  const system = $('apps-system').checked;
  const shown = apps.filter((a) => (a.on || a.pinned || system || !a.system)
    && (!q || nameOf(a).toLowerCase().includes(q) || a.package.toLowerCase().includes(q)));
  $('apps-list').replaceChildren(...shown.map(row));
  $('apps-empty').hidden = shown.length > 0;
  $('apps-empty').textContent = apps.length ? 'No app matches.' : 'Android lists no apps.';
}

async function choose(a, box) {
  box.disabled = true;
  try {
    const r = await ctlResult(box.checked ? 'app-add' : 'app-remove', a.package);
    if (!r.ok) throw new Error(r.error || 'Could not change the app');
    a.on = box.checked;
    toast(r.applied ? 'Applied' : 'Saved; used once DNS goes to Unbound');
  } catch (e) {
    box.checked = a.on;
    toast(e.message, true);
  } finally {
    box.disabled = false;
  }
}

async function load() {
  try {
    const r = await ctlJson('apps');
    addLabels(r.apps);
    // The chosen ones first; they keep their place while this page is open.
    for (const a of r.apps) a.pinned = a.on;
    apps = r.apps.sort((x, y) => (y.on - x.on) || nameOf(x).localeCompare(nameOf(y)));
    $('apps-old').hidden = !r.sdk || r.sdk >= 30;
    render();
  } catch (e) {
    $('apps-empty').textContent = 'The apps could not be read.';
    toast(e.message, true);
  }
}

$('apps-search').addEventListener('input', render);
$('apps-system').addEventListener('change', render);
load();
