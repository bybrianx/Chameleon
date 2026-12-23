'use strict';
const app = document.querySelector('#app');
const modal = document.querySelector('#modal');
const toast = document.querySelector('#message');
const cfg = window.CHAMELEON_CONFIG;
const demo = !cfg.url && !cfg.publishableKey;
const storeKey = 'matcha:' + cfg.url + ':';
let client,
  channel,
  room,
  draft,
  screen = 'home';
let busy = false,
  pending = false,
  disconnected = false;
let hideTimer,
  lastResponse = 0,
  leaseStart = 0,
  previousView = '';
let confirmAction, queuedAction;
let syncing = false;
const paths = {
  plus: 'M12 4v16M4 12h16',
  minus: 'M4 12h16',
  join: 'M14 3h6v18h-6M2 12h13M9 6l6 6-6 6',
  back: 'M15 5l-7 7 7 7',
  down: 'M5 9l7 7 7-7',
  close: 'M5 5l14 14M5 19L19 5',
  copy: 'M8 8h12v13H8z M4 16V3h12',
  crown: 'M2 6l5 5 5-8 5 8 5-5-3 14H5z',
  help: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M9 9a3 3 0 1 1 4 3q-1 .4-1 2M12 17v.1',
  menu: 'M4 6h16M4 12h16M4 18h16',
  subtract: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M7 12h10',
  add: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M7 12h10M12 7v10',
};
const icon = (name) =>
  `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.25" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${paths[name]}"/></svg>`;
const escapeText = (value) =>
  String(value ?? '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
function read(key) {
  try {
    return localStorage.getItem(storeKey + key) || '';
  } catch {
    return '';
  }
}
function save(key, value) {
  try {
    localStorage.setItem(storeKey + key, value);
  } catch {
    /* Private storage may be disabled. */
  }
}
function notify(text) {
  clearTimeout(hideTimer);
  toast.textContent = text;
  toast.hidden = false;
  hideTimer = setTimeout(() => (toast.hidden = true), 4200);
}
function button(action, label, style = 'action', other = '') {
  return `<button type="button" data-action="${action}" class="${style}" ${other}>${label}</button>`;
}
function iconButton(action, name, label) {
  return button(action, icon(name), 'icon', `aria-label="${label}"`);
}
const logo = '<img class="small-logo" src="assets/chameleon.svg" alt="">';
const how = () => button('how', icon('help') + 'How to play', 'link');
function popup(title, html) {
  modal.innerHTML = `<div class="section-head"><h2 id="modal-title">${title}</h2>${iconButton('close', 'close', 'Close')}</div>${html}`;
  if (!modal.open) modal.showModal();
  modal.scrollTop = 0;
}
function confirmBox(title, text, label, action) {
  confirmAction = action;
  popup(
    title,
    `<p>${text}</p>` + button('confirm', label) + button('close', 'Cancel', 'action outline'),
  );
}
function instructions() {
  popup(
    'How to play',
    `<ol>
    <li>Gather <b>3–20 friends</b> around a table or on a call. Open this site on each device and join with the room code.</li>
    <li>The host chooses one category and the number of Chameleons.</li>
    <li>Tap your card privately. Everyone gets the category, but only regular players get the word. Tap again to hide it.</li>
    <li>Take turns giving a clue out loud. Chameleons, listen closely and blend in.</li>
    <li>Discuss and vote together. The host ends the round to reveal the word and the Chameleons.</li>
  </ol>` + button('close', 'Got it'),
  );
}
function home() {
  return `<div class="brand"><img src="assets/chameleon.svg" alt=""><h1>Chameleon</h1><p>Can you blend in?</p></div>
    <div class="home-actions">${button('create', icon('plus') + 'Create room')}${button('join', icon('join') + 'Join room', 'action outline')}</div>
    ${how()}${demo ? button('explain', 'Local preview · Set up multiplayer', 'preview') : ''}`;
}
function entry() {
  const join = screen === 'join';
  return `<nav>${iconButton('home', 'back', 'Back')}<strong>Chameleon</strong>${iconButton('how', 'help', 'How to play')}</nav>
    <div class="form-page">
      <div class="center">${logo}<h1>${join ? 'Join a room' : 'Create a room'}</h1></div>
      <form id="entry">
        ${join ? '<label>Room code<input name="code" required autocomplete="off" autocapitalize="characters" maxlength="5" minlength="5" placeholder="BX74K" spellcheck="false"></label>' : ''}
        <label>Nickname<input name="name" autocomplete="nickname" required maxlength="20" value="${escapeText(read('nickname'))}" placeholder="Your name"></label>
        ${demo ? '<p class="banner">Local preview with five sample players. No one else can join this room.</p>' : ''}
        <p id="error" class="error" role="alert" hidden></p>
        <button class="action">${join ? 'Join room' : demo ? 'Start preview' : 'Create room'}</button>
      </form>
    </div>`;
}
function nav(label, back = 'menu') {
  return `<nav>${back === 'menu' ? '<span></span>' : iconButton(back, 'back', 'Back')}<strong>${label}</strong>${iconButton('menu', 'menu', 'Room menu')}</nav>
  <div id="connection" class="banner" role="status" hidden></div>`;
}
function roster(edit = false) {
  return `<div class="roster">${room.players
    .map(
      (p) => `<div class="row">
    <span class="name">${escapeText(p.name)}${p.slot === room.self ? ' (you)' : ''}</span>
    <span class="end">${!p.online ? '<span class="subtle">Offline</span>' : p.waiting ? '<span class="tag">Next round</span>' : ''}
      ${p.host ? '<span aria-label="Host" title="Host">' + icon('crown') + '</span>' : edit ? button('remove', icon('close'), 'icon', `data-slot="${p.slot}" aria-label="Remove ${escapeText(p.name)}"`) : ''}
    </span></div>`,
    )
    .join('')}</div>`;
}
function menu() {
  hideCard();
  popup(
    'Room ' + room.code,
    `<p>${room.players.length} of 20 seats filled</p>` +
      roster(room.host && room.phase === 'lobby') +
      (room.host && room.phase === 'play' ? button('end', 'End round') : '') +
      button('leave', 'Leave room', 'action outline danger') +
      how(),
  );
}
const onlineCount = () => room.players.filter((p) => p.online).length;
function lobby() {
  const enough = onlineCount() >= 3;
  return (
    nav('Lobby') +
    `<div class="center"><p>Room code</p>${button('copy', room.code + icon('copy'), 'roomcode', 'aria-label="Copy room code ' + room.code + '"')}</div>
    <div><div class="section-head"><h3>${room.players.length} player${room.players.length === 1 ? '' : 's'}</h3><span class="tag">${onlineCount()} online</span></div>
    ${roster(room.host)}</div>
    <div class="bottom">
      ${!enough ? '<p>At least 3 players need to be online.</p>' : ''}
      ${room.host ? button('setup', 'Set up round ' + (room.round + 1), 'action', enough ? '' : 'disabled') : '<p>Waiting for the host to start the round…</p>'}
      ${demo ? '<span class="subtle">Preview room · Sample players</span>' : ''}
    </div>`
  );
}
// Local choices stay on the host’s device until Start round.
function setup() {
  const n = onlineCount();
  draft.count = Math.min(draft.count, Math.max(1, n - 2));
  return (
    nav('Room ' + room.code, 'lobby') +
    `<div class="center"><h1>Round ${room.round + 1}</h1><p>${n} players online</p></div>
    <div class="settings">
      <div><span class="label">Category</span>${button('pick', escapeText(draft.category || 'Pick one category') + icon('down'), 'picker')}</div>
      <div class="setting"><div class="section-head">
        <h3>Chameleons</h3>
        <div class="stepper">
          ${button('less', icon('subtract'), '', 'aria-label="Fewer Chameleons" ' + (draft.count <= 1 ? 'disabled' : ''))}
          <output>${draft.count}</output>
          ${button('more', icon('add'), '', 'aria-label="More Chameleons" ' + (draft.count >= n - 2 ? 'disabled' : ''))}
        </div>
      </div><p>At least two players get the word.</p></div>
      ${
        draft.count > 1
          ? `<div class="setting"><div class="section-head"><h3>Show teammates</h3>
        ${button('team', '', 'switch', `role="switch" aria-label="Show teammates" aria-checked="${draft.team}"`)}</div>
        <p>Only Chameleons see each other’s names.</p></div>`
          : ''
      }
    </div>
    <div class="bottom">${n < 3 ? '<p>Waiting for 3 online players.</p>' : ''}${button('start', 'Start round', 'action', draft.category && n >= 3 ? '' : 'disabled')}</div>`
  );
}
function picker() {
  popup(
    'Category',
    `<div class="choices">${room.categories
      .map((name, i) =>
        button(
          'option',
          escapeText(name),
          'choice' + (name === draft.category ? ' selected' : ''),
          `data-index="${i}" aria-pressed="${name === draft.category}"`,
        ),
      )
      .join('')}</div>` + button('done', 'Done', 'action', draft.category ? '' : 'disabled'),
  );
}
function play() {
  const title = nav('Room ' + room.code) + `<h1>Round ${room.round}</h1>`;
  const finish = room.host ? button('end', 'End round', 'action outline') : '';
  const card = room.card;
  if (!card)
    return (
      title +
      `<div class="reveal">${logo}<h2>You’re in!</h2><p>Your first card comes next round.</p></div>${roster()}${finish}`
    );
  const answer = card.spy ? 'Chameleon' : card.word;
  return (
    title +
    `<div class="round-head"><p>Category</p><h2 class="category">${escapeText(room.category)}</h2></div>
    <button id="card" data-action="flip" class="card" aria-label="Reveal private card" aria-pressed="false">
    <span class="faces">
      <span class="side back" aria-hidden="true">?</span>
      <span class="side front" aria-hidden="true"><span class="star">✦</span>
      <span>${card.spy ? 'You’re the' : 'Your word'}</span>
      <span class="answer">${escapeText(answer)}</span>
      ${card.peers?.length ? `<span class="peers">Teammate${card.peers.length > 1 ? 's' : ''}<br>${escapeText(card.peers.slice(0, 2).join(', '))}${card.peers.length > 2 ? ' +' + (card.peers.length - 2) : ''}</span>` : ''}
      <span class="star last">✦</span></span>
    </span></button>
    <span class="hint">Tap to reveal</span>
    ${card.peers?.length > 2 ? button('peers', 'See all teammates', 'link', 'hidden') : ''}
    ${finish}`
  );
}
function results() {
  return (
    nav('Room ' + room.code) +
    `<h1 class="center">Round ${room.round} results</h1>
    <div class="reveal"><p>Secret word</p><span class="display">${escapeText(room.result.word)}</span>
    <p>${escapeText(room.category)}</p><hr><h3>${room.result.spies.length === 1 ? 'Chameleon' : 'Chameleons'}</h3>
    ${room.result.spies.map((n) => '<strong class="names">' + escapeText(n) + '</strong>').join('')}</div>
    ${room.host ? button('next', 'Next round') : '<p class="center">Waiting for the next round…</p>'}`
  );
}
function sizeAnswer() {
  const a = document.querySelector('.answer');
  if (!a) return;
  const width = a.parentElement.clientWidth - 30;
  const ctx = document.createElement('canvas').getContext('2d');
  ctx.font = '700 100px Poppins, sans-serif';
  const longest = Math.max(...a.textContent.split(' ').map((w) => ctx.measureText(w).width));
  a.style.setProperty(
    '--size',
    Math.max(
      16,
      Math.min(
        55,
        Math.floor((100 * width) / longest),
        Math.floor((width * 2.1) / a.textContent.length),
      ),
    ) + 'px',
  );
}
function hideCard() {
  const card = document.querySelector('#card');
  if (card?.classList.contains('flipped')) flip();
  if (modal.open && modal.dataset.private) modal.close();
}
function flip() {
  const card = document.querySelector('#card');
  const open = card.classList.toggle('flipped');
  card.setAttribute('aria-pressed', String(open));
  card.setAttribute(
    'aria-label',
    open
      ? card.querySelector('.front').innerText.replaceAll('✦', '') + '. Tap to hide.'
      : 'Reveal private card',
  );
  document.querySelector('.hint').textContent = open ? 'Tap to hide' : 'Tap to reveal';
  const more = document.querySelector('[data-action=peers]');
  if (more) more.hidden = !open;
}
function render(animate = true) {
  const view = {
    home,
    create: entry,
    join: entry,
    lobby,
    setup,
    play,
    results,
    loading: () => '<p class="center">Reconnecting…</p>',
  };
  const content = view[screen]();
  if (!animate && previousView === content) return;
  previousView = content;
  const oldFocus = document.activeElement?.dataset?.action;
  app.innerHTML = `<section class="screen ${screen === 'play' ? 'round' : screen} ${animate ? 'enter' : ''}">${content}</section>`;
  if (animate) window.scrollTo(0, 0);
  else if (oldFocus && !modal.open)
    app.querySelector('[data-action="' + oldFocus + '"]')?.focus({ preventScroll: true });
  sizeAnswer();
  connectionStatus();
}
function navigate(next) {
  if (modal.open) modal.close();
  screen = next;
  render();
}

// The server decides membership, timing and roles. Realtime carries only revision numbers.
function getClient() {
  if (client) return client;
  if (
    !/^https:\/\/[a-z0-9-]+\.supabase\.co\/?$/i.test(cfg.url) ||
    !cfg.publishableKey.startsWith('sb_publishable_')
  ) {
    throw new Error('Check config.js. Use the Project URL and sb_publishable_ key from Supabase.');
  }
  client = window.supabase.createClient(cfg.url, cfg.publishableKey);
  return client;
}
async function request(action, code, data) {
  if (demo) return walkthrough(action, data, room);
  const db = getClient();
  if (!room) {
    const {
      data: { session },
      error,
    } = await db.auth.getSession();
    if (error) throw error;
    if (!session) {
      const auth = await db.auth.signInAnonymously();
      if (auth.error) throw auth.error;
    }
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 12000);
  try {
    const { data: reply, error } = await db
      .rpc('chameleon', {
        p_action: action,
        p_code: code,
        p_data: data,
      })
      .abortSignal(controller.signal);
    if (error) throw error;
    if (!reply) throw new Error('No response from the room.');
    return reply;
  } finally {
    clearTimeout(timer);
  }
}
function watch() {
  if (demo || channel) return;
  channel = client
    .channel('matcha-' + room.id)
    .on(
      'postgres_changes',
      {
        event: 'UPDATE',
        schema: 'public',
        table: 'chameleon_updates',
        filter: 'room_id=eq.' + room.id,
      },
      sync,
    )
    .subscribe((status) => {
      if (status === 'SUBSCRIBED') sync();
    });
}
function reset() {
  room = null;
  draft = null;
  disconnected = false;
  pending = false;
  save('code', '');
  if (channel) {
    client.removeChannel(channel);
    channel = null;
  }
  navigate('home');
}
function accept(next, action) {
  if (next.gone || next.left) {
    if (room || screen === 'loading') reset();
    if (next.gone) showError(next.gone);
    return;
  }
  const old = room;
  const changed =
    !old || old.phase !== next.phase || old.round !== next.round || old.host !== next.host;
  room = next;
  disconnected = false;
  lastResponse = Date.now();
  leaseStart = lastResponse - next.hostAge * 1000;
  if (!old) {
    if (!demo) save('code', room.code);
    watch();
  } else if (old.host !== room.host) {
    const newHost = room.players.find((p) => p.host);
    notify(room.host ? 'You’re the new host.' : newHost.name + ' is the new host.');
  }
  if (changed) {
    draft = { count: room.count, team: room.team, category: '' };
    navigate(action === 'next' && room.host ? 'setup' : room.phase);
  } else {
    render(false);
    connectionStatus();
  }
}
function showError(message) {
  const target = document.querySelector('#error');
  if (target) {
    target.hidden = false;
    target.textContent = message;
  } else notify(message);
}
function friendlyError(e) {
  const msg = e.message || String(e);
  if (/anonymous sign-ins|anonymous provider/i.test(msg))
    return 'Enable anonymous sign-ins in Supabase Authentication.';
  if (/PGRST202|schema cache|function public.chameleon/i.test(msg + ' ' + e.code))
    return 'Run supabase/setup.sql in your Supabase project, then reload.';
  if (/abort|failed to fetch|networkerror|load failed/i.test(msg))
    return 'Could not reach Supabase. Check your connection and config.js.';
  return msg;
}
async function send(action, data = {}, code = room?.code || '') {
  if (busy) {
    if (action === 'sync') pending = true;
    else if (syncing && room && !queuedAction) {
      queuedAction = { action, data, code, phase: room.phase, round: room.round };
    }
    return;
  }
  busy = true;
  syncing = action === 'sync';
  const submit = app.querySelector('form .action');
  if (submit) submit.disabled = true;
  const err = document.querySelector('#error');
  if (err) err.hidden = true;
  try {
    const reply = await request(action, code, { round: room?.round || 0, ...data });
    accept(reply, action);
  } catch (e) {
    if (room && action === 'sync') {
      disconnected = true;
      connectionStatus();
    } else {
      if (screen === 'loading') {
        navigate('home');
        notify('Refresh to reconnect to your previous room.');
      }
      showError(friendlyError(e));
      if (room) pending = true;
    }
  } finally {
    if (submit) submit.disabled = false;
    busy = false;
    syncing = false;
    if (queuedAction) {
      const job = queuedAction;
      queuedAction = null;
      if (
        room &&
        job.code === room.code &&
        job.round === room.round &&
        room.phase === job.phase &&
        !disconnected
      ) {
        send(job.action, job.data, job.code);
        return;
      }
      if (disconnected) notify('Reconnecting. Please try again.');
    }
    if (pending && room) {
      pending = false;
      setTimeout(sync, 50);
    }
  }
}
function sync() {
  if (room && !demo) send('sync');
}
function connectionStatus() {
  const banner = document.querySelector('#connection');
  if (!banner || !room || demo) return;
  const age = Math.floor((Date.now() - leaseStart) / 1000);
  const offline = disconnected || Date.now() - lastResponse > 16000;
  banner.hidden = !offline && (room.host || age < 13);
  if (!banner.hidden)
    banner.textContent = offline
      ? 'Connection lost. Reconnecting…'
      : age >= 60
        ? 'Checking host…'
        : 'Host disconnected. Transferring in ' + (60 - age) + 's…';
}
setInterval(() => {
  if (!room || demo) return;
  connectionStatus();
  if (
    !busy &&
    (Date.now() - lastResponse >= 5000 || (!room.host && Date.now() - leaseStart >= 60000))
  )
    sync();
}, 500);
document.addEventListener('visibilitychange', () => {
  if (document.hidden) hideCard();
  else sync();
});
window.addEventListener('pagehide', hideCard);
window.addEventListener('online', sync);
window.addEventListener('pageshow', (e) => {
  if (e.persisted) sync();
});
window.addEventListener('resize', sizeAnswer);
modal.addEventListener('close', () => delete modal.dataset.private);
modal.addEventListener('click', (e) => {
  const rect = modal.getBoundingClientRect();
  if (
    e.target === modal &&
    (e.clientX < rect.left ||
      e.clientX > rect.right ||
      e.clientY < rect.top ||
      e.clientY > rect.bottom)
  )
    modal.close();
});
app.addEventListener('submit', (e) => {
  e.preventDefault();
  const form = new FormData(e.target);
  const name = String(form.get('name')).trim().replace(/\s+/g, ' ');
  const code = String(form.get('code') || '')
    .trim()
    .toUpperCase();
  if (!name) return showError('Enter a nickname.');
  if (screen === 'join' && !/^[A-Z2-9]{5}$/.test(code))
    return showError('Enter the five-character room code.');
  save('nickname', name);
  send(screen, { name }, code);
});
document.addEventListener('click', async (e) => {
  const b = e.target.closest('button[data-action]');
  if (!b || b.disabled) return;
  switch (b.dataset.action) {
    case 'home':
    case 'create':
    case 'lobby':
      navigate(b.dataset.action);
      break;
    case 'join':
      if (!demo) {
        navigate('join');
        break;
      }
    // A blank configuration deliberately has no shared lobby.
    case 'explain':
      popup(
        'Local preview',
        '<p>Choose Create room to try a round with sample players. Your card alternates between a word and the Chameleon role.</p><p>For multiplayer, follow README.md to connect Supabase in config.js. Everyone then opens the same website.</p>' +
          button('close', 'Got it'),
      );
      break;
    case 'how':
      instructions();
      break;
    case 'menu':
      menu();
      break;
    case 'close':
    case 'done':
      modal.close();
      break;
    case 'confirm':
      modal.close();
      confirmAction();
      break;
    case 'remove': {
      const player = room.players.find((p) => p.slot === b.dataset.slot);
      if (!player) return modal.close();
      confirmBox(
        'Remove player?',
        escapeText(player.name) + ' won’t be able to rejoin this room with this session.',
        'Remove player',
        () => send('remove', { slot: player.slot }),
      );
      break;
    }
    case 'leave':
      confirmBox(
        'Leave this room?',
        room.host
          ? 'Hosting passes to another player immediately if anyone stays.'
          : 'Leaving gives up your seat and current card.',
        'Leave room',
        () => send('leave'),
      );
      break;
    case 'copy':
      try {
        await navigator.clipboard.writeText(room.code);
        notify('Room code copied');
      } catch {
        notify('Room code: ' + room.code);
      }
      break;
    case 'setup':
      navigate('setup');
      break;
    case 'less':
      draft.count--;
      render(false);
      break;
    case 'more':
      draft.count++;
      render(false);
      break;
    case 'team':
      draft.team = !draft.team;
      render(false);
      break;
    case 'pick':
      picker();
      break;
    case 'option':
      draft.category = room.categories[Number(b.dataset.index)];
      modal.querySelectorAll('.choice').forEach((x) => {
        x.classList.toggle('selected', x === b);
        x.setAttribute('aria-pressed', String(x === b));
      });
      modal.querySelector('[data-action=done]').disabled = false;
      render(false);
      break;
    case 'start':
      send('start', { ...draft, team: draft.count > 1 && draft.team });
      break;
    case 'flip':
      flip();
      break;
    case 'peers':
      modal.dataset.private = 'true';
      popup(
        'Your teammates',
        room.card.peers.map((p) => '<p class="names">' + escapeText(p) + '</p>').join('') +
          button('close', 'Done'),
      );
      break;
    case 'end':
      hideCard();
      confirmBox(
        'End this round?',
        'Everyone will see the word and the Chameleons.',
        'Reveal results',
        () => send('end'),
      );
      break;
    case 'next':
      send('next');
      break;
  }
});
if (!demo && read('code')) {
  navigate('loading');
  send('sync', {}, read('code'));
} else render();
document.fonts.ready.then(sizeAnswer);
