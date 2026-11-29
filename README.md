# TurboFire

A game theory optimal poker solver. cppsolver/ is a handwritten skeleton of the algorithm used for learning. 

## React UI

Build the standalone app from the repository root with Go, a C++17 compiler,
and Node.js 20.19+ or 22.12+.

```sh
make app
./t
```

Run the same commands from the `solver/` directory if you are already there.
Open `http://127.0.0.1:8000` or pass `--port 8080` to change the port.

The standalone executable is `build/turbofire`. It bundles the site and native
solver, and can be run without Node.js, Python, or the repository. `make clean`
removes the build output.

The app starts with the bundled Hero and Villain ranges and opening bet sizes
of 33%, 50%, and 100% of the pot for each player. Edit hand weights in Ranges
or import a `hand,weight` CSV. The shared raise multiplier applies on all
streets. Blank sizing fields add no branch for that size. The browser saves
the board, ranges, bet sizes, raise multiplier, and target locally.

Every UI solve starts on the flop and trains across all legal turns and rivers.
Use Random Board to deal five distinct cards. Full flop trees can use several
gigabytes of memory. Exploitability is half the sum of the players' per-hand
best-response values, expressed as a percentage of the starting pot. The
progress panel shows the solver process's resident memory during the solve.
The solve ends at the target, when you stop it, or after 10,000 iterations.
Stopping keeps the strategy from the last completed iteration.

Choose an action row to advance through the horizontal timeline. The results
use an entered turn or river when available and pick a card at random otherwise.
Each deal's dropdown lists all available cards.
Select an earlier step or a gray alternative to change branches. Switch between
Hero and Villain and select a hand to see its reach weight and action mix.
An active hand's action mix fills the cell, with reach weight shown in the details.

For frontend development, keep `./t` running on port 8000 and run
`npm --prefix web run dev`.

## References

[Discount Regret Minimization - 2019](https://arxiv.org/pdf/1809.04040#:~:text=Counterfactual%20regret%20minimization%20(CFR)%20is,sampling%20in%20the%20game%20tree.)

[OMPEval - Fast C++ Poker Hand Evaluator](https://github.com/zekyll/OMPEval)

## Legacy summary API

Build the C++ solver and start the Python 3 server from the repository root.
The API uses the Python standard library.

```sh
make -C solver worker
python3 api/server.py --port 8000
```

On Windows, place the native solver executable at `build/solver-worker.exe` and
start the server with `py -3 api/server.py`. The solver needs access to its
range CSV files at the location configured during its build.

- `GET /api/health` returns `{"status":"ok"}` when the HTTP server is running.
- `POST /api/solve` accepts JSON and returns the result when the solver finishes.
  Supply a board of three to five distinct cards in deal order. Optional fields
  are `mode` (`shared` by default, or `full`) and `iterations` (defaults to 1).

```sh
curl http://127.0.0.1:8000/api/solve \
  -H 'Content-Type: application/json' \
  -d '{"board":"2s7sJsQs9h","mode":"shared","iterations":1}'
```

The result contains numeric `action_nodes`, `strategy_bytes`, and `hero_ev`
fields. Errors use `{"error":"message"}`. Invalid solve inputs return HTTP 400.
The server runs one solve at a time since flop solves can use several GB of
memory. Overlapping solves return HTTP 429, and a missing executable returns
HTTP 503.

To request a tree with custom inputs, include a `setup` object. The response
adds a `tree` field with betting, card-deal, and terminal nodes.

```json
{
  "board": "2s7sJsQs9h",
  "iterations": 50,
  "setup": {
    "ranges": {"hero": {"AA": 1}, "villain": {"KK": 0.75}},
    "bets": {"hero": [0.33, 0.75], "villain": [0.5]},
    "raise": 2.5
  }
}
```

Range weights are between 0 and 1. Bet sizes are pot fractions. Use an empty bet
list or a null raise multiplier to disable those sizes.
