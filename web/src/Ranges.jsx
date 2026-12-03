import React, { useState, useEffect, useRef } from 'react';
import { handGrid, parseRange, playerNames, players } from './poker';
import { defaultRanges } from './settings';

export default function Ranges({ ranges, editing, onChange }) {
  const [active, setActive] = useState(null);
  const [weight, setWeight] = useState('100');
  const [error, setError] = useState('');
  const brush = Number(weight) / 100;
  const validBrush = weight !== '' && brush > 0 && brush <= 1;
  const player = players[active];
  const range = ranges[player];

  const stroke = useRef(null);
  const hover = useRef(null);
  const grid = useRef(null);
  const [entry, setEntry] = useState(null);

  function navigate(key, hand) {
    const cells = Array.from(grid.current.querySelectorAll('[data-hand]'));
    const index = cells.findIndex(cell => cell.dataset.hand === hand);
    let row = Math.floor(index / 13);
    let col = index % 13;
    if (key === 'ArrowLeft') col--;
    if (key === 'ArrowRight') col++;
    if (key === 'ArrowUp') row--;
    if (key === 'ArrowDown') row++;
    const clamp = n => Math.max(0, Math.min(12, n));
    hover.current = null;
    cells[index < 0 ? 0 : clamp(row) * 13 + clamp(col)].focus();
  }

  useEffect(() => {
    if (!editing || active === null) return;
    function typeWeight(event) {
      if (entry || stroke.current || event.ctrlKey || event.altKey || event.metaKey ||
          event.target.closest?.('input, textarea, select, [contenteditable="true"]')) return;
      if (!grid.current?.getClientRects().length) return;
      const hand = hover.current || document.activeElement?.dataset.hand;
      if (['ArrowLeft', 'ArrowUp', 'ArrowDown', 'ArrowRight'].includes(event.key)) {
        event.preventDefault();
        navigate(event.key, hand);
        return;
      }
      if (!hand) return;
      const digit = /^\d$/.test(event.key) ? event.key :
        event.shiftKey && /^Digit\d$/.test(event.code) ? event.code.slice(-1) : null;
      if (digit === null) return;
      event.preventDefault();
      setEntry({ hand, value: digit });
    }
    window.addEventListener('keydown', typeWeight);
    return () => window.removeEventListener('keydown', typeWeight);
  }, [editing, active, entry]);

  function select(index) {
    hover.current = null;
    setEntry(null);
    setActive(index === active ? null : index);
    setError('');
  }

  function apply(hand, value, edited) {
    if (value) edited[hand] = value;
    else delete edited[hand];
    onChange(player, { ...edited });
  }

  function start(event, hand) {
    if (event.button !== 0 || !event.isPrimary) return;
    if (event.shiftKey) {
      setEntry({ hand, value: String(Number(((range[hand] || 0) * 100).toPrecision(8))), select: true });
      return;
    }
    if (!validBrush) return;
    const value = range[hand] ? 0 : brush;
    stroke.current = { id: event.pointerId, value, edited: { ...range }, last: hand };
    event.currentTarget.setPointerCapture(event.pointerId);
    apply(hand, value, stroke.current.edited);
  }

  function move(event) {
    const cell = document.elementFromPoint(event.clientX, event.clientY)?.closest('[data-hand]');
    const hand = event.currentTarget.contains(cell) ? cell?.dataset.hand : null;
    hover.current = hand;
    const drag = stroke.current;
    if (!drag || drag.id !== event.pointerId || !hand || drag.last === hand) return;
    drag.last = hand;
    apply(hand, drag.value, drag.edited);
  }

  function load(csv, target) {
    const next = parseRange(csv);
    if (!Object.keys(next).length) throw new Error('The file contains no positive weights.');
    onChange(target, next);
  }

  async function loadFile(event) {
    const input = event.currentTarget;
    const file = input.files[0];
    input.value = '';
    if (!file) return;
    setError('');
    try {
      const csv = await file.text();
      if (input.isConnected) load(csv, player);
    } catch (problem) {
      if (input.isConnected) setError(problem.message);
    }
  }

  return (
    <>
      <div className="range-players">
        {playerNames.map((name, i) => (
          <button type="button" className="player" key={name}
            aria-expanded={editing && active === i} aria-controls={editing && active === i ? 'range-editor' : undefined}
            onClick={() => select(i)}>
            <span className="person-icon" aria-hidden="true" />
            {name}
          </button>
        ))}
      </div>
      {editing && active !== null && (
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
          <div ref={grid} className="range-grid" onPointerMove={move} onPointerLeave={() => { hover.current = null; }}
            onLostPointerCapture={() => { stroke.current = null; }}>
            {handGrid.flat().map((hand) => (
              <div className="range-square" key={hand}>
              <button type="button" data-hand={hand} aria-pressed={Boolean(range[hand])}
                aria-label={range[hand] ? `${hand}, ${Number((range[hand] * 100).toPrecision(4))}%` : hand}
                title={range[hand] ? `${Number((range[hand] * 100).toPrecision(4))}%` : undefined}
                style={range[hand] ? { '--hand-weight': Math.max(20, range[hand] * 100) + '%' } : undefined}
                onPointerDown={event => start(event, hand)}
                onClick={event => {
                  if (event.detail === 0 && validBrush) apply(hand, range[hand] ? 0 : brush, { ...range });
                }}>
                {hand}
              </button>
              {entry?.hand === hand && <form className="range-entry" onSubmit={event => {
                event.preventDefault();
                apply(hand, Number(entry.value) / 100, { ...range });
                event.currentTarget.previousElementSibling.focus();
                setEntry(null);
              }}>
                <input aria-label={hand + ' weight percentage'} type="number" min="0" max="100"
                  step="any" required autoFocus value={entry.value}
                  onFocus={event => { if (entry.select) event.target.select(); }}
                  onChange={event => setEntry({ hand, value: event.target.value })}
                  onBlur={() => setEntry(null)}
                  onKeyDown={event => {
                    if (event.key === 'Escape') event.currentTarget.form.previousElementSibling.focus();
                  }} />
              </form>}
              </div>
            ))}
          </div>
        </section>
      )}
      {editing && active !== null && <div className="range-hint"><div className="range-shortcut">
        <span>shift</span>
        <span className="arrow-pad" aria-label="Arrow keys">
          <span>←</span><span>↑</span><span>↓</span><span>→</span>
        </span>
        <span>0–9</span>
      </div>
        <small>or just drag and (shift) click</small>
      </div>}
    </>
  );
}
