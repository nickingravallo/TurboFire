#include "hands.hpp"
#include "solver.hpp"
#include <numeric>
#include <sstream>
#include <stdexcept>

static void check_compact_storage(const std::array<turbofire::Card, 3>& flop, GameState state) {
    state.street = RIVER;
    state.board |= Hands::card_bit(35);
    state.prev_act = RAISE;
    state.p2commit = 20;
    state.p2stack = 0;
    state.pot = 60;

    std::vector<float> hero(1326), villain(1326);
    constexpr int hero_combo = 35 * (103 - 35) / 2;
    hero[hero_combo] = 1;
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
    check(0);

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
    check({20});
    state.street = TURN;
    check({});
    state.prev_act = RAISE;
    state.p2commit = state.last_raise = 10;
    state.raises = 1;
    check({20, 30, 80});
    state.raises = 3;
    check({});

    state.street = RIVER;
    state.prev_act = NONE;
    state.p2commit = state.last_raise = state.raises = 0;
    for (int card : {0, 5, 9, 10, 35})
        state.board |= Hands::card_bit(card);
    check({10, 40, 80});
    solver.train(state, 10, 1);
    std::ostringstream suited_view;
    solver.write_view(suited_view, state, {});
    const auto json = suited_view.str();
    if (json.find("\"2-0\":[") != std::string::npos ||
        json.find("\"2-1\":[1,") == std::string::npos ||
        json.find("\"3-2\":[") != std::string::npos ||
        json.find("\"3-3\":[1,") == std::string::npos)
        throw std::runtime_error("Suited action rows must respect board blockers");
    if (solver.action_nodes != 8)
        throw std::runtime_error("Expected three bet branches after either check opportunity");
    state.p1stack = 5;
    check({5});
    solver.train(state, 10, 1);
    if (solver.action_nodes != 4)
        throw std::runtime_error("Changed effective stack must rebuild the betting tree");
}

static std::vector<double> suited_row(const std::string& view, int hand, int suit) {
    const auto key = "\"" + std::to_string(hand) + "-" + std::to_string(suit) + "\":[";
    auto offset = view.find(key);
    if (offset == std::string::npos) return {};
    offset += key.size();
    std::istringstream values(view.substr(offset, view.find(']', offset) - offset));
    std::vector<double> result;
    for (std::string field; std::getline(values, field, ','); )
        result.push_back(std::stod(field));
    return result;
}

static void check_checkpoint_view() {
    const std::array<turbofire::Card, 3> flop{0, 5, 9};
    GameState state{};
    state.street = RIVER;
    state.prev_act = RAISE;
    state.pot = 80;
    state.p1stack = state.p2commit = state.last_raise = 40;
    for (int card : {0, 5, 9, 23, 27})
        state.board |= Hands::card_bit(card);
    const auto hero = Hands::parse_range_to_combos(Hands::parse_range({{"AKs", 1}}));
    const auto villain = Hands::parse_range_to_combos(Hands::parse_range({{"QQ", 1}}));
    Solver solver(flop, hero, villain, true, {}, 1, true);
    const std::uint32_t iterations = 44;
    const float data[] = {0,0,0,0,0,0,0,0, 4,3,2,1, 0,1,2,3};
    std::string bytes(reinterpret_cast<const char*>(&iterations), sizeof(iterations));
    bytes.append(reinterpret_cast<const char*>(data), sizeof(data));
    try {
        solver.restore_checkpoint(state, bytes.data(), bytes.size() - 1);
        throw std::runtime_error("Accepted a truncated checkpoint");
    } catch (const std::invalid_argument&) {}
    if (solver.restore_checkpoint(state, bytes.data(), bytes.size()) != iterations)
        throw std::runtime_error("Incorrect checkpoint iteration");
    std::ostringstream view;
    solver.write_view(view, state, {});
    for (int suit = 0; suit < 4; ++suit) {
        const auto row = suited_row(view.str(), 1, suit);
        if (row.size() != 3 || row[1] != 1 - suit * 0.25 || row[2] != suit * 0.25)
            throw std::runtime_error("Checkpoint must expose the saved strategy before training");
    }
}

static void check_suited_strategy() {
    const std::array<turbofire::Card, 3> flop{0, 5, 9};
    auto ak = Hands::parse_range_to_combos(Hands::parse_range({{"AKs", 1}}));
    ak.back() = 0.25f;
    const auto queens = Hands::parse_range_to_combos(Hands::parse_range({{"QQ", 1}}));
    GameState state{};
    state.street = RIVER;
    state.prev_act = RAISE;
    state.pot = 80;
    state.last_raise = 40;
    for (int card : {0, 5, 9, 23, 27})
        state.board |= Hands::card_bit(card);
    for (int player : {P1, P2}) {
        state.active = player;
        state.p1stack = state.p2commit = player == P1 ? 40 : 0;
        state.p2stack = state.p1commit = player == P2 ? 40 : 0;
        Solver solver(flop, player == P1 ? ak : queens, player == P2 ? ak : queens, true, {}, 1, true);
        solver.train(state, 23, 20);
        std::ostringstream view;
        solver.write_view(view, state, {});
        for (int suit = 0; suit < 4; ++suit) {
            const auto row = suited_row(view.str(), 1, suit);
            if (row.size() != 3 || row[0] != (suit == 3 ? 0.25 : 1.0) ||
                std::abs(row[1] + row[2] - 1) > 1e-5 || row[suit == 0 ? 1 : 2] < 0.999)
                throw std::runtime_error("AKs must call with the nut flush and fold ace high against a set");
        }
    }
}

static void check_suited_deals() {
    const std::array<turbofire::Card, 3> flop{0, 5, 9};
    GameState state{};
    state.prev_act = NONE;
    state.pot = 40;
    state.p1stack = state.p2stack = 40;
    for (auto card : flop) state.board |= Hands::card_bit(card);
    auto hero = Hands::parse_range_to_combos(Hands::parse_range({{"AKs", 1}}));
    const auto villain = Hands::parse_range_to_combos(Hands::parse_range({{"QQ", 1}}));
    BettingConfig config{};
    config[FLOP].raise_cap = config[TURN].raise_cap = 0;
    config[RIVER].raise_cap = 1;
    for (float clubs : {1.0f, 0.25f}) {
        hero.back() = clubs;
        Solver shared(flop, hero, villain, true, config, 1, true);
        Solver full(flop, hero, villain, false, config, 1, true);
        shared.train(state, std::nullopt, 3);
        full.train(state, std::nullopt, 3);
        for (int ace : {25, 51}) {
            const std::vector<int> path{0, 0, ace, 0, 0, 37};
            std::ostringstream mapped, physical;
            shared.write_view(mapped, state, path);
            full.write_view(physical, state, path);
            for (int suit = 0; suit < 4; ++suit) {
                auto row = suited_row(mapped.str(), 1, suit);
                if (row != suited_row(physical.str(), 1, suit) ||
                    row.empty() != (suit == ace / 13 || suit == 2) ||
                    (!row.empty() && row[0] != (suit == 3 ? clubs : 1.0f)))
                    throw std::runtime_error("Suited strategy must follow physical turn and river suits");
            }
        }
    }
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
    Solver compact(flop, hero, villain, true, config, 4, true);
    compact.progress = std::make_shared<SolveProgress>();
    int trained = 0;

    auto compare = [&](int iterations) {
        const auto expected = serial.train(state, std::nullopt, iterations);
        const auto actual = parallel.train(state, std::nullopt, iterations);
        compact.should_spill = parallel.should_spill;
        compact.scratch_directory = parallel.scratch_directory;
        const auto reduced = compact.train(state, std::nullopt, iterations);
        trained += iterations;
        if (compact.progress->per_iteration == 0 ||
            compact.progress->completed != trained * compact.progress->per_iteration)
            throw std::runtime_error("Incorrect solve progress");
        if (compact.strategy_bytes >= serial.strategy_bytes ||
            compact.exploitability(state, 1) != serial.exploitability(state, 1))
            throw std::runtime_error("Range-only storage or best response mismatch");
        for (int i = 0; i < 1326; ++i)
            if (hero[i] && reduced[i] != expected[i])
                throw std::runtime_error("Range-only training changed an in-range value");
        if (actual != expected || parallel.action_nodes != serial.action_nodes ||
            parallel.strategy_bytes != serial.strategy_bytes)
            throw std::runtime_error("Parallel training differs from serial training");
        if (parallel.exploitability(state, 1) != serial.exploitability(state, 1))
            throw std::runtime_error("Parallel best response differs from serial best response");
        std::ostringstream serial_view, parallel_view;
        serial.write_view(serial_view, state, {0, 0, 12});
        parallel.write_view(parallel_view, state, {0, 0, 12});
        std::ostringstream compact_view;
        compact.write_view(compact_view, state, {0, 0, 12});
        if (serial_view.str() != compact_view.str())
            throw std::runtime_error("Range-only training changed a branch");
        if (serial_view.str() != parallel_view.str())
            throw std::runtime_error("Parallel training produced a different strategy view");
    };
    compare(1);
    compare(2);
    parallel.scratch_directory = std::filesystem::temp_directory_path().string();
    parallel.should_spill = [] { return true; };
    trained = 0;
    state.pot = 60;
    compare(1);
    if (!parallel.disk_bytes || parallel.disk_bytes != parallel.strategy_bytes)
        throw std::runtime_error("Missing disk-backed tree data");
    compare(2);
    parallel.should_spill = [] {
        static int checks = 0;
        return ++checks > 1;
    };
    trained = 0;
    state.pot = 55;
    compare(2);
    if (!parallel.disk_bytes || parallel.disk_bytes >= parallel.strategy_bytes)
        throw std::runtime_error("Expected a mixed RAM and disk tree");
    parallel.should_spill = nullptr;
    trained = 0;
    state.pot = 50;
    compare(2);
}

int main() {
    check_betting_config();
    check_checkpoint_view();
    check_suited_strategy();
    check_suited_deals();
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
