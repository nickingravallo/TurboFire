#pragma once

#include <iostream>
#include <iomanip>
#include <unordered_map>
#include <vector>
#include <cstdint>
#include <cmath>
#include <algorithm>
#include <atomic>
#include <memory>

#define FLOP  0
#define TURN  1
#define RIVER 2

#define P1 0
#define P2 1

#define NONE -1
#define FOLD  0
#define PASS  1
#define CALL  1
#define CHECK 1
#define RAISE 2

#define ACTION   0
#define CHANCE   1
#define TERMINAL 2

#include <tuple>

struct GameState {
	std::uint64_t board;
	int active;
	int prev_act;
	int street;
	int pot;
	int p1commit;
	int p2commit;
	int p1stack;
	int p2stack;
	int raises;
	int street_start_commit = 0;
	int last_raise = 0;
};

#include "chance.hpp"
#include <map>

struct StreetBetting {
    std::vector<double> bet_pot_fractions{0.5};
    std::vector<double> raise_to_multipliers{2.5};
    int raise_cap = 2;
    std::optional<std::vector<double>> p2_bet_pot_fractions;
};

using BettingConfig = std::array<StreetBetting, 3>;

struct BettingAction {
    int kind;
    int chips;
};

inline auto betting_root_key(const GameState& s, std::optional<turbofire::Card> turn) {
    return std::make_tuple(s.board, turn, s.active, s.prev_act, s.street, s.pot,
                           s.p1commit, s.p2commit, s.p1stack, s.p2stack, s.raises,
                           s.street_start_commit, s.last_raise);
}

struct Node {
    std::vector<Node> children;
    std::vector<float> data;
    std::int64_t offset = -1;
};

class SolvePool;

struct SolveProgress {
    std::atomic<bool> cancelled{false};
    std::atomic<std::uint64_t> completed{0};
    std::atomic<std::uint64_t> per_iteration{0};
};

class Solver {
public:
    Solver(std::array<turbofire::Card, 3> flop, std::vector<float> hero,
           std::vector<float> villain, bool share, BettingConfig betting = {}, unsigned workers = 0,
           bool range_only = false);
    ~Solver();
    std::vector<BettingAction> get_legal_actions(const GameState& state) const;
    std::vector<float> train(GameState state, std::optional<turbofire::Card> turn, int iterations);
    std::uint32_t restore_checkpoint(GameState state, const void* bytes, std::size_t size);
    double exploitability(GameState state, double mass);
    void write_view(std::ostream& out, GameState state, const std::vector<int>& path, bool include_showdown = false);
    void write_tree(std::ostream& out, GameState state, std::optional<turbofire::Card> turn);
    void write_activity(std::ostream& out, bool finished) const;
    std::shared_ptr<SolveProgress> progress;
    bool (*should_spill)() = nullptr;
    std::string scratch_directory;
    std::uint64_t disk_bytes = 0;
    std::size_t action_nodes = 0;
    std::size_t strategy_bytes = 0;

private:
    using Reach = std::array<std::vector<float>, 2>;
    struct DealGroup {
        turbofire::Card card;
        std::vector<turbofire::ChanceDeal> deals;
    };
    struct BoardHands {
        std::vector<int> combos;
        std::array<std::vector<int>, 2> in_range;
    };
    std::map<std::uint64_t, BoardHands> board_hands;
    const BoardHands& hands_on_board(std::uint64_t board);
    enum class Traversal { Train, BestResponse };
    enum class Pass { Serial, Prepare, Subtree, Merge };
    enum class Phase { Starting, Building, TrainP1, TrainP2, BestResponseP1, BestResponseP2 };
    struct Parallel;
    BettingConfig betting;
    Reach ranges;
    const bool range_only;
    struct SpillFile;
    std::unique_ptr<SpillFile> spill;
    Node root;
    std::optional<decltype(betting_root_key(GameState{}, std::nullopt))> root_layout;
    std::map<int, std::vector<DealGroup>> groups;
    std::map<turbofire::SuitPermutation, std::array<int,1326>> permutations;
    std::array<std::uint64_t,1326> masks;
    std::array<std::array<int,2>,1326> cards;
    std::map<std::uint64_t, std::vector<std::pair<int,int>>> rankings;
    unsigned worker_limit;
    bool tree_warm = false;
    std::size_t iteration = 0;
    float positive_regret_discount = 1;
    std::unique_ptr<Parallel> parallel;
    std::atomic<Phase> phase{Phase::Starting};
    std::shared_ptr<const SolvePool> observed_pool;

    std::size_t count_turn_jobs(GameState state) const;
    void plan_jobs(GameState state, Node& node, std::optional<turbofire::Card> turn);
    std::vector<float> run_pass(GameState state, int traverser, const Reach& reach,
                                 std::optional<turbofire::Card> turn, Traversal traversal);
    std::vector<float> solve(GameState state, Node& node, int traverser,
                             const Reach& reach, std::optional<turbofire::Card> turn,
                             Traversal traversal, Pass pass = Pass::Serial);
    std::vector<float> chance(GameState state, Node& node, int traverser,
                              const Reach& reach, std::optional<turbofire::Card> turn,
                              Traversal traversal, Pass pass);
    void deal_reach(Reach& next, const Reach& reach, std::uint64_t board, double denominator) const;
    std::vector<float> terminal(GameState state, int traverser, const std::vector<float>& opponent, bool warm);
    const std::vector<std::pair<int,int>>& showdown_order(std::uint64_t board);
    const float* strategy_sums(const Node& node, std::size_t regrets, std::size_t count,
                               std::vector<float>& temporary) const;
    std::vector<float> average_strategy(const Node& node, const BoardHands& hands,
                                        int player, std::size_t actions) const;
    bool is_chance(const GameState& state) const;
    int hand_index(int combo) const;
    void write_showdown(std::ostream& out, std::uint64_t board, const Reach& reach);
    void write_node(std::ostream& out, GameState state, const Node& node,
                    std::optional<turbofire::Card> turn);
    static GameState next_state(GameState prev, BettingAction action);
    static std::vector<float> get_strategy(std::size_t legal_actions, std::size_t num_combos,
                                           const std::vector<float>& regret);
};
