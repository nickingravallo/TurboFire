import React, { useState, useEffect, useRef } from 'react';
import { handGrid, parseRange, playerNames, players } from './poker';
import { defaultRanges } from './settings';

const hands = handGrid.flat();
const arrows = ['ArrowLeft', 'ArrowUp', 'ArrowDown', 'ArrowRight'];

function percent(value) {
  return Number(((value ?? 0) * 100).toPrecision(8));
}

function RangePreview({ range, blurred = false }) {
  return (
    <div className={`range-grid range-preview${blurred ? ' range-preview-blurred' : ''}`}
      aria-hidden={blurred || undefined}>
      {hands.map((hand) => (
        <span className="range-tile" key={hand} style={{ '--hand-weight': `${percent(range[hand])}%` }}
          title={blurred ? undefined : `${hand} ${percent(range[hand])}%`}>
          {hand}
        </span>
      ))}
    </div>
  );
}

function HandWeight({ hand, value, onChange }) {
  const [draft, setDraft] = useState(null);

  function step(delta) {
    setDraft(null);
    onChange(Math.max(0, Math.min(100, value + delta)) / 100);
  }

  return (
    <div className="hand-weight">
      <label htmlFor="hand-weight">{hand}</label>
      <input id="hand-weight" aria-label={`${hand} weight percentage`} type="number" min="0" max="100"
        step="any" value={draft ?? value} style={{ width: `${Math.max(1, String(draft ?? value).length)}ch` }}
        onChange={(event) => {
          const input = event.target;
          setDraft(input.value);
          if (input.value !== '' && input.validity.valid) onChange(input.valueAsNumber / 100);
        }}
        onBlur={() => setDraft(null)}
        onKeyDown={(event) => {
          if (event.key !== 'ArrowUp' && event.key !== 'ArrowDown') return;
          event.preventDefault();
          step(event.key === 'ArrowUp' ? 1 : -1);
        }} />
      <span aria-hidden="true">%</span>
      <div className="weight-stepper">
        <button type="button" aria-label={`Increase ${hand} weight`} onClick={() => step(1)}><span /></button>
        <button type="button" aria-label={`Decrease ${hand} weight`} onClick={() => step(-1)}><span /></button>
      </div>
    </div>
  );
}

export default function Ranges({ ranges, editing, onChange }) {
  const mobile = Boolean(window.solverRequest);
  const swipe = useRef(null);
  const [active, setActive] = useState(mobile ? 0 : null);
  const [currentHand, setCurrentHand] = useState(hands[0]);
  const [error, setError] = useState('');
  const [actionsOpen, setActionsOpen] = useState(false);
  const [dialog, setDialog] = useState(null);
  const [preset, setPreset] = useState(0);
  const player = players[active];
  const range = ranges[player];

  const stroke = useRef(null);
  const grid = useRef(null);
  const actionsToggle = useRef(null);
  const dialogElement = useRef(null);
  const [entry, setEntry] = useState(null);

  function navigate(key, hand, paint) {
    const cells = Array.from(grid.current.querySelectorAll('[data-hand]'));
    const index = cells.findIndex(cell => cell.dataset.hand === hand);
    let row = Math.floor(index / 13);
    let col = index % 13;
    if (key === 'ArrowLeft') col--;
    if (key === 'ArrowRight') col++;
    if (key === 'ArrowUp') row--;
    if (key === 'ArrowDown') row++;
    const clamp = n => Math.max(0, Math.min(12, n));
    const cell = cells[index < 0 ? 0 : clamp(row) * 13 + clamp(col)];
    cell.focus();
    if (paint && range[cell.dataset.hand] !== 1) apply(cell.dataset.hand, 1, { ...range });
  }

  useEffect(() => {
    if (!editing || active === null || dialog) return;
    function typeWeight(event) {
      if (entry || stroke.current || event.ctrlKey || event.altKey || event.metaKey ||
          event.defaultPrevented || event.target.closest?.('input, textarea, select, [contenteditable="true"], .range-menu, .weight-stepper')) return;
      if (!grid.current?.getClientRects().length) return;
      if (arrows.includes(event.key)) {
        event.preventDefault();
        navigate(event.key, currentHand, event.shiftKey);
        return;
      }
      const digit = /^\d$/.test(event.key) ? event.key :
        event.shiftKey && /^Digit\d$/.test(event.code) ? event.code.slice(-1) : null;
      if (digit === null) return;
      event.preventDefault();
      setEntry({ hand: currentHand, value: digit });
    }
    window.addEventListener('keydown', typeWeight);
    return () => window.removeEventListener('keydown', typeWeight);
  }, [editing, active, entry, dialog, currentHand, range]);

  useEffect(() => {
    if (dialog) dialogElement.current?.showModal();
  }, [dialog]);

  function select(index) {
    setEntry(null);
    setCurrentHand(hands[0]);
    setActive(!mobile && index === active ? null : index);
    setActionsOpen(false);
    setError('');
  }

  function apply(hand, value, edited) {
    if (value) edited[hand] = value;
    else delete edited[hand];
    onChange(player, { ...edited });
  }

  function start(event, hand) {
    if (mobile || event.button !== 0 || !event.isPrimary) return;
    setCurrentHand(hand);
    if (event.shiftKey) {
      setEntry({ hand, value: String(percent(range[hand])), select: true });
      return;
    }
    const value = range[hand] ? 0 : 1;
    stroke.current = { id: event.pointerId, value, edited: { ...range }, last: hand };
    event.currentTarget.setPointerCapture(event.pointerId);
    apply(hand, value, stroke.current.edited);
  }

  function move(event) {
    if (mobile) return;
    const cell = document.elementFromPoint(event.clientX, event.clientY)?.closest('[data-hand]');
    const hand = event.currentTarget.contains(cell) ? cell?.dataset.hand : null;
    if (hand) setCurrentHand(hand);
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
    closeActions();
    setError('');
    try {
      const csv = await file.text();
      if (input.isConnected) load(csv, player);
    } catch (problem) {
      if (input.isConnected) setError(problem.message);
    }
  }

  function closeActions() {
    actionsToggle.current.focus();
    setActionsOpen(false);
  }

  function closeDialog() {
    dialogElement.current.close();
    setDialog(null);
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
      {(!editing || active === null) && <RangePreview range={defaultRanges.hero} blurred />}
      {editing && active !== null && (
        <section id="range-editor" className="range-editor" aria-label={`${playerNames[active]} range`}>
          <div className="range-toolbar">
            {mobile && <input type="range" min="0" max="100" aria-label={currentHand}
              value={percent(range[currentHand])}
              onChange={event => apply(currentHand, event.target.valueAsNumber / 100, { ...range })} />}
            <HandWeight key={currentHand} hand={currentHand} value={percent(range[currentHand])}
              onChange={(value) => apply(currentHand, value, { ...range })} />
            <div className="range-menu" onKeyDown={(event) => {
              if (event.key === 'Escape' && actionsOpen) closeActions();
            }}>
              <button type="button" className="range-menu-toggle" ref={actionsToggle} aria-label="Range actions"
                aria-expanded={actionsOpen} aria-controls="range-menu-actions" onClick={() => setActionsOpen(!actionsOpen)}>
                <span aria-hidden="true" />
              </button>
              <div id="range-menu-actions" className="range-menu-reveal" inert={!actionsOpen}>
                <div className="range-menu-actions">
                  <button type="button" onClick={() => {
                    setPreset(active);
                    setDialog('default');
                  }}>Load Default</button>
                  <label className="file-button">
                    Load CSV
                    <input key={player} type="file" accept=".csv,text/csv" aria-label={`Load ${playerNames[active]} CSV`}
                      onChange={loadFile} />
                  </label>
                  {mobile && <button type="button" aria-label="Save CSV" disabled={!Object.keys(range).length}
                    onClick={() => { window.exportRange(player, range); closeActions(); }}>
                    <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" aria-hidden="true">
                      <path d="M12 2v13m-5-5 5 5 5-5M4 15v6h16v-6" />
                    </svg>
                  </button>}
                  <button type="button" disabled={!Object.keys(range).length} onClick={() => setDialog('clear')}>Clear</button>
                </div>
              </div>
            </div>
          </div>
          {error && <p className="error" role="alert">{error}</p>}
          <div ref={grid} className="range-grid" onPointerMove={move}
            onTouchStart={event => { swipe.current = event.touches[0]; }}
            onTouchEnd={event => {
              if (!mobile || !swipe.current) return;
              const end = event.changedTouches[0];
              const dx = end.clientX - swipe.current.clientX;
              const dy = end.clientY - swipe.current.clientY;
              swipe.current = null;
              if (Math.abs(dx) > Math.max(40, Math.abs(dy) * 1.5)) select(dx < 0 ? 1 : 0);
            }}
            onLostPointerCapture={() => { stroke.current = null; }}>
            {hands.map((hand) => (
              <div className="range-square" key={hand}>
                <button type="button" className="range-tile" data-hand={hand} aria-current={mobile && currentHand === hand ? "true" : undefined} aria-pressed={Boolean(range[hand])}
                  aria-label={`${hand}, ${percent(range[hand])}%`}
                  style={{ '--hand-weight': `${percent(range[hand])}%` }}
                  onFocus={() => setCurrentHand(hand)}
                  onPointerDown={event => start(event, hand)}
                  onClick={event => {
                    if (mobile) setCurrentHand(hand);
                    else if (event.detail === 0) apply(hand, range[hand] ? 0 : 1, { ...range });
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
          {dialog && (
            <dialog className="range-dialog" ref={dialogElement} aria-labelledby="range-dialog-title"
              onCancel={(event) => { event.preventDefault(); closeDialog(); }}>
              <h2 id="range-dialog-title">{dialog === 'default' ? 'Load Default' : `Clear ${playerNames[active]} range?`}</h2>
              {dialog === 'default' && (
                <>
                  <div className="range-presets">
                    {playerNames.map((name, i) => (
                      <button type="button" key={name} aria-pressed={preset === i} onClick={() => setPreset(i)}>{name}</button>
                    ))}
                  </div>
                  <RangePreview range={defaultRanges[players[preset]]} />
                </>
              )}
              <div className="range-dialog-actions">
                <button type="button" autoFocus onClick={closeDialog}>Cancel</button>
                <button type="button" onClick={() => {
                  onChange(player, dialog === 'default' ? defaultRanges[players[preset]] : {});
                  setError('');
                  closeDialog();
                  closeActions();
                }}>{dialog === 'default' ? 'Load Default' : 'Clear'}</button>
              </div>
            </dialog>
          )}
        </section>
      )}
      {editing && active !== null && <div className="range-hint"><div className="range-shortcut">
        <span>shift</span>
        <span className="arrow-pad" role="img" aria-label="Arrow keys">
          <span /><span /><span /><span />
        </span>
        <span>0–9</span>
      </div>
        <small>or just drag and (shift) click</small>
      </div>}
    </>
  );
}
