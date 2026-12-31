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
  const typedMirrors = new Map(); // what was typed into a list's mirror field, by its id

  // mirrorsOf: the addresses asked in turn when the list's own fails: one's
  // own, which can be removed, those the module knows, and a field for another.
  function mirrorsOf(list) {
    const rows = [
      ...list.mirrors.map((address) => el('li', {},
        el('div', { class: 'item-sub grow' }, address),
        el('button', {
          type: 'button', class: 'icon-btn', 'aria-label': `Remove the mirror ${address}`, title: 'Remove',
          onclick: () => act(() => ctl('list-mirror-remove', list.id, address), 'Mirror removed'),
        }, icon('close')))),
      ...list.built_in.map((address) => el('li', {},
        el('div', { class: 'item-sub grow' }, address), el('span', { class: 'muted small' }, 'Built in'))),
    ];
    const input = el('input', {
      type: 'url', inputmode: 'url', placeholder: 'https://…', autocapitalize: 'off', spellcheck: 'false',
      'aria-label': `Another address for ${list.name}`,
    });
    input.value = typedMirrors.get(list.id) || '';
    input.addEventListener('input', () => typedMirrors.set(list.id, input.value));
    const add = async (event) => {
      event.preventDefault();
      const address = input.value.trim();
      if (!address) return;
      if (!/^https:\/\//i.test(address)) { toast('Only https:// addresses are supported.', true); return; }
      input.blur();       // the list may be drawn anew
      const ok = await act(() => ctl('list-mirror-add', list.id, address),
        list.status === 'error' ? 'Mirror added; downloading…' : 'Mirror added');
      if (ok) { typedMirrors.delete(list.id); live.lists.refresh(); }
    };
    return el('div', { class: 'mirrors' },
      el('div', { class: 'item-sub' }, rows.length ? 'If that fails, these are asked in this order:' : 'Another address to ask if that one fails:'),
      rows.length ? el('ul', {}, ...rows) : null,
      el('form', { class: 'row gap', autocomplete: 'off', onsubmit: add }, input, el('button', { type: 'submit', class: 'btn' }, 'Add mirror')));
  }

  function sourceItem(list) {
    const toggle = el('input', { type: 'checkbox', 'aria-label': `Enable ${list.name}` });
    toggle.checked = !!list.enabled;
    toggle.addEventListener('change', () => {
      const on = toggle.checked;
      act(() => ctl('list-enable', list.id, on ? '1' : '0'), on ? `${list.name} enabled` : `${list.name} disabled`);
    });
    let details;
    if (list.status === 'error') {
      details = el('span', { class: 'item-sub bad block' }, `Update failed: ${list.message || 'unknown error'}`
        + (list.count ? ` · using last copy (${numbers.format(list.count)})` : ''));
    } else {
      details = el('span', { class: 'item-sub block' }, list.updated
        ? `${numbers.format(list.count)} domains · updated ${ago(list.updated)}${list.from ? ` from ${list.from}` : ''}`
        : 'Not downloaded yet');
    }
    const more = el('div', { class: 'item-more' },
      el('div', { class: 'item-sub' }, list.url),
      mirrorsOf(list),
      confirmButton(`Remove ${list.name}`, () => act(() => ctl('list-remove', list.id), `${list.name} removed`),
        { class: 'btn', text: 'Remove list', armedText: 'Tap again to remove' }));
    const head = el('button', { type: 'button', class: 'item-main item-open' },
      el('span', { class: 'item-title block' }, list.name), details);
    const show = () => {
      more.hidden = !open.has(list.id);
      head.setAttribute('aria-expanded', String(!more.hidden));
    };
    head.addEventListener('click', () => {
      if (!open.delete(list.id)) open.add(list.id);
      show();
    });
    show();
    return el('li', { class: 'wrap' }, head, el('label', { class: 'switch' }, toggle, el('span')), more);
  }

  function presetItem(preset, added) {
    const right = added ? el('span', { class: 'muted small' }, 'Added')
      : el('button', { type: 'button', class: 'btn', 'aria-label': `Add ${preset.name}`, onclick: () => addList(preset.url, preset.name) }, 'Add');
    return el('li', {}, el('div', { class: 'item-main' },
      el('div', { class: 'item-title' }, preset.name), el('div', { class: 'item-sub' }, preset.note)), right);
  }

  function addList(url, name) {
    return act(async () => {
      await ctl('list-add', url, ...(name ? [name] : []));
      await ctl('update-lists', '--bg');
    }, `Added ${name || url}; downloading…`);
  }

  $('add-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    const url = $('custom-url').value.trim();
    if (!/^https:\/\//i.test(url)) { toast('Only https:// lists are supported.', true); return; }
    $('add-btn').disabled = true;
    if (await addList(url, $('custom-name').value.trim())) event.target.reset();
    $('add-btn').disabled = false;
  });

  // --- always block, never block -----------------------------------------------------

  const domains = (number) => (number ? count(number, 'domain') : 'None');

  // One page of domains: PREFIX is its elements' prefix, COMMAND the start of
  // the commands that add to it and remove from it. Returns what draws a list.
  function domainPage(prefix, command, title, added, removed) {
    const input = $(`${prefix}-input`);
    $(`${prefix}-form`).addEventListener('submit', async (event) => {
      event.preventDefault();
      const typed = input.value;
      // As typed or pasted: without https:// and the path.
      const domain = typed.trim().replace(/^https?:\/\//i, '').replace(/\/.*$/, '');
      if (!domain) return;
      // Free for the next one at once; a refused one comes back.
      input.value = '';
      const ok = await act(() => ctl(`${command}-add`, domain), added(domain.replace(/^\*\./, '')));
      if (!ok && !input.value) input.value = typed;
    });
    return (list) => {
      $(prefix).replaceChildren(...list.map((domain) => el('li', {},
        el('div', { class: 'item-main' }, el('div', { class: 'item-title' }, domain)),
        el('button', {
          type: 'button', class: 'icon-btn', 'aria-label': `Remove ${domain} from ${title}`, title: 'Remove',
          onclick: () => act(() => ctl(`${command}-remove`, domain), removed(domain)),
        }, icon('close')))));
      $(`${prefix}-empty`).hidden = list.length > 0;
    };
  }
  const drawOwn = domainPage('own', 'block', 'Always block',
    (domain) => `${domain} and its subdomains are blocked`, (domain) => `${domain} is no longer blocked by you`);
  const drawAllow = domainPage('allow', 'allow', 'Never block',
    (domain) => `${domain} will not be blocked`, (domain) => `${domain} can be blocked again`);

  let drawn = ''; // what the rows show now
  live.lists.draw((lists) => {
    // They stay as they are until it changes: a Remove waiting for its second
    // tap would be a new one. Nor while a mirror's address is being typed.
    const toDraw = JSON.stringify([lists.sources, lists.local, lists.sources.map((list) => ago(list.updated))]);
    if (toDraw !== drawn && !document.activeElement.matches('.mirrors input')) {
      drawn = toDraw;
      $('sources').replaceChildren(
        ...lists.sources.map(sourceItem),
        ...lists.local.map((local) => el('li', {}, el('div', { class: 'item-main' },
          el('div', { class: 'item-title' }, local.file),
          el('div', { class: 'item-sub' }, `${numbers.format(local.count)} domains · local file in ${lists.local_dir}`)))),
      );
    }
    if (!acting) {
      $('sources').querySelectorAll('.switch input').forEach((toggle, index) => {
        toggle.checked = !!lists.sources[index].enabled;
      });
    }
    $('sources-empty').hidden = lists.sources.length + lists.local.length > 0;
    const added = new Set(lists.sources.map((list) => list.url));
    $('presets').replaceChildren(...PRESETS.map((preset) => presetItem(preset, added.has(preset.url))));
    drawOwn(lists.block || []);
    drawAllow(lists.allow);
    $('always-count').textContent = domains((lists.block || []).length);
    $('never-count').textContent = domains(lists.allow.length);
  }).fail((error) => toast(error.message, true));

  // --- updates, the total ---------------------------------------------------------------

  live.status.draw((status, before) => {
    $('blocked-total').textContent = ` · ${numbers.format(status.blocked || 0)} domains`;
    const refresh = $('refresh');
    if (document.activeElement !== refresh && !acting) refresh.value = String(status.refresh_hours || 24);
    $('update-btn').disabled = status.updating;
    let progress = '';
    if (status.updating) progress = 'Updating blocklists…';
    else if (status.last_update) {
      progress = `Last update ${ago(status.last_update)}${status.last_update_ok ? '' : ' (some lists failed)'}`;
    }
    $('update-status').textContent = progress;
    // A list update finished. Compare the finish time, not just the
    // "updating" flag: a quick update can start and end between two polls.
    const finished = before && !status.updating
      && (before.updating || before.last_update !== status.last_update);
    if (finished && live.lists.wanted()) live.lists.refresh();
  });
  $('update-btn').addEventListener('click', () => act(() => ctl('update-lists', '--force', '--bg'), 'Updating all lists…'));
  $('refresh').addEventListener('change', (event) => {
    const hours = event.target.value;
    act(() => ctl('set', 'refresh_hours', hours), 'Refresh interval saved');
  });

  // --- the settings here: applied at once --------------------------------------------------

  const doh = document.querySelector('[name="BLOCK_DOH"]');
  const hotspot = document.querySelector('[name="HOTSPOT"]');
  const answer = document.querySelector('[name="BLOCK_ANSWER"]');
  live.settings.draw((answers) => {
    loadedNow('blocking');
    if (!acting) {
      doh.checked = answers.settings.BLOCK_DOH === '1';
      hotspot.checked = answers.settings.HOTSPOT === '1';
      answer.value = answers.settings.BLOCK_ANSWER;
    }
    $('apps-count').textContent = `${answers.apps ? count(answers.apps, 'app') : 'None'} · For apps that break when something is blocked.`;
  });
  // Read at the tap: by the time its turn comes, the page may be drawn anew.
  const applyNow = (key, value) => act(() => setNow(key, value));
  doh.addEventListener('change', () => applyNow('BLOCK_DOH', doh.checked ? 1 : 0));
  hotspot.addEventListener('change', () => applyNow('HOTSPOT', hotspot.checked ? 1 : 0));
  answer.addEventListener('change', () => applyNow('BLOCK_ANSWER', answer.value));
})();
