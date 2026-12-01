import React, { useEffect, useRef, useState } from 'react';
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
          <div className="street" key={streets[street]}>
            <span>{streets[street]}</span>
            <div className="cards">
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

const solvePhases = {
  starting: 'Starting solver',
  building: 'Building tree',
  trainP1: 'Training hero',
  trainP2: 'Training villain',
  responseP1: 'Checking hero exploitability',
  responseP2: 'Checking villain exploitability',
  finished: 'Solve finished',
};

function SolverUsage({ usage }) {
  const [expanded, setExpanded] = useState(false);
  const activity = usage?.activity;
  const pool = activity?.pool;
  const active = pool?.workers.filter((worker) => worker.job > 0).length;
  const finished = activity?.phase === 'finished';
  const poolStarting = activity?.workerLimit > 1 && ['starting', 'building'].includes(activity.phase);
  const workers = pool?.workers ?? [{ job: 0 }];

  return (
    <details className="solver-usage" onToggle={(event) => setExpanded(event.currentTarget.open)}>
      <summary>
        <span title="Solver CPU usage averaged over the solve. 100% is one core.">
          CPU {usage?.cpuPercent == null ? '–' : `${usage.cpuPercent.toFixed(0)}%`}
        </span>
        <span>RAM {usage?.ramBytes == null ? '–' : `${(usage.ramBytes / 1048576).toFixed(0)} MiB`}</span>
        <span className="usage-chevron" aria-hidden="true" />
      </summary>
      {expanded && (activity ? (
        <div className="usage-details">
          <div className="usage-phase">
            <strong>{solvePhases[activity.phase] ?? activity.phase}</strong>
            <span>{pool
              ? `Pool ${pool.state} · ${active}/${workers.length} working`
              : poolStarting ? `Pool starting · up to ${activity.workerLimit} workers` : 'Serial worker'}</span>
          </div>
          {pool && <p className="usage-count">{pool.completed}/{pool.jobs} subtree jobs completed</p>}
          <table aria-label="Solver threads">
            <thead>
              <tr><th scope="col">Thread</th><th scope="col">Status</th>{pool && <th scope="col">Jobs done</th>}</tr>
            </thead>
            <tbody>
              {workers.map((worker, i) => {
                const thread = i === 0 ? 'Main worker' : `Pool worker ${i}`;
                const status = worker.job > 0 ? `Subtree ${worker.job}`
                  : finished || i > 0 ? 'Idle' : pool ? 'Coordinating' : 'Running';
                return (
                  <tr key={thread}>
                    <th scope="row">{thread}</th><td>{status}</td>{pool && <td>{worker.completed}</td>}
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      ) : <p>Waiting for the first worker sample…</p>)}
    </details>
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
  const [initial, setInitial] = useState(null);
  const [running, setRunning] = useState(false);
  const [error, setError] = useState('');
  const revision = useRef(0);
  const busy = running || control === 'restart';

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
    setProgress(null);
    setExploitability(null);
    setUsage(null);
    setInitial(null);
    setError('');
  }

  function solve(event) {
    event.preventDefault();
    if (!busy) startSolve();
  }

  async function startSolve() {
    resetResult();
    const submitted = revision.current;
    setSession(null);
    setPaused(false);
    setControl(null);
    try {
      const request = getSolveRequest(board, ranges, bets, raise, target, exploitabilityCheckInterval);
      setRunning(true);
      const response = await fetch('/api/train', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(request),
      });
      if (!response.ok) {
        const result = await response.json().catch(() => null);
        throw new Error(result?.error || 'Solver unavailable.');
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
            setProgress({ iteration: update.iteration, status: update.status });
            if (typeof update.exploitability === 'number') {
              setExploitability(update.exploitability);
              setInitial((first) => first ?? update.exploitability);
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
        setRunning(false);
        setSession(null);
        setPaused(false);
        setControl((previous) => previous === 'restart' ? previous : null);
      }
    }
  }

  async function changeSolve(action) {
    if (!session || control) return;
    const submitted = revision.current;
    setControl(action);
    setError('');
    try {
      const result = await sessionRequest(action === 'restart' ? 'cancel' : action, session);
      if (action === 'restart') {
        startSolve();
      } else if (action !== 'stop' && submitted === revision.current) {
        setPaused(result.paused);
        setControl(null);
      }
    } catch (problem) {
      if (action === 'restart' || submitted === revision.current) {
        setError(problem.message);
        setControl(null);
      }
    }
  }

  const status = progress?.status;
  const phase = usage?.activity?.phase;
  const building = !phase || phase === 'starting' || phase === 'building';
  const training = !status || status === 'training';
  const isPaused = paused && training;
  const showPausedControls = busy && (isPaused || control === 'restart');
  const canControl = session && !control && training;
  const progressLabel = progress ? `Iteration ${progress.iteration}`
    : isPaused ? 'Paused' : building ? 'Building Tree…' : 'Solving…';
  const remaining = Math.max(0, exploitability - Number(target));
  const gap = Math.max(0, initial - Number(target));
  const towardTarget = gap > 0 ? Math.max(0, 1 - remaining / gap) : Number(remaining === 0);
  const completion = exploitability === null ? 0 : Math.floor(towardTarget * 100);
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
              <Board board={board} onChange={(index, value) => {
                if (cardAlreadyUsed(board, index, value)) {
                  setError(`${cardLabel(cardId(value))} is already on the board.`);
                  return;
                }
                setBoard((previous) => previous.map((card, i) => i === index ? value : card));
                resetResult();
              }} onRandom={() => {
                setBoard(randomBoard());
                resetResult();
              }} />
            </fieldset>
            <div className="solve-controls">
              {!busy && <button type="submit" className="solve">Solve</button>}
              {busy && !showPausedControls && (
                <button type="button" className="solve" disabled={!canControl} onClick={() => changeSolve('pause')}>
                  Pause
                </button>
              )}
              {showPausedControls && (
                <>
                  <button type="button" className="solve" disabled={!canControl} onClick={() => changeSolve('restart')}>
                    Restart
                  </button>
                  <button type="button" className="solve" disabled={!canControl} onClick={() => changeSolve('resume')}>
                    Resume
                  </button>
                </>
              )}
            </div>
          </form>
          {error && <p className="error solve-error" role="alert">{error}</p>}
          {(busy || progress) && (
            <div className="solve-progress">
              <div className="progress-meter">
                <progress aria-label="Progress toward exploitability target" value={completion} max={100} />
                <span aria-hidden="true">{completion}% complete</span>
              </div>
              <p role="status">
                {progressLabel}
                {exploitability !== null && ` · ${exploitability.toPrecision(4)}% / ${target}% pot`}
                {isPaused && progress && ' · Paused'}
                {status === 'target' && ' · Target reached'}
                {status === 'stopped' && ' · Stopped'}
                {status === 'limit' && ' · Iteration limit reached'}
              </p>
              <SolverUsage usage={usage} />
              {busy && !showPausedControls && (
                <button type="button" disabled={!canControl} onClick={() => changeSolve('stop')}>
                  {control === 'stop' ? 'Stopping…' : 'Stop and view tree'}
                </button>
              )}
            </div>
          )}
          {tree && <Tree root={tree.root} session={tree.id} board={board} cutoff={cutoff} />}
        </section>

        <section aria-label="Ranges" hidden={tab !== 'Ranges'}>
          <fieldset disabled={busy}>
            <Ranges ranges={ranges} onChange={(player, range) => {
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
