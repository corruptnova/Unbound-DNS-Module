'use strict';

// Settings > Backup.
(() => {
  function backupInfo(backup) {
    const line = (label, text) => el('div', {}, el('b', {}, `${label}: `), text);
    const info = el('div', { class: 'backup-info small' });
    if (backup.saved) info.append(line('Saved', `${sinceText(backup.saved)}${backup.module ? `, module ${backup.module}` : ''}`));
    info.append(line('Resolver', backup.resolver_label));
    if (backup.servers.length) info.append(line('Your servers', backup.servers.join(', ')));
    info.append(line('Blocklists', backup.lists.join(', ') || 'none'));
    if (backup.local.length) info.append(line('Local lists', backup.local.join(', ')));
    info.append(line('Domains', `${backup.allow} allowed, ${backup.block} blocked`));
    info.append(line('Apps without blocking', String(backup.apps)));
    info.append(line('custom.conf', backup.custom ? 'these lines, comments left out' : 'nothing set'));
    // Shown because any app that can write to Download could have put them there.
    if (backup.custom) {
      const more = backup.custom_more ? `\n… and ${count(backup.custom_more, 'more line')}` : '';
      info.append(el('pre', { class: 'backup-custom' }, backup.custom_lines.join('\n') + more));
    }
    if (backup.notes.length) {
      info.append(el('div', { class: 'notice warn' }, 'Not everything in it can be used:',
        ...backup.notes.map((note) => el('div', {}, `• ${note}`))));
    }
    info.append(el('div', { class: 'muted' }, 'Restoring replaces all of this on this phone. Lists it has no copy of are downloaded afterwards.'));
    return info;
  }

  async function toggleBackup(name, item, button) {
    const open = item.querySelector('.backup-info');
    if (open) {
      open.remove();
      button.textContent = 'Show';
      return;
    }
    button.disabled = true;
    try {
      const backup = await ctlJson('backup-show', name);
      const info = backupInfo(backup);
      info.append(confirmButton(`Restore ${name}`, () => restoreBackup(backup),
        { class: 'btn', text: 'Restore', armedText: 'Tap again to replace' }));
      item.append(info);
      button.textContent = 'Hide';
    } catch (error) {
      toast(error.message, true);
    } finally {
      button.disabled = false;
    }
  }

  // The checksum goes along: only the file that was shown is restored.
  async function restoreBackup(backup) {
    const ok = await Settings.run('Restoring…', ['backup-restore', backup.name, backup.id],
      (result) => (result.applied ? 'Restored' : 'Restored; used when Unbound starts'),
      { after: Settings.loadCustom, all: true });
    if (ok === true) await loadBackups();     // closes what was shown
  }

  function sizeText(bytes) {
    if (bytes < 1048576) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
    return `${(bytes / 1048576).toFixed(1)} MB`;
  }

  function backupRow(backup) {
    const item = el('li', { class: 'backup' });
    const button = el('button', { type: 'button', class: 'link-btn', 'aria-label': `Show or hide ${backup.name}` }, 'Show');
    button.addEventListener('click', () => toggleBackup(backup.name, item, button));
    item.append(el('div', { class: 'item-main' }, el('div', { class: 'item-title' }, backup.name),
      el('div', { class: 'item-sub' }, sizeText(backup.size))), button);
    return item;
  }

  async function loadBackups() {
    try {
      const answer = await ctlJson('backups');
      $('backups').replaceChildren(...answer.backups.map(backupRow));
      $('backups-empty').textContent = 'No backups in Download.';
      $('backups-empty').hidden = answer.backups.length > 0;
    } catch (error) {
      $('backups-empty').textContent = error.message;
    }
  }

  async function saveBackup() {
    const ok = await Settings.run('Saving a backup…', ['backup-save'], (result) => {
      $('backup-skipped').hidden = !result.skipped.length;
      $('backup-skipped').textContent = `${count(result.skipped.length, 'local list')} left out, too big or with an unusual name: ${result.skipped.join(', ')}`;
      return 'Saved to Download';
    });
    if (ok === true) await loadBackups();
  }

  $('backup-save').addEventListener('click', saveBackup);
  Nav.onShow((page) => { if (page === 'settings/backup') loadBackups(); });
})();
