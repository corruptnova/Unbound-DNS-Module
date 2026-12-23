'use strict';

// Blocking: the lists, one's own domains, and how a blocked name is answered.
(() => {
  const PRESETS = [
    { name: 'OISD small', url: 'https://small.oisd.nl/',
      note: 'Ads and trackers, tuned to almost never break anything.' },
    { name: 'OISD big', url: 'https://big.oisd.nl/',
      note: 'Ads, trackers and malware. Still very few false positives.' },
    { name: 'HaGeZi Light', url: 'https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/light.txt',
      note: 'Small and gentle.' },
    { name: 'HaGeZi Normal', url: 'https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/multi.txt',
      note: 'Ads, trackers, malware. A good default.' },
    { name: 'HaGeZi Pro', url: 'https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro.txt',
      note: 'Stricter; may block the odd site or app feature.' },
    { name: 'StevenBlack hosts', url: 'https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts',
      note: 'Classic unified hosts file.' },
  ];

  // --- the lists ------------------------------------------------------------------

  const open = new Set(); // ids of the lists whose address is shown

  function sourceItem(src) {
    const sw = el('input', { type: 'checkbox', 'aria-label': `Enable ${src.name}` });
    sw.checked = !!src.enabled;
    sw.addEventListener('change', () => {
      const on = sw.checked;
      act(() => ctl('list-enable', src.id, on ? '1' : '0'), on ? `${src.name} enabled` : `${src.name} disabled`);
    });
    let sub;
    if (src.status === 'error') {
      sub = el('span', { class: 'item-sub bad block' }, `Update failed: ${src.message || 'unknown error'}`
        + (src.count ? ` · using last copy (${nf.format(src.count)})` : ''));
    } else {
      sub = el('span', { class: 'item-sub block' }, src.updated
        ? `${nf.format(src.count)} domains · updated ${ago(src.updated)}` : 'Not downloaded yet');
    }
    const more = el('div', { class: 'item-more' },
      el('div', { class: 'item-sub' }, src.url),
      confirmButton(`Remove ${src.name}`, () => act(() => ctl('list-remove', src.id), `${src.name} removed`),
        { class: 'btn', text: 'Remove', armedText: 'Tap again to remove' }));
    const head = el('button', { type: 'button', class: 'item-main item-open' },
      el('span', { class: 'item-title block' }, src.name), sub);
    const show = () => {
      more.hidden = !open.has(src.id);
      head.setAttribute('aria-expanded', String(!more.hidden));
    };
    head.addEventListener('click', () => {
      if (!open.delete(src.id)) open.add(src.id);
      show();
    });
    show();
    return el('li', { class: 'wrap' }, head, el('label', { class: 'switch' }, sw, el('span')), more);
  }

  function presetItem(p, have) {
    const right = have ? el('span', { class: 'muted small' }, 'Added')
      : el('button', { type: 'button', class: 'btn', 'aria-label': `Add ${p.name}`, onclick: () => add(p.url, p.name) }, 'Add');
    return el('li', {}, el('div', { class: 'item-main' },
      el('div', { class: 'item-title' }, p.name), el('div', { class: 'item-sub' }, p.note)), right);
  }

  function add(url, name) {
    return act(async () => {
      await ctl('list-add', url, ...(name ? [name] : []));
      await ctl('update-lists', '--bg');
    }, `Added ${name || url}; downloading…`);
  }

  $('add-form').addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const url = $('custom-url').value.trim();
    if (!/^https:\/\//i.test(url)) { toast('Only https:// lists are supported.', true); return; }
    $('add-btn').disabled = true;
    if (await add(url, $('custom-name').value.trim())) ev.target.reset();
    $('add-btn').disabled = false;
  });

  // --- always block, never block -----------------------------------------------------

  const domains = (n) => (n ? count(n, 'domain') : 'None');

  // One page of domains: PRE is its elements' prefix, CMD the start of the
  // commands that add to it and remove from it.
  function names(pre, cmd, title, added, removed) {
    const input = $(`${pre}-input`);
    $(`${pre}-form`).addEventListener('submit', async (ev) => {
      ev.preventDefault();
      const typed = input.value;
      // As typed or pasted: without https:// and the path.
      const d = typed.trim().replace(/^https?:\/\//i, '').replace(/\/.*$/, '');
      if (!d) return;
      // Free for the next one at once; a refused one comes back.
      input.value = '';
      const ok = await act(() => ctl(`${cmd}-add`, d), added(d.replace(/^\*\./, '')));
      if (!ok && !input.value) input.value = typed;
    });
    return (list) => {
      $(pre).replaceChildren(...list.map((d) => el('li', {},
        el('div', { class: 'item-main' }, el('div', { class: 'item-title' }, d)),
        el('button', {
          type: 'button', class: 'icon-btn', 'aria-label': `Remove ${d} from ${title}`, title: 'Remove',
          onclick: () => act(() => ctl(`${cmd}-remove`, d), removed(d)),
        }, icon('close')))));
      $(`${pre}-empty`).hidden = list.length > 0;
    };
  }
  const drawOwn = names('own', 'block', 'Always block',
    (d) => `${d} and its subdomains are blocked`, (d) => `${d} is no longer blocked by you`);
  const drawAllow = names('allow', 'allow', 'Never block',
    (d) => `${d} will not be blocked`, (d) => `${d} can be blocked again`);

  let drawn = ''; // what the rows show now
  live.lists.draw((l) => {
    // They stay as they are until it changes: a Remove waiting for its second
    // tap would be a new one.
    const now = JSON.stringify([l.sources, l.local, l.sources.map((s) => ago(s.updated))]);
    if (now !== drawn) {
      drawn = now;
      $('sources').replaceChildren(
        ...l.sources.map(sourceItem),
        ...l.local.map((f) => el('li', {}, el('div', { class: 'item-main' },
          el('div', { class: 'item-title' }, f.file),
          el('div', { class: 'item-sub' }, `${nf.format(f.count)} domains · local file in ${l.local_dir}`)))),
      );
    }
    if (!acting) $('sources').querySelectorAll('.switch input').forEach((sw, i) => { sw.checked = !!l.sources[i].enabled; });
    $('sources-empty').hidden = l.sources.length + l.local.length > 0;
    const have = new Set(l.sources.map((s) => s.url));
    $('presets').replaceChildren(...PRESETS.map((p) => presetItem(p, have.has(p.url))));
    drawOwn(l.block || []);
    drawAllow(l.allow);
    $('always-count').textContent = domains((l.block || []).length);
    $('never-count').textContent = domains(l.allow.length);
  }).fail((e) => toast(e.message, true));

  // --- updates, the total ---------------------------------------------------------------

  live.status.draw((s, before) => {
    $('blocked-total').textContent = ` · ${nf.format(s.blocked || 0)} domains`;
    const refresh = $('refresh');
    if (document.activeElement !== refresh && !acting) refresh.value = String(s.refresh_hours || 24);
    $('update-btn').disabled = s.updating;
    $('update-status').textContent = s.updating ? 'Updating blocklists…'
      : s.last_update ? `Last update ${ago(s.last_update)}${s.last_update_ok ? '' : ' (some lists failed)'}` : '';
    // A list update finished. Compare the finish time, not just the
    // "updating" flag: a quick update can start and end between two polls.
    if (before && !s.updating && (before.updating || before.last_update !== s.last_update) && live.lists.wanted()) live.lists.refresh();
  });
  $('update-btn').addEventListener('click', () => act(() => ctl('update-lists', '--force', '--bg'), 'Updating all lists…'));
  $('refresh').addEventListener('change', (e) => {
    const hours = e.target.value;
    act(() => ctl('set', 'refresh_hours', hours), 'Refresh interval saved');
  });

  // --- the settings here: applied at once --------------------------------------------------

  const doh = document.querySelector('[name="BLOCK_DOH"]');
  const hotspot = document.querySelector('[name="HOTSPOT"]');
  const answer = document.querySelector('[name="BLOCK_ANSWER"]');
  live.settings.draw((v) => {
    loadedNow('blocking');
    if (!acting) {
      doh.checked = v.settings.BLOCK_DOH === '1';
      hotspot.checked = v.settings.HOTSPOT === '1';
      answer.value = v.settings.BLOCK_ANSWER;
    }
    $('apps-count').textContent = `${v.apps ? count(v.apps, 'app') : 'None'} · For apps that break when something is blocked.`;
  });
  doh.addEventListener('change', () => { const v = doh.checked ? 1 : 0; act(() => setNow('BLOCK_DOH', v)); });
  hotspot.addEventListener('change', () => { const v = hotspot.checked ? 1 : 0; act(() => setNow('HOTSPOT', v)); });
  answer.addEventListener('change', () => { const v = answer.value; act(() => setNow('BLOCK_ANSWER', v)); });
})();
