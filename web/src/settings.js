import exampleHero from '../../ranges/hu_bb_vs_sb/bb_3bet.csv?raw';
import exampleVillain from '../../ranges/hu_bb_vs_sb/sb_call_3bet.csv?raw';
import { defaultExploitabilityCheckInterval, handGrid, isCard, parseRange, players } from './poker';

const storageKey = 'turbofire.settings.v1';
const handClasses = new Set(handGrid.flat());

export const defaultRanges = {
  hero: parseRange(exampleHero),
  villain: parseRange(exampleVillain),
};
const defaultBets = ['33', '50', '100'];

function numericInput(value) {
  return typeof value === 'string' && value.trim() !== ''
    && Number.isFinite(Number(value));
}

export function readSettings() {
  let saved;
  try {
    saved = JSON.parse(window.localStorage.getItem(storageKey));
  } catch {
    // Storage can be unavailable, including in private browsing.
  }
  const settings = {
    board: ['', '', '', '', ''],
    ranges: { ...defaultRanges },
    bets: { hero: defaultBets, villain: defaultBets },
    raise: '2.5',
    target: '0.25',
    samplingThreshold: '16',
    rareActionCutoff: '2',
    exploitabilityCheckInterval: String(defaultExploitabilityCheckInterval),
  };
  if (!saved) return settings;

  const seen = new Set();
  if (Array.isArray(saved.board)) {
    settings.board = settings.board.map((_, index) => {
      const card = saved.board[index];
      if (!isCard(card) || seen.has(card)) return '';
      seen.add(card);
      return card;
    });
  }
  for (const player of players) {
    const range = saved.ranges?.[player];
    if (range && typeof range === 'object' && !Array.isArray(range)) {
      settings.ranges[player] = Object.fromEntries(Object.entries(range)
        .filter(([hand, weight]) => handClasses.has(hand) && Number.isFinite(weight) && weight > 0 && weight <= 1));
    }
    const sizes = saved.bets?.[player];
    if (Array.isArray(sizes) && sizes.length === 3
        && sizes.every((size) => size === '' || (numericInput(size) && Number(size) > 0))) {
      settings.bets[player] = sizes;
    }
  }
  if (saved.raise === '' || (numericInput(saved.raise) && Number(saved.raise) > 1)) settings.raise = saved.raise;
  if (numericInput(saved.target) && Number(saved.target) >= 0) settings.target = saved.target;
  if (saved.samplingThreshold === '' || (numericInput(saved.samplingThreshold) && Number(saved.samplingThreshold) >= 0)) {
    settings.samplingThreshold = saved.samplingThreshold;
  }
  if (saved.rareActionCutoff === '' || (numericInput(saved.rareActionCutoff)
      && Number(saved.rareActionCutoff) >= 0 && Number(saved.rareActionCutoff) <= 100)) {
    settings.rareActionCutoff = saved.rareActionCutoff;
  }
  const checkInterval = saved.exploitabilityCheckInterval;
  if (typeof checkInterval === 'string' && Number.isSafeInteger(Number(checkInterval)) && Number(checkInterval) >= 1) {
    settings.exploitabilityCheckInterval = checkInterval;
  }
  return settings;
}

export function saveSettings(settings) {
  try {
    window.localStorage.setItem(storageKey, JSON.stringify(settings));
  } catch {
    // Settings still work for the current session.
  }
}
