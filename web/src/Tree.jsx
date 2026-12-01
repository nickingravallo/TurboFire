import React, { useEffect, useId, useRef, useState } from 'react';
import { cardId, cardLabel, extendBranch, handGrid, isCard, playerNames, sessionRequest, streets } from './poker';

const percentage = new Intl.NumberFormat(undefined, {
  style: 'percent', maximumFractionDigits: 1,
});

const colors = {
  Check: ['#7196c2'], Call: ['#7196c2'], Fold: ['#92959b'],
  Bet: ['#c88369', '#ba694e', '#9a4939'], Raise: ['#a36a9b'],
};

function actionLabel(action) {
  return action.chips ? `${action.label} ${action.chips}` : action.label;
}

function isVisibleAction(action, cutoff) {
  return action.frequency === null || action.frequency >= cutoff;
}

function RangeView({ node, player, selected, onSelect, cutoff }) {
  const weights = node.ranges[player];
  const visibleActions = node.actions?.filter((action) => isVisibleAction(action, cutoff));
  const actionColors = node.actions?.map(({ label }, index) => {
    const choices = colors[label];
    const offset = node.actions.slice(0, index).filter((action) => action.label === label).length;
    return choices[offset % choices.length];
  });
  return (
    <>
      <div className="range-grid result-grid" aria-label={`${playerNames[player]} range`}>
        {handGrid.flat().map((hand, i) => {
          const [weight, ...mix] = weights[i];
          return (
            <button type="button" key={hand} aria-pressed={selected === i}
              aria-label={`${hand}, ${percentage.format(weight)} reach weight`}
              onClick={() => onSelect(i)}>
              <span className="cell-fill" style={{ width: weight > 0 ? '100%' : '0' }}>
                {!!mix.length && visibleActions.map(({ choice }) => (
                  <span key={choice} style={{ flexGrow: mix[choice], backgroundColor: actionColors[choice] }} />
                ))}
              </span>
              <span className="cell-label">{hand}</span>
            </button>
          );
        })}
      </div>
      {!!visibleActions?.length && node.player === player && (
        <div className="range-key" aria-label="Action colors">
          {visibleActions.map((action) => (
            <span key={action.choice} className="mix-label" style={{ '--action-color': actionColors[action.choice] }}>
              {actionLabel(action)}
            </span>
          ))}
        </div>
      )}
      {selected !== null && (
        <div className="hand-detail" aria-live="polite">
          <strong>{handGrid.flat()[selected]}</strong>
          <span>Reach {percentage.format(weights[selected][0])}</span>
          {weights[selected].length > 1 && visibleActions.map((action) => (
            <span key={action.choice} className="mix-label" style={{ '--action-color': actionColors[action.choice] }}>
              {actionLabel(action)} {percentage.format(weights[selected][action.choice + 1])}
            </span>
          ))}
        </div>
      )}
    </>
  );
}

export default function Tree({ root, session, board, cutoff }) {
  const [branch, setBranch] = useState(() => [{
    board: board.slice(0, 3).map(cardId), node: root, choices: [],
  }]);
  const [step, setStep] = useState(0);
  const [expandedAction, setExpandedAction] = useState(null);
  const [perspective, setPerspective] = useState(null);
  const [selected, setSelected] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const savedBranches = useRef(new Map());
  const timeline = useRef(null);
  const activeStep = useRef(null);
  const actionRowsId = useId();
  const hiddenStep = branch.findIndex((entry, index) => {
    const action = branch[index - 1]?.node.actions?.find(({ choice }) => choice === entry.choices.at(-1));
    return action && !isVisibleAction(action, cutoff);
  });
  const path = hiddenStep < 0 ? branch : branch.slice(0, hiddenStep);
  const activeIndex = Math.min(step, path.length - 1);
  const current = path[activeIndex];
  const { node } = current;
  const player = perspective ?? node.player ?? 0;

  useEffect(() => {
    const scroller = timeline.current;
    const activeNode = activeStep.current;
    if (!scroller || !activeNode) return;
    const row = activeNode.getBoundingClientRect();
    const viewport = scroller.getBoundingClientRect();
    const inset = 8;
    const visibleTop = viewport.top + inset;
    const visibleBottom = viewport.top + scroller.clientHeight - inset;
    const rowBottom = Math.min(row.bottom, row.top + visibleBottom - visibleTop);
    if (row.top < visibleTop) scroller.scrollTop += row.top - visibleTop;
    else if (rowBottom > visibleBottom) scroller.scrollTop += rowBottom - visibleBottom;
  }, [activeIndex, branch, expandedAction, hiddenStep]);

  function visit(index) {
    setStep(index);
    setSelected(null);
    setError('');
  }

  function replaceBranch(index, nextBranch) {
    const previous = branch[index + 1];
    if (previous) savedBranches.current.set(previous.choices.join(','), branch);
    setBranch(nextBranch);
    setExpandedAction(null);
    visit(nextBranch.length - 1);
  }

  function undoAction(index) {
    replaceBranch(index, path.slice(0, index + 1));
  }

  async function advance(index, choice) {
    const key = [...path[index].choices, choice].join(',');
    const saved = savedBranches.current.get(key);
    if (saved) {
      savedBranches.current.delete(key);
      replaceBranch(index, saved);
      return;
    }
    setLoading(true);
    try {
      const preferredRunout = board.slice(3).map((card) => isCard(card) ? cardId(card) : null);
      const nextBranch = await extendBranch(path.slice(0, index + 1), choice,
        (choices) => sessionRequest('node', session, choices), preferredRunout);
      replaceBranch(index, nextBranch);
    } catch (problem) {
      setError(problem.message);
    } finally {
      setLoading(false);
    }
  }

  function actionRow(entry, index) {
    const previousChoice = path[index + 1]?.choices.at(-1);
    const chosen = entry.node.actions.find((action) => action.choice === previousChoice);
    const expanded = !chosen || expandedAction === entry;
    const optionsId = `${actionRowsId}-${index}`;
    return (
      <>
        <button type="button" className="action-bar" disabled={loading}
          aria-current={index === activeIndex ? 'step' : undefined}
          aria-expanded={expanded} aria-controls={optionsId}
          onClick={() => {
            if (chosen && expanded) undoAction(index);
            else {
              setExpandedAction(chosen ? entry : null);
              visit(index);
            }
          }}>
          <span>{nodeLabel(entry)}</span>
          <span className="action-bar-end">
            {chosen && <span>{actionLabel(chosen)}</span>}
            <span className="action-chevron" aria-hidden="true" />
          </span>
        </button>
        <div id={optionsId} className="action-rows" hidden={!expanded}>
          {expanded && entry.node.actions.filter((action) => isVisibleAction(action, cutoff)).map((action) => (
            <button type="button" key={action.choice} disabled={loading}
              className={previousChoice === action.choice ? 'chosen' : 'alternative'}
              aria-pressed={previousChoice === action.choice}
              onClick={() => previousChoice === action.choice ? undoAction(index) : advance(index, action.choice)}>
              <span>{actionLabel(action)}</span>
              {action.frequency !== null && <span>{percentage.format(action.frequency)}</span>}
            </button>
          ))}
        </div>
      </>
    );
  }

  function dealOptions(entry, index) {
    const previousChoice = path[index + 1]?.choices.at(-1);
    const cards = [...entry.node.cards].sort((a, b) => a - b);
    if (cards.length === 1) {
      return <div className="fixed-deal chosen">{cardLabel(cards[0])}</div>;
    }
    return (
      <select className="deal-select chosen" aria-label={nodeLabel(entry)} disabled={loading}
        value={previousChoice ?? ''} onChange={(event) => advance(index, Number(event.target.value))}>
        {previousChoice === undefined && <option value="" disabled>Choose card</option>}
        {cards.map((card) => <option key={card} value={card}>{cardLabel(card)}</option>)}
      </select>
    );
  }

  function nodeLabel(entry) {
    const { node, board } = entry;
    if (node.kind === 'action') return `${playerNames[node.player]} to act`;
    if (node.kind === 'deal') return `Deal ${streets[board.length - 2].toLowerCase()}`;
    if (node.kind === 'fold') return `${playerNames[node.winner]} wins`;
    return 'Showdown';
  }

  return (
    <section className="tree" aria-label="Solve result">
      <nav ref={timeline} className="timeline" aria-label="Action timeline" aria-busy={loading} tabIndex={0}>
        {streets.map((street, streetIndex) => {
          const entries = path.map((entry, index) => ({ entry, index }))
            .filter(({ entry }) => entry.board.length === streetIndex + 3);
          if (!entries.length) return null;
          return (
            <section className="timeline-street" key={street} aria-label={street}>
              <h2>{street} <span>{entries[0].entry.board.map(cardLabel).join(' ')}</span></h2>
              <div className="street-nodes">
                {entries.map(({ entry, index }) => (
                  <div className="timeline-node" key={index} ref={index === activeIndex ? activeStep : undefined}>
                    {entry.node.kind === 'action' ? actionRow(entry, index) : (
                      <>
                        <button type="button" aria-current={index === activeIndex ? 'step' : undefined}
                          disabled={loading} onClick={() => visit(index)}>
                          {nodeLabel(entry)}
                        </button>
                        {entry.node.kind === 'deal' && dealOptions(entry, index)}
                      </>
                    )}
                  </div>
                ))}
              </div>
            </section>
          );
        })}
      </nav>
      <div className="node-range">
        {error && <p className="error" role="alert">{error}</p>}
        <div className="node-summary" aria-live="polite">
          <h2>{nodeLabel(current)}</h2>
          <p className="node-board">{current.board.map(cardLabel).join(' ')}</p>
          <p className="pot">Pot {node.pot}</p>
        </div>
        <div className="perspective" aria-label="Range perspective">
          {playerNames.map((name, index) => (
            <button type="button" key={name} aria-pressed={index === player}
              onClick={() => { setPerspective(index); setSelected(null); }}>
              {name}
            </button>
          ))}
        </div>
        <RangeView node={node} player={player} cutoff={cutoff}
          selected={selected?.entry === current ? selected.hand : null}
          onSelect={(hand) => setSelected({ entry: current, hand })} />
      </div>
    </section>
  );
}
