'use strict';

// Settings > Backup.
(() => {
  function backupInfo(b) {
    const line = (label, text) => el('div', {}, el('b', {}, `${label}: `), text);
    const info = el('div', { class: 'backup-info small' });
    if (b.saved) info.append(line('Saved', `${sinceText(b.saved)}${b.module ? `, module ${b.module}` : ''}`));
    info.append(line('Resolver', b.resolver_label));
    if (b.servers.length) info.append(line('Your servers', b.servers.join(', ')));
    info.append(line('Blocklists', b.lists.join(', ') || 'none'));
    if (b.local.length) info.append(line('Local lists', b.local.join(', ')));
    info.append(line('Domains', `${b.allow} allowed, ${b.block} blocked`));
    info.append(line('Apps without blocking', String(b.apps)));
    info.append(line('custom.conf', b.custom ? 'these lines, comments left out' : 'nothing set'));
    // Shown because any app that can write to Download could have put them there.
    if (b.custom) {
      const more = b.custom_more ? `\n… and ${count(b.custom_more, 'more line')}` : '';
      info.append(el('pre', { class: 'backup-custom' }, b.custom_lines.join('\n') + more));
    }
    if (b.notes.length) {
      info.append(el('div', { class: 'notice warn' }, 'Not everything in it can be used:',
        ...b.notes.map((n) => el('div', {}, `• ${n}`))));
    }
    info.append(el('div', { class: 'muted' }, 'Restoring replaces all of this on this phone. Lists it has no copy of are downloaded afterwards.'));
    return info;
  }

  async function toggleBackup(name, li, btn) {
    const open = li.querySelector('.backup-info');
    if (open) {
      open.remove();
      btn.textContent = 'Show';
      return;
    }
    btn.disabled = true;
    try {
      const b = await ctlJson('backup-show', name);
      const info = backupInfo(b);
      info.append(confirmButton(`Restore ${name}`, () => restoreBackup(b),
        { class: 'btn', text: 'Restore', armedText: 'Tap again to replace' }));
      li.append(info);
      btn.textContent = 'Hide';
    } catch (e) {
      toast(e.message, true);
    } finally {
      btn.disabled = false;
    }
  }

  // The checksum goes along: only the file that was shown is restored.
  async function restoreBackup(b) {
    const ok = await Settings.run('Restoring…', ['backup-restore', b.name, b.id],
      (r) => (r.applied ? 'Restored' : 'Restored; used when Unbound starts'),
      { after: Settings.loadCustom, all: true });
    if (ok === true) await loadBackups();     // closes what was shown
  }

  function backupRow(b) {
    const li = el('li', { class: 'backup' });
    const btn = el('button', { type: 'button', class: 'link-btn', 'aria-label': `Show or hide ${b.name}` }, 'Show');
    btn.addEventListener('click', () => toggleBackup(b.name, li, btn));
    li.append(el('div', { class: 'item-main' }, el('div', { class: 'item-title' }, b.name),
      el('div', { class: 'item-sub' }, b.size < 1048576 ? `${Math.max(1, Math.round(b.size / 1024))} KB` : `${(b.size / 1048576).toFixed(1)} MB`)), btn);
    return li;
  }

  async function loadBackups() {
    try {
      const r = await ctlJson('backups');
      $('backups').replaceChildren(...r.backups.map(backupRow));
      $('backups-empty').textContent = 'No backups in Download.';
      $('backups-empty').hidden = r.backups.length > 0;
    } catch (e) {
      $('backups-empty').textContent = e.message;
    }
  }

  async function saveBackup() {
    const ok = await Settings.run('Saving a backup…', ['backup-save'], (r) => {
      $('backup-skipped').hidden = !r.skipped.length;
      $('backup-skipped').textContent = `${count(r.skipped.length, 'local list')} left out, too big or with an unusual name: ${r.skipped.join(', ')}`;
      return 'Saved to Download';
    });
    if (ok === true) await loadBackups();
  }

  $('backup-save').addEventListener('click', saveBackup);
  Nav.onShow((page) => { if (page === 'settings/backup') loadBackups(); });
})();
