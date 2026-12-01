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
solver, and can be run without Node.js or the repository. `make clean`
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
