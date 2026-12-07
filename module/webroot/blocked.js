'use strict';

// One read at a time, as on the main page: a poll that comes while a read
// runs asks for one more when it ends.
let blockedRead = null;
let blockedAgain = false;
let setting = false; // the switch is being applied: the poll leaves it alone

function refresh() {
  if (blockedRead) { blockedAgain = true; return blockedRead; }
  blockedRead = (async () => {
    do { blockedAgain = false; await readBlocked(); } while (blockedAgain);
  })().finally(() => { blockedRead = null; });
  return blockedRead;
}

const pad = (n) => String(n).padStart(2, '0');

// The time of day, with the date when it is not today.
function sinceText(epoch) {
  const d = new Date(epoch * 1000);
  const t = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  if (d.toDateString() === new Date().toDateString()) return t;
  return `${d.toLocaleDateString(undefined, { month: 'short', day: 'numeric' })} ${t}`;
}

function row(n) {
  const main = el('div', { class: 'item-main' }, el('div', { class: 'item-title' }, n.name));
  if (n.zone && n.zone !== n.name) main.append(el('div', { class: 'item-sub' }, `caught by ${n.zone}`));
  return el('li', {},
    el('span', { class: 'blk-time small muted' }, n.last),
    main,
    el('span', { class: 'blk-count' }, `×${nf.format(n.count)}`));
}

function render(b) {
  if (!setting) $('blocked-switch').checked = !!b.on;
  const names = b.names || [];
  $('blocked-list').replaceChildren(...names.map(row));
  const head = $('blocked-head');
  head.hidden = names.length === 0 && !b.total;
  $('blocked-summary').textContent = `${nf.format(b.total)} blocked since ${sinceText(b.since)}`;
  const empty = $('blocked-empty');
  empty.hidden = names.length > 0;
  empty.textContent = b.on ? 'Nothing blocked yet.' : 'Recording is off.';
}

async function readBlocked() {
  try {
    render(await ctlJson('blocked'));
  } catch (e) {
    toast(e.message, true);
  }
}

async function setRecording(on) {
  setting = true;
  try {
    const r = await ctlResult('settings-apply', `LOG_BLOCKED=${on ? 1 : 0}`);
    if (!r.ok) throw new Error(r.error || 'Could not change the setting');
    if (!r.applied) toast('Saved; used when Unbound starts');
  } catch (e) {
    toast(e.message, true);
  } finally {
    setting = false;
    await refresh();
  }
}

async function clearList() {
  try {
    await ctl('blocked-clear');
  } catch (e) {
    toast(e.message, true);
  }
  await refresh();
}

$('blocked-clear-slot').append(confirmButton('Clear', clearList, { class: 'btn', text: 'Clear', armedText: 'Tap again to clear' }));
$('blocked-switch').addEventListener('change', (ev) => setRecording(ev.target.checked));
setInterval(() => { if (!document.hidden && !setting && !blockedRead) refresh(); }, 5000);
document.addEventListener('visibilitychange', () => { if (!document.hidden) refresh(); });
refresh();
