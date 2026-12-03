import React, { useEffect, useRef, useState } from 'react';
import CompletionWave from './CompletionWave';
import { createRoot } from 'react-dom/client';
import { cardAlreadyUsed, cardCode, cardId, cardLabel, defaultExploitabilityCheckInterval, getSolveRequest, isCard, normalizeCard, playerNames, players, randomBoard, sessionRequest, streets, suits } from './poker';
import Ranges from './Ranges';
import Tree from './Tree';
import { readSettings, saveSettings } from './settings';
import './style.css';

const tabs = ['Ranges', 'Actions', 'Solver'];

function Board({ board, onChange, onRandom }) {
  const [focused, setFocused] = useState(null);

  return (
    <>
      <div className="board">
        <button type="button" className="random-board" aria-label="Shuffle board" onClick={() => {
          setFocused(null);
          onRandom();
        }}>
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.75" aria-hidden="true">
            <path d="M3 6h2c5 0 9 12 14 12h2m-4-4 4 4-4 4M3 18h2c5 0 9-12 14-12h2m-4-4 4 4-4 4" />
          </svg>
        </button>
        {[[0, 1, 2], [3], [4]].map((indices, street) => (
          <div className="cards" key={streets[street]}>
            {indices.map((i) => (
              <input type="text" key={i} aria-label={street === 0 ? `Flop card ${i + 1}` : streets[street]}
                className={/^[2-9TJQKA][hd]$/.test(board[i]) ? 'red-suit' : undefined}
                maxLength={3} placeholder="–" autoComplete="off" spellCheck={false}
                value={isCard(board[i]) ? cardLabel(cardId(board[i])) : board[i]}
                onFocus={() => setFocused(i)}
                onClick={() => setFocused(i)}
                onKeyDown={(event) => { if (event.key === 'Escape') setFocused(null); }}
                onChange={(event) => onChange(i, normalizeCard(event.target.value))} />
            ))}
          </div>
        ))}
      </div>
      {focused !== null && (
        <div className="card-picker" aria-label="Card picker">
          <button type="button" className="picker-close" aria-label="Close card picker"
            onClick={() => setFocused(null)}>×</button>
          <div className="deal-options">
            {suits.map((suit, row) => (
              <div className="suit-row" key={suit}>
                {Array.from({ length: 13 }, (_, rank) => row * 13 + rank).map((id) => (
                  <button type="button" key={id} className={row === 1 || row === 2 ? 'red-suit' : undefined}
                    disabled={cardAlreadyUsed(board, focused, cardCode(id))}
                    aria-pressed={board[focused] === cardCode(id)}
                    onClick={() => {
                      onChange(focused, cardCode(id));
                      setFocused(null);
                    }}>
                    {cardLabel(id)}
                  </button>
                ))}
              </div>
            ))}
          </div>
        </div>
      )}
    </>
  );
}

function Actions({ bets, raise, onBetChange, onRaiseChange }) {
  return (
    <div className="betting">
      <div className="bet-heading">Bet sizes (% pot)</div>
      {players.map((player, i) => (
        <div className="bet-row" key={player}>
          <span>{playerNames[i]}</span>
          {bets[player].map((size, j) => (
            <input type="number" step="any" placeholder="–" key={j}
              aria-label={`${playerNames[i]} bet ${j + 1} (% pot)`} value={size}
              onChange={(event) => onBetChange(player, j, event.target.value)} />
          ))}
        </div>
      ))}
      <label className="raise-row">
        Raise (× bet)
        <input type="number" step="any" placeholder="–" value={raise}
          onChange={(event) => onRaiseChange(event.target.value)} />
      </label>
    </div>
  );
}

function SolverUsage({ usage, label, finished }) {
  const activity = finished ? usage?.activity : null;
  const pool = activity?.pool;
  const workers = pool?.workers ?? [{ job: 0 }];

  if (finished && !activity) return null;

  const totals = (
    <span className="usage-totals">
          <span title="100% is one CPU core">
            CPU {usage?.cpuPercent == null ? '–' : `${usage.cpuPercent.toFixed(0)}%`}
          </span>
          <span>RAM {usage?.ramBytes == null ? '–' : `${(usage.ramBytes / 1048576).toFixed(0)} MiB`}</span>
        </span>
  );

  return (
    <details className="solver-usage">
      <summary aria-label={finished ? 'Solver usage' : `${label}, solver usage`}>
        {finished ? 'Solver threads' : label}
      </summary>
      <div className="usage-details">
        {!finished && totals}
        {pool && <p>{pool.completed}/{pool.jobs} subtree jobs completed</p>}
        {activity && (
          <table aria-label="Solver threads">
            <thead>
              <tr><th scope="col">Thread</th><th scope="col">Status</th>{pool && <th scope="col">Jobs done</th>}</tr>
            </thead>
            <tbody>
              {workers.map((worker, i) => {
                const thread = i === 0 ? 'Main worker' : `Pool worker ${i}`;
                return (
                  <tr key={thread}>
                    <th scope="row">{thread}</th><td>Idle</td>{pool && <td>{worker.completed}</td>}
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </div>
    </details>
  );
}

function solveCompletion(exploitability, target) {
  if (!exploitability) return 0;
  const { initial, best } = exploitability;
  if (best <= target) return 100;
  const gap = initial - target;
  const scale = Math.max(target, gap / 100);
  return Math.floor(100 * (1 - Math.log1p((best - target) / scale) / Math.log1p(gap / scale)));
}

function SolveProgress({ completion, paused, finished, usage }) {
  const label = `${completion}% complete`;

  return (
    <div className="solve-progress">
      {!finished && <div className="progress-track" role="progressbar" aria-label="Progress toward exploitability target"
        aria-valuenow={completion} aria-valuemin={0} aria-valuemax={100}>
        <CompletionWave paused={paused} />
      </div>}
      <SolverUsage usage={usage} label={label} finished={finished} />
    </div>
  );
}

function SidebarSetting({ id, label, value, onChange, disabled, min = 0, max, step = 'any', placeholder = 'Off', children }) {
  return (
    <div className="sidebar-setting">
      <label htmlFor={id}>{label}</label>
      <input id={id} type="number" min={min} max={max} step={step} placeholder={placeholder} disabled={disabled}
        value={value} onChange={(event) => onChange(event.target.value)} />
      {children && (
        <details>
          <summary aria-label={`About ${label}`}>i</summary>
          <p>{children}</p>
        </details>
      )}
    </div>
  );
}

function App() {
  const [tab, setTab] = useState('Solver');
  const [menu, setMenu] = useState(false);
  const [settings] = useState(readSettings);
  const [board, setBoard] = useState(settings.board);
  const [pendingBoard, setPendingBoard] = useState(null);
  const [ranges, setRanges] = useState(settings.ranges);
  const [bets, setBets] = useState(settings.bets);
  const [raise, setRaise] = useState(settings.raise);
  const [tree, setTree] = useState(null);
  const [target, setTarget] = useState(settings.target);
  const [rareActionCutoff, setRareActionCutoff] = useState(settings.rareActionCutoff);
  const [exploitabilityCheckInterval, setExploitabilityCheckInterval] = useState(settings.exploitabilityCheckInterval);
  const [usage, setUsage] = useState(null);
  const [progress, setProgress] = useState(null);
  const [exploitability, setExploitability] = useState(null);
  const [session, setSession] = useState(null);
  const [paused, setPaused] = useState(false);
  const [control, setControl] = useState(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const revision = useRef(0);

  useEffect(() => {
    if (!menu) return;
    function close(event) {
      if (event.key === 'Escape') setMenu(false);
    }
    window.addEventListener('keydown', close);
    return () => window.removeEventListener('keydown', close);
  }, [menu]);

  useEffect(() => {
    saveSettings({ board, ranges, bets, raise, target, rareActionCutoff, exploitabilityCheckInterval });
  }, [board, ranges, bets, raise, target, rareActionCutoff, exploitabilityCheckInterval]);

  function resetResult() {
    revision.current += 1;
    setTree(null);
    setPendingBoard(null);
    setProgress(null);
    setExploitability(null);
    setUsage(null);
    setError('');
  }

  function solve(event) {
    event.preventDefault();
    if (!busy && !pendingBoard) startSolve();
  }

  function changeBoard(next, confirmed = false) {
    if (next.every((card, index) => card === board[index])) {
      setPendingBoard(null);
      setError('');
      return;
    }
    if (tree && !confirmed) {
      setPendingBoard(next);
      setError('');
      return;
    }
    setBoard(next);
    resetResult();
  }

  async function startSolve(resumeId = null) {
    let request;
    try {
      request = resumeId === null
        ? getSolveRequest(board, ranges, bets, raise, target, exploitabilityCheckInterval)
        : { session: resumeId };
    } catch (problem) {
      setError(problem.message);
      return;
    }
    if (resumeId === null) resetResult();
    const submitted = revision.current;
    setBusy(true);
    setSession(null);
    setPaused(false);
    setControl(null);
    setError('');
    try {
      const response = await fetch(resumeId === null ? '/api/train' : '/api/continue', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(request),
      });
      if (!response.ok) {
        const result = await response.json().catch(() => null);
        throw new Error(result?.error || 'Solver unavailable.');
      }
      if (resumeId !== null && submitted === revision.current) {
        setTree(null);
        setProgress({ status: 'training' });
      }
      const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
      let pending = '';
      let id;
      let finished = false;
      try {
        while (true) {
          const { value, done } = await reader.read();
          if (done) break;
          pending += value;
          const lines = pending.split('\n');
          pending = lines.pop();
          for (const line of lines) {
            if (!line || submitted !== revision.current) continue;
            const update = JSON.parse(line);
            if (update.error) throw new Error(update.error);
            if (update.status === 'cancelled') return;
            if (update.session) {
              id = update.session;
              setSession(id);
              continue;
            }
            if (Object.hasOwn(update, 'ramBytes')) {
              setUsage((previous) => ({
                ramBytes: update.ramBytes,
                cpuPercent: update.cpuPercent,
                activity: update.activity ?? previous?.activity,
              }));
            }
            if (!Object.hasOwn(update, 'iteration')) continue;
            setProgress({ status: update.status, resumable: update.resumable });
            if (typeof update.exploitability === 'number') {
              setExploitability((previous) => ({
                initial: previous?.initial ?? update.exploitability,
                best: Math.min(previous?.best ?? Infinity, update.exploitability),
              }));
            }
            finished = update.status !== 'training';
          }
        }
      } finally {
        await reader.cancel();
      }
      if (!finished) throw new Error('The solve ended before returning a result.');
      const root = await sessionRequest('node', id, []);
      if (submitted === revision.current) setTree({ root, id });
    } catch (problem) {
      if (submitted === revision.current) {
        setError(problem instanceof TypeError ? 'Could not reach the solver API.' : problem.message);
      }
    } finally {
      if (submitted === revision.current) {
        revision.current += 1;
        setBusy(false);
        setSession(null);
        setPaused(false);
        setControl(null);
      }
    }
  }

  async function changeSolve(action) {
    if (!session || control) return;
    const submitted = revision.current;
    setControl(action);
    setError('');
    try {
      const result = await sessionRequest(action === 'finish' ? 'stop' : action, session);
      if (action !== 'finish' && submitted === revision.current) {
        setPaused(result.paused);
        setControl(null);
      }
    } catch (problem) {
      if (submitted === revision.current) {
        setError(problem.message);
        setControl(null);
      }
    }
  }

  const status = progress?.status;
  const training = !status || status === 'training';
  const canControl = session && !control;
  const completion = solveCompletion(exploitability, Number(target));
  const displayedBoard = pendingBoard ?? board;
  const cutoff = Math.min(100, Math.max(0, Number(rareActionCutoff))) / 100;

  return (
    <>
      <nav className="tabs" aria-label="Main" inert={menu}>
        {tabs.map((name) => (
          <button type="button" key={name} aria-current={tab === name ? 'page' : undefined}
            onClick={() => setTab(name)}>
            {name}
          </button>
        ))}
      </nav>
      <button type="button" className="menu-button" aria-label={menu ? 'Close sidebar' : 'Open sidebar'}
        aria-expanded={menu} aria-controls="sidebar" onClick={() => setMenu(!menu)}>
        <span className="menu-icon" aria-hidden="true" />
      </button>
      <div className="sidebar-backdrop" hidden={!menu} onClick={() => setMenu(false)} />
      <aside id="sidebar" className="sidebar" aria-label="Settings" hidden={!menu}>
        <h2>Settings</h2>
        <SidebarSetting id="exploitability-target" label="Target exploitability (% pot)" placeholder=""
          value={target} disabled={busy} onChange={(value) => {
            setTarget(value);
            resetResult();
          }} />
        {tree && (
          <SidebarSetting id="rare-action-cutoff" label="Rare action cutoff (%)" max="100"
            value={rareActionCutoff} onChange={setRareActionCutoff}>
            Hide actions below this frequency in the solved tree. Leave blank or enter 0 to show every action.
          </SidebarSetting>
        )}
        <SidebarSetting id="exploitability-check-interval" label="Exploitability check interval (iterations)"
          min={1} step={1} placeholder={defaultExploitabilityCheckInterval} disabled={busy}
          value={exploitabilityCheckInterval} onChange={setExploitabilityCheckInterval} />
      </aside>

      <main className={tab === 'Solver' ? 'solver-layout' : undefined} inert={menu}>
        <section aria-label="Solver" hidden={tab !== 'Solver'}>
          <form onSubmit={solve}>
            <fieldset disabled={busy}>
              <Board key={busy ? 'solving' : 'editing'} board={displayedBoard} onChange={(index, value) => {
                if (cardAlreadyUsed(displayedBoard, index, value)) {
                  setError(`${cardLabel(cardId(value))} is already on the board.`);
                  return;
                }
                changeBoard(displayedBoard.map((card, i) => i === index ? value : card));
              }} onRandom={() => changeBoard(randomBoard())} />
            </fieldset>
            {pendingBoard && (
              <div className="board-confirmation">
                <p role="alert">Changing the board will clear the existing hand</p>
                <div>
                  <button type="button" onClick={() => { setPendingBoard(null); setError(''); }}>Cancel</button>
                  <button type="button" onClick={() => changeBoard(pendingBoard, true)}>Confirm</button>
                </div>
              </div>
            )}
            <div className="solve-controls">
              {!busy && (
                <button type="submit" className="solve" disabled={!!pendingBoard}>{tree ? 'Restart' : 'Solve'}</button>
              )}
              {!busy && tree && progress?.resumable && (
                <button type="button" className="solve" disabled={!!pendingBoard} onClick={() => startSolve(tree.id)}>
                  Resume
                </button>
              )}
              {busy && training && !paused && (
                <button type="button" className="solve" disabled={!canControl} onClick={() => changeSolve('pause')}>
                  Pause
                </button>
              )}
              {busy && training && paused && (
                <>
                  <button type="button" className="solve" disabled={!canControl} onClick={() => changeSolve('resume')}>
                    Resume
                  </button>
                  <button type="button" className="solve" disabled={!canControl} onClick={() => changeSolve('finish')}>
                    Finish
                  </button>
                </>
              )}
            </div>
          </form>
          {error && <p className="error solve-error" role="alert">{error}</p>}
          {((busy && training && control !== 'finish') || (!busy && tree && usage?.activity)) && (
            <SolveProgress completion={completion} paused={paused}
              finished={!busy} usage={usage} />
          )}
          {!busy && tree && <Tree root={tree.root} session={tree.id} board={board} cutoff={cutoff} />}
        </section>

        <section aria-label="Ranges" hidden={tab !== 'Ranges'}>
          <fieldset disabled={busy}>
            <Ranges ranges={ranges} editing={!busy} onChange={(player, range) => {
              setRanges((previous) => ({ ...previous, [player]: range }));
              resetResult();
            }} />
          </fieldset>
        </section>

        <section aria-label="Actions" hidden={tab !== 'Actions'}>
          <fieldset disabled={busy}>
            <Actions bets={bets} raise={raise} onBetChange={(player, index, value) => {
              setBets((previous) => ({
                ...previous,
                [player]: previous[player].map((size, i) => i === index ? value : size),
              }));
              resetResult();
            }} onRaiseChange={(value) => {
              setRaise(value);
              resetResult();
            }} />
          </fieldset>
        </section>
      </main>
      <footer className="app-footer" inert={menu}>
        <img src="/images/turbofire.png" width="112" height="112" alt="TurboFire is a free poker solver" />
      </footer>
    </>
  );
}

createRoot(document.getElementById('root')).render(<App />);
