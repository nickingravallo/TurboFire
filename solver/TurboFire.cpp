#include "solver.hpp"
#include "hands.hpp"
#include "usage.hpp"
#include <charconv>
#include <cstdint>
#include <cstdlib>
#include <sstream>
#include <stdexcept>
#include <string>
#include <string_view>

static unsigned configured_threads() {
    const char* setting = std::getenv("TURBOFIRE_THREADS");
    if (!setting)
        return 0;
    const std::string_view value(setting);
    unsigned workers;
    const auto end = value.data() + value.size();
    const auto parsed = std::from_chars(value.data(), end, workers);
    if (parsed.ec != std::errc{} || parsed.ptr != end || workers == 0)
        throw std::invalid_argument("TURBOFIRE_THREADS must be a positive integer");
    return workers;
}

static std::vector<double> sizes_from_arg(const char* arg) {
    std::istringstream input(arg);
    std::vector<double> sizes;
    for (std::string field; std::getline(input, field, ',');) {
        std::size_t consumed;
        double value = std::stod(field, &consumed);
        if (consumed != field.size())
            throw std::invalid_argument("Invalid bet or raise size");
        sizes.push_back(value);
    }
    return sizes;
}

static double threshold_from_arg(const char* arg, const char* error) {
    char* end;
    const double threshold = std::strtod(arg, &end);
    if (end == arg || *end || !std::isfinite(threshold) || threshold < 0)
        throw std::invalid_argument(error);
    return threshold;
}

int main(int argc, char** argv) {
    try {
        bool worker = argc >= 12 && argc <= 15 && std::string(argv[4]) == "--worker";
        bool export_tree = argc == 10 && std::string(argv[4]) == "--tree";
        bool custom = worker || export_tree;
        if (argc > 4 && !custom)
            throw std::invalid_argument("Usage: turbofire [board] [shared|full] [iterations] "
                "[--tree hero.csv villain.csv hero_bets villain_bets raise]");
        std::string board = argc > 1 ? argv[1] : "2s7sJsQs";
        std::string mode = argc > 2 ? argv[2] : "shared";
        if (mode != "shared" && mode != "full")
            throw std::invalid_argument("Expected shared or full");
        if (board.size() != 6 && board.size() != 8 && board.size() != 10)
            throw std::invalid_argument("Expected three to five cards such as 2s7sJsQs");
        int iterations = 1;
        if (argc > 3) {
            std::string arg = argv[3];
            auto parsed = std::from_chars(arg.data(), arg.data() + arg.size(), iterations);
            if (parsed.ec != std::errc{} || parsed.ptr != arg.data() + arg.size() || iterations < 1)
                throw std::invalid_argument("Expected positive iteration count");
        }
        std::array<turbofire::Card,3> flop{};
        std::optional<turbofire::Card> turn;
        std::uint64_t entered_cards = 0;
        GameState state{};
        state.prev_act = NONE;
        state.street = worker ? FLOP : board.size() / 2 - 3;
        state.pot = 40;
        state.p1stack = state.p2stack = 80;
        for (std::size_t i = 0; i < board.size(); i += 2) {
            auto rank = std::string("23456789TJQKA").find(board[i]);
            auto suit = std::string("shdc").find(board[i+1]);
            if (rank == std::string::npos || suit == std::string::npos)
                throw std::invalid_argument("Invalid card");
            turbofire::Card card = 13 * suit + rank;
            const auto bit = Hands::card_bit(card);
            if (entered_cards & bit)
                throw std::invalid_argument("Duplicate board card");
            entered_cards |= bit;
            if (!worker || i < 6)
                state.board |= bit;
            if (i < 6)
                flop[i/2] = card;
            else if (!worker && i == 6)
                turn = card;
        }
        auto scenario = std::filesystem::path(TURBOFIRE_RANGE_DIR) / "hu_bb_vs_sb";
        auto hero = Hands::load_range(custom ? std::filesystem::path(argv[5])
                                                 : scenario / "bb_3bet.csv", state.board);
        auto villain = Hands::load_range(custom ? std::filesystem::path(argv[6])
                                                    : scenario / "sb_call_3bet.csv", state.board);
        double mass = 0;
        for (int i = 0; i < 1326; ++i) {
            if (hero[i] == 0)
                continue;
            for (int j = 0; j < 1326; ++j)
                if (!(Hands::get_mask_for_combo(i) & Hands::get_mask_for_combo(j)))
                    mass += hero[i] * villain[j];
        }
        if (mass == 0) {
            if (!custom)
                throw std::invalid_argument("No compatible hands in the ranges");
            std::cerr << "No compatible hands in the ranges on this board\n";
            return 2;
        }
        BettingConfig betting;
        if (custom) {
            StreetBetting rules;
            rules.bet_pot_fractions = sizes_from_arg(argv[7]);
            rules.p2_bet_pot_fractions = sizes_from_arg(argv[8]);
            rules.raise_to_multipliers = sizes_from_arg(argv[9]);
            betting.fill(rules);
        }
        const double rare_action_cutoff = worker && argc >= 14 && *argv[13]
            ? threshold_from_arg(argv[13], "Expected a rare action cutoff between 0 and 100") / 100 : 0;
        Solver solver(flop, hero, villain, mode == "shared", betting, configured_threads(), rare_action_cutoff);
        std::cout << std::setprecision(10);
        if (worker) {
            double target = std::stod(argv[10]);
            const std::filesystem::path stop = argv[11];
            std::optional<double> sampling_threshold;
            if (argc >= 13 && *argv[12])
                sampling_threshold = threshold_from_arg(argv[12], "Expected a nonnegative sampling threshold");
            std::uint64_t check_interval = 10;
            if (argc == 15) {
                const std::string_view arg(argv[14]);
                const auto end = arg.data() + arg.size();
                const auto parsed = std::from_chars(arg.data(), end, check_interval);
                if (parsed.ec != std::errc{} || parsed.ptr != end || check_interval == 0)
                    throw std::invalid_argument("Expected a positive exploitability check interval");
            }
            {
                SolveUsage usage(solver);
                bool sampling = false;
                for (int i = 1; i <= iterations; ++i) {
                    solver.train(state, std::nullopt, 1, sampling);
                    usage.iteration_completed(i);
                    bool stopped = std::filesystem::exists(stop);
                    if (i != 1 && i % check_interval != 0 && i != iterations && !stopped)
                        continue;
                    const double exploit = 100.0 * solver.exploitability(state, mass) / state.pot;
                    stopped = stopped || std::filesystem::exists(stop);
                    const char* status = stopped ? "stopped" : exploit <= target ? "target"
                        : i == iterations ? "limit" : "training";
                    const bool done = stopped || exploit <= target || i == iterations;
                    usage.progress(i, exploit, status, done);
                    if (done)
                        break;
                    sampling = sampling || (sampling_threshold && exploit <= *sampling_threshold);
                }
            }
            for (std::string line; std::getline(std::cin, line);) {
                try {
                    std::istringstream input(line);
                    std::vector<int> path;
                    for (int value; input >> value;)
                        path.push_back(value);
                    solver.write_view(std::cout, state, path);
                    std::cout << std::endl;
                } catch (const std::invalid_argument&) {
                    std::cout << "{\"error\":\"Branch is unavailable\"}" << std::endl;
                }
            }
            return 0;
        }
        auto values = solver.train(state, turn, iterations);
        double utility = 0;
        for (int i = 0; i < 1326; ++i)
            utility += hero[i] * values[i];
        std::cout << std::setprecision(10);
        if (export_tree) {
            std::cout << "{\"action_nodes\":" << solver.action_nodes << ",\"strategy_bytes\":"
                      << solver.strategy_bytes << ",\"hero_ev\":" << utility / mass << ",\"tree\":";
            solver.write_tree(std::cout, state, turn);
            std::cout << "}\n";
        } else {
            std::cout << "action_nodes=" << solver.action_nodes << " strategy_bytes=" << solver.strategy_bytes
                      << " hero_ev=" << utility / mass << '\n';
        }
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
