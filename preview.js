// The walkthrough never connects to Supabase. Fake seats are only used without config.
function walkthrough(action, data, state) {
  if (action === 'create') {
    const names = [
      data.name,
      ...['Alex', 'David', 'Jordan', 'Sam', 'Emma', 'Kai']
        .filter((n) => n.toLowerCase() !== data.name.toLowerCase())
        .slice(0, 5),
    ];
    return {
      code: 'DEMO',
      phase: 'lobby',
      round: 0,
      self: '0',
      host: true,
      count: 1,
      team: false,
      categories: Object.keys(sampleWords),
      players: names.map((name, i) => ({ name, slot: String(i), host: i === 0, online: true })),
    };
  }
  const s = structuredClone(state);
  if (action === 'remove') s.players = s.players.filter((p) => p.slot !== data.slot);
  if (action === 'start') {
    const examples = sampleWords[data.category];
    const word = examples[s.round % examples.length];
    const spy = s.round % 2 === 1;
    const spies = s.players.slice(spy ? 0 : 1, data.count + (spy ? 0 : 1)).map((p) => p.name);
    s.demoResults = { word, spies };
    s.card = spy ? { spy, peers: data.team ? spies.slice(1) : null } : { spy, word };
    s.category = data.category;
    s.team = data.team;
    s.count = data.count;
    s.round++;
    s.phase = 'play';
  }
  if (action === 'end') {
    s.phase = 'results';
    s.result = s.demoResults;
    s.card = null;
  }
  if (action === 'next') s.phase = 'lobby';
  if (action === 'leave') return { left: true };
  return s;
}
