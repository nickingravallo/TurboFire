#include "hands.hpp"
#include "solver.hpp"
#include <numeric>
#include <sstream>
#include <stdexcept>

// Facing an all-in on the river leaves exactly two actions at a single node.
static void check_compact_storage(const std::array<turbofire::Card, 3>& flop, GameState state) {
    state.street = RIVER;
    state.board |= Hands::card_bit(35);
    state.prev_act = RAISE;
    state.p2commit = 20;
    state.p2stack = 0;
    state.pot = 60;

    std::vector<float> hero(1326), villain(1326);
    constexpr int hero_combo = 35 * (103 - 35) / 2; // Cards 35 and 36.
    hero[hero_combo] = 1; // Blocked by the river.
    villain.back() = 1;
    Solver solver(flop, hero, villain, true);
    auto check = [&](int in_range) {
        const auto values = solver.train(state, 10, 3);
        constexpr int legal_hands = 47 * 46 / 2;
        const auto bytes = 2 * (legal_hands + in_range) * sizeof(float);
        if (solver.action_nodes != 1 || solver.strategy_bytes != bytes)
            throw std::runtime_error("Incorrect compact river allocation");
        if (values.size() != 1326 || values[0] != 0 ||
            std::none_of(values.begin(), values.end(), [](float v) { return v != 0; }))
            throw std::runtime_error("Expected values for board-compatible hands outside the range");
    };
    check(0);
    check(0); // Continuing the solve must reuse its allocations.

    // Unblock hero's combo and reuse the solver with a different starting board.
    state.board ^= Hands::card_bit(35) | Hands::card_bit(15);
    check(1);
}

static void check_scenario_ranges() {
    const auto scenario = std::filesystem::path(TURBOFIRE_RANGE_DIR) / "hu_bb_vs_sb";
    const auto bet = Hands::load_range(scenario / "bb_3bet.csv");
    const auto call = Hands::load_range(scenario / "sb_call_3bet.csv");
    for (const auto* range : {&bet, &call}) {
        if (std::abs(std::accumulate(range->begin(), range->end(), 0.0) - 265.2) > 1e-5)
            throw std::runtime_error("Expected a 20% starting range");
    }
    const auto four_bet = Hands::parse_range_to_combos(Hands::parse_range({
        {"QQ+", 1}, {"AKs", 1}, {"AKo", 1}, {"A5s", 1}, {"A4s", 1}
    }));
    const auto dead = Hands::card_bit(12);
    const auto blocked = Hands::load_range(scenario / "sb_call_3bet.csv", dead);
    for (int i = 0; i < 1326; ++i) {
        if (four_bet[i] && call[i])
            throw std::runtime_error("Four-bet hand in call range");
        if (blocked[i] != ((Hands::get_mask_for_combo(i) & dead) ? 0 : call[i]))
            throw std::runtime_error("Loaded range has incorrect blocker weights");
    }
}

static void check_betting_config() {
    BettingConfig config{};
    config[TURN] = {{}, {1.1, 2, 3, 10}, 3};
    config[RIVER] = {{1, 0.25, 0.26, 8}, {}, 1};
    const std::array<turbofire::Card, 3> flop{0, 5, 9};
    std::vector<float> range(1326, 1);
    Solver solver(flop, range, range, true, config);
    GameState state{};
    state.prev_act = NONE;
    state.pot = 40;
    state.p1stack = state.p2stack = 80;
    auto check = [&](std::vector<int> expected) {
        std::vector<int> amounts;
        for (auto action : solver.get_legal_actions(state))
            if (action.kind == RAISE)
                amounts.push_back(action.chips);
        if (amounts != expected)
            throw std::runtime_error("Incorrect configured bet or raise amounts");
    };
    check({20}); // Default flop.
    state.street = TURN;
    check({});
    state.prev_act = RAISE;
    state.p2commit = state.last_raise = 10;
    state.raises = 1;
    check({20, 30, 80}); // Minimum raise and effective-stack limits.
    state.raises = 3;
    check({});

    state.street = RIVER;
    state.prev_act = NONE;
    state.p2commit = state.last_raise = state.raises = 0;
    for (int card : {0, 5, 9, 10, 35})
        state.board |= Hands::card_bit(card);
    check({10, 40, 80});
    solver.train(state, 10, 1);
    if (solver.action_nodes != 8)
        throw std::runtime_error("Expected three bet branches after either check opportunity");
    state.p1stack = 5;
    check({5});
    solver.train(state, 10, 1);
    if (solver.action_nodes != 4)
        throw std::runtime_error("Changed effective stack must rebuild the betting tree");
}

static void check_discounted_cfr() {
    using turbofire::Card;
    const std::array<Card, 3> flop{0, 18, 35};
    const Card turn = 47;
    GameState state{};
    state.prev_act = NONE;
    state.street = RIVER;
    state.pot = 40;
    state.p1stack = state.p2stack = 80;
    for (Card card : {flop[0], flop[1], flop[2], turn, Card{40}})
        state.board |= Hands::card_bit(card);
    BettingConfig config{};
    config[RIVER] = {{0.5, 1.0}, {}, 1, std::vector<double>{}};
    const auto hero = Hands::parse_range_to_combos(Hands::parse_range({{"AA", 1}}));
    const auto villain = Hands::parse_range_to_combos(Hands::parse_range({{"KK", 1}}));
    Solver solver(flop, hero, villain, true, config, 1);

    solver.train(state, turn, 2);
    solver.exploitability(state, 36);
    solver.train(state, turn, 1);

    // Hero plays uniformly, then bets pot, then splits 2:1 between half-pot and pot.
    // The discount halves the first positive regret, and the three strategies weigh 1, 4, and 9.
    std::ostringstream view;
    solver.write_view(view, state, {});
    const auto json = view.str();
    const std::string field = "\"frequency\":";
    std::size_t offset = 0;
    for (double expected : {1.0 / 42, 19.0 / 42, 22.0 / 42}) {
        offset = json.find(field, offset);
        if (offset == std::string::npos)
            throw std::runtime_error("Missing action frequency in DCFR strategy");
        offset += field.size();
        if (std::abs(std::stod(json.substr(offset)) - expected) > 1e-6)
            throw std::runtime_error("DCFR regrets or average strategy have incorrect iteration weights");
    }
}

static void check_parallel_traversal(const std::array<turbofire::Card, 3>& flop, GameState state,
                                     const std::vector<float>& hero, const std::vector<float>& villain) {
    BettingConfig config{};
    config[FLOP].raise_cap = 1;
    config[TURN].raise_cap = config[RIVER].raise_cap = 0;
    state.p1stack = state.p2stack = 80;
    Solver serial(flop, hero, villain, true, config, 1);
    Solver parallel(flop, hero, villain, true, config, 4);

    auto compare = [&](int iterations, bool sample = false) {
        const auto expected = serial.train(state, std::nullopt, iterations, sample);
        const auto actual = parallel.train(state, std::nullopt, iterations, sample);
        if (actual != expected || parallel.action_nodes != serial.action_nodes ||
            parallel.strategy_bytes != serial.strategy_bytes)
            throw std::runtime_error("Parallel training differs from serial training");
        if (parallel.exploitability(state, 1) != serial.exploitability(state, 1))
            throw std::runtime_error("Parallel best response differs from serial best response");
        std::ostringstream serial_view, parallel_view;
        serial.write_view(serial_view, state, {0, 0, 12});
        parallel.write_view(parallel_view, state, {0, 0, 12});
        if (serial_view.str() != parallel_view.str())
            throw std::runtime_error("Parallel training produced a different strategy view");
        return actual;
    };
    compare(1);
    compare(2);
    state.pot = 60;
    compare(2); // A tree rebuild must also rebuild the saved job frontier.
    Solver exact(flop, hero, villain, true, config, 1);
    exact.train(state, std::nullopt, 2);
    if (compare(1, true) != exact.train(state, std::nullopt, 1))
        throw std::runtime_error("Sampling must seed its reference values with a full pass");
    if (compare(3, true) == exact.train(state, std::nullopt, 3))
        throw std::runtime_error("Sampling did not change the training traversal");
    state.pot = 40;
    compare(3, true); // Starting over must seed fresh references after warming the tree.

    Solver rare_serial(flop, hero, villain, true, config, 1, 0.4);
    Solver rare_parallel(flop, hero, villain, true, config, 4, 0.4);
    if (rare_serial.train(state, std::nullopt, 3) != rare_parallel.train(state, std::nullopt, 3))
        throw std::runtime_error("Rare-action pruning differs between serial and parallel training");
    Solver full_training(flop, hero, villain, true, config, 4);
    full_training.train(state, std::nullopt, 3);
    const auto training_jobs = [](const Solver& solver) {
        std::ostringstream out;
        solver.write_activity(out, false);
        const auto activity = out.str();
        const std::string field = "\"jobs\":";
        const auto offset = activity.find(field);
        if (offset == std::string::npos)
            throw std::runtime_error("Expected worker activity to include the job count");
        return std::stoull(activity.substr(offset + field.size()));
    };
    if (training_jobs(rare_parallel) >= training_jobs(full_training))
        throw std::runtime_error("Rare branches still scheduled training jobs");
    if (rare_serial.train(state, std::nullopt, 2) == full_training.train(state, std::nullopt, 2))
        throw std::runtime_error("Rare-action cutoff did not change training");
    rare_parallel.train(state, std::nullopt, 2);
    if (rare_serial.train(state, std::nullopt, 4, true) != rare_parallel.train(state, std::nullopt, 4, true) ||
        rare_serial.exploitability(state, 1) != rare_parallel.exploitability(state, 1))
        throw std::runtime_error("Combined sampling differs between serial and parallel traversal");
}

int main() {
    check_betting_config();
    check_discounted_cfr();
    check_scenario_ranges();
    const std::array<turbofire::Card, 3> flop{0, 5, 9};
    GameState state{};
    for (auto card : flop)
        state.board |= Hands::card_bit(card);
    state.prev_act = NONE;
    state.pot = 40;
    auto hero = Hands::parse_range_to_combos(Hands::parse_range(Hands::hero));
    auto villain = Hands::parse_range_to_combos(Hands::parse_range(Hands::villain));

    auto compare = [&](std::optional<turbofire::Card> turn, int iterations) {
        Solver full(flop, hero, villain, false);
        Solver shared(flop, hero, villain, true);
        auto expected = full.train(state, turn, iterations);
        auto actual = shared.train(state, turn, iterations);
        for (int i = 0; i < 1326; ++i) {
            if (!(std::abs(expected[i] - actual[i]) < 0.001f))
                throw std::runtime_error("Root counterfactual values differ at combo " + std::to_string(i));
            if ((Hands::get_mask_for_combo(i) & state.board) && actual[i] != 0)
                throw std::runtime_error("Board-blocked combo has nonzero value");
        }
        if (turn && shared.action_nodes >= full.action_nodes)
            throw std::runtime_error("Expected shared river subtrees");
    };

    compare(std::nullopt, 1);
    check_parallel_traversal(flop, state, hero, villain);
    state.p1stack = state.p2stack = 80;
    state.street = TURN;
    state.board |= Hands::card_bit(10);
    compare(10, 3);
    villain[67] = 0.25f;
    compare(10, 3);
    check_compact_storage(flop, state);
}
