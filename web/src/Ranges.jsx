import React, { useState } from 'react';
import { handGrid, parseRange, playerNames, players } from './poker';
import { defaultRanges } from './settings';

export default function Ranges({ ranges, onChange }) {
  const [active, setActive] = useState(null);
  const [weight, setWeight] = useState('100');
  const [error, setError] = useState('');
  const brush = Number(weight) / 100;
  const validBrush = weight !== '' && brush > 0 && brush <= 1;
  const player = players[active];
  const range = ranges[player];

  function select(index) {
    setActive(index === active ? null : index);
    setError('');
  }

  function toggle(hand) {
    const edited = { ...range };
    if (edited[hand] === brush) delete edited[hand];
    else edited[hand] = brush;
    onChange(player, edited);
  }

  function load(csv, target) {
    const next = parseRange(csv);
    if (!Object.keys(next).length) throw new Error('The file contains no positive weights.');
    onChange(target, next);
  }

  async function loadFile(event) {
    const file = event.target.files[0];
    event.target.value = '';
    if (!file) return;
    setError('');
    try {
      load(await file.text(), player);
    } catch (problem) {
      setError(problem.message);
    }
  }

  return (
    <>
      <div className="range-players">
        {playerNames.map((name, i) => (
          <button type="button" className="player" key={name}
            aria-expanded={active === i} aria-controls={active === i ? 'range-editor' : undefined}
            onClick={() => select(i)}>
            <span className="person-icon" aria-hidden="true" />
            {name}
          </button>
        ))}
      </div>
      {active !== null && (
        <section id="range-editor" className="range-editor" aria-label={`${playerNames[active]} range`}>
          <div className="range-toolbar">
            <label className="weight">Weight %
              <input type="number" min="0" max="100" step="any" value={weight}
                onChange={(event) => setWeight(event.target.value)} />
            </label>
            <button type="button" onClick={() => {
              setError('');
              onChange(player, defaultRanges[player]);
            }}>Load default</button>
            <label className="file-button">
              Load CSV
              <input type="file" accept=".csv,text/csv" aria-label={`Load ${playerNames[active]} CSV`}
                onChange={loadFile} />
            </label>
            <button type="button" disabled={!Object.keys(range).length} onClick={() => onChange(player, {})}>
              Clear
            </button>
          </div>
          {!validBrush && <p className="error">Enter a weight above 0% and up to 100%.</p>}
          {error && <p className="error" role="alert">{error}</p>}
          <div className="range-grid">
            {handGrid.flat().map((hand) => (
              <button type="button" key={hand} aria-pressed={Boolean(range[hand])}
                aria-label={range[hand] ? `${hand}, ${Number((range[hand] * 100).toPrecision(4))}%` : hand}
                title={range[hand] ? `${Number((range[hand] * 100).toPrecision(4))}%` : undefined}
                style={range[hand] ? { '--hand-weight': Math.max(20, range[hand] * 100) + '%' } : undefined}
                disabled={!validBrush} onClick={() => toggle(hand)}>
                {hand}
              </button>
            ))}
          </div>
        </section>
      )}
    </>
  );
}
