export const players = ['hero', 'villain'];
export const playerNames = ['Hero', 'Villain'];
export const streets = ['Flop', 'Turn', 'River'];
export const suits = ['♠', '♥', '♦', '♣'];
const cardRanks = '23456789TJQKA';
const ranks = [...cardRanks].reverse();

export const handGrid = ranks.map((row, i) => ranks.map((col, j) => {
  if (i === j) return row + col;
  return i < j ? row + col + 's' : col + row + 'o';
}));
const handClasses = new Set(handGrid.flat());

export function parseRange(csv) {
  const [header, ...rows] = csv.trim().split(/\r?\n/);
  if (!/^hand\s*,\s*weight$/i.test(header)) {
    throw new Error('Use a CSV with a hand,weight header.');
  }

  const weights = {};
  for (const [index, row] of rows.entries()) {
    if (!row.trim()) continue;
    const [hand, raw, ...extra] = row.trim().split(',').map((value) => value.trim());
    const weight = Number(raw);
    if (!handClasses.has(hand) || !raw || extra.length || !Number.isFinite(weight)
        || weight < 0 || weight > 1 || Object.hasOwn(weights, hand)) {
      throw new Error(`Invalid hand or weight on line ${index + 2}.`);
    }
    weights[hand] = weight;
  }
  return Object.fromEntries(Object.entries(weights).filter(([, weight]) => weight > 0));
}

export function normalizeCard(value) {
  const card = value.trim().replace(/^10/, 'T').replace(/[♠♥♦♣]/g, (suit) => 'shdc'[suits.indexOf(suit)]);
  return card.slice(0, 1).toUpperCase() + card.slice(1).toLowerCase();
}

export function cardId(card) {
  return 'shdc'.indexOf(card[1]) * 13 + cardRanks.indexOf(card[0]);
}

export function cardLabel(id) {
  return cardRanks[id % 13] + suits[Math.floor(id / 13)];
}

export function cardCode(id) {
  return cardRanks[id % 13] + 'shdc'[Math.floor(id / 13)];
}

export function isCard(code) {
  return typeof code === 'string' && /^[2-9TJQKA][shdc]$/.test(code);
}

export function cardAlreadyUsed(board, index, card) {
  return isCard(card) && board.some((value, i) => i !== index && value === card);
}

export function randomBoard() {
  const deck = Array.from({ length: 52 }, (_, id) => cardCode(id));
  return Array.from({ length: 5 }, () => {
    const index = Math.floor(Math.random() * deck.length);
    return deck.splice(index, 1)[0];
  });
}

export async function sessionRequest(route, session, path) {
  const response = await fetch(`/api/${route}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ session, path }),
  });
  if (response.status === 204) return null;
  const result = await response.json();
  if (!response.ok || result.error) throw new Error(result.error || 'Request failed.');
  return result;
}

export async function extendBranch(path, choice, loadNode, preferredRunout = []) {
  const branch = [...path];
  while (true) {
    const from = branch.at(-1);
    const choices = [...from.choices, choice];
    const board = from.node.kind === 'deal' ? [...from.board, choice] : from.board;
    const node = await loadNode(choices);
    branch.push({ board, node, choices });
    if (node.kind !== 'deal') return branch;
    if (!node.cards.length) throw new Error('No legal card to deal.');
    const preferred = preferredRunout[board.length - 3];
    if (node.cards.includes(preferred)) {
      choice = preferred;
    } else {
      const cards = board.length === 3
        ? node.cards.filter((card) => card !== preferredRunout[1])
        : node.cards;
      choice = cards[Math.floor(Math.random() * cards.length)];
    }
  }
}

export const defaultExploitabilityCheckInterval = 3;

export const defaultPotSettings = { startingPot: '40', heroStack: '80', villainStack: '80' };

export function potTotal(settings) {
  const values = Object.keys(defaultPotSettings).map((key) => Number(settings[key]));
  const total = values.reduce((sum, value) => sum + value, 0);
  return values.every((value) => Number.isInteger(value) && value > 0) && total <= 2147483647 ? total : null;
}

export function getSolveRequest(board, ranges, betInputs, raiseInput, targetInput,
  checkIntervalInput = '', potSettings = defaultPotSettings) {
  const flop = board.slice(0, 3);
  if (flop.some((card) => !card)) {
    throw new Error('Enter all three flop cards.');
  }
  const cards = board.filter(Boolean);
  if (cards.some((card) => !isCard(card))) {
    throw new Error('Use a rank and suit for each card, such as As.');
  }
  if (new Set(cards).size !== cards.length) {
    throw new Error('Each board card must be different.');
  }
  for (const [i, player] of players.entries()) {
    if (!Object.keys(ranges[player]).length) {
      throw new Error(`Set a ${playerNames[i]} range before solving.`);
    }
  }

  if (potTotal(potSettings) === null) {
    throw new Error('Use positive whole numbers for the pot and stacks with a total up to 2147483647.');
  }
  const bets = {};
  for (const [i, player] of players.entries()) {
    const sizes = betInputs[player].filter(Boolean).map(Number);
    if (sizes.some((size) => !Number.isFinite(size) || size / 100 <= 0)) {
      throw new Error(`${playerNames[i]} bet sizes must be positive percentages.`);
    }
    bets[player] = sizes.map((size) => size / 100);
  }
  const raise = raiseInput === '' ? null : Number(raiseInput);
  if (raise !== null && (!Number.isFinite(raise) || raise <= 1)) {
    throw new Error('Raise multiplier must be greater than 1.');
  }

  const target = Number(targetInput);
  if (targetInput === '' || !Number.isFinite(target) || target < 0) {
    throw new Error('Enter a nonnegative exploitability target.');
  }
  const exploitabilityCheckInterval = checkIntervalInput === ''
    ? defaultExploitabilityCheckInterval : Number(checkIntervalInput);
  if (!Number.isSafeInteger(exploitabilityCheckInterval) || exploitabilityCheckInterval < 1) {
    throw new Error('Enter a positive whole number for the exploitability check interval.');
  }
  return {
    board: flop.join(''), target, exploitabilityCheckInterval,
    iterations: 10000,
    setup: { ranges, bets, raise, potSettings: {
      startingPot: Number(potSettings.startingPot),
      heroStack: Number(potSettings.heroStack),
      villainStack: Number(potSettings.villainStack),
    } },
  };
}
