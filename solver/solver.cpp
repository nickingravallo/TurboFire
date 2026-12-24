#include "solver.hpp"
#include "hands.hpp"
#include "evaluator.hpp"
#include "parallel.hpp"
#include <numeric>
#include <cstring>
#include <unistd.h>
#include <cerrno>
#include <sys/statvfs.h>
#include <stdexcept>
#include <utility>

using turbofire::Card;

namespace {

struct CardMass {
    double total = 0;
    std::array<double, 52> held{};

    void add(const std::array<int, 2>& hand, double weight) {
        total += weight;
        for (int card : hand)
            held[card] += weight;
    }

    double compatible(const std::array<int, 2>& hand) const {
        return total - held[hand[0]] - held[hand[1]];
    }
};

}

struct Solver::Parallel {
    struct Job {
        GameState state;
        Node* node;
        Card turn;
        std::size_t visits;
        Reach reach{};
        std::vector<float> values{};
        bool reachable = false;
    };
    std::unordered_map<const Node*, std::size_t> offsets;
    std::vector<Job> jobs;
    std::vector<std::size_t> order;
    std::vector<std::size_t> selected;
    std::shared_ptr<SolvePool> pool;
};

Solver::Solver(std::array<Card,3> flop, std::vector<float> hero, std::vector<float> villain, bool share,
               BettingConfig config, unsigned workers, bool compact)
    : betting(std::move(config)), ranges{std::move(hero), std::move(villain)},
      range_only(compact), worker_limit(workers ? workers : available_solver_cores()) {
    for (const auto& street : betting) {
        if (street.raise_cap < 0)
            throw std::invalid_argument("Raise cap must be nonnegative");
        auto validate_bets = [](const std::vector<double>& sizes) {
            for (double size : sizes)
                if (!std::isfinite(size) || size <= 0)
                    throw std::invalid_argument("Bet fractions must be finite and positive");
        };
        validate_bets(street.bet_pot_fractions);
        if (street.p2_bet_pot_fractions)
            validate_bets(*street.p2_bet_pot_fractions);
        for (double size : street.raise_to_multipliers)
            if (!std::isfinite(size) || size <= 1)
                throw std::invalid_argument("Raise-to multipliers must be finite and greater than one");
    }
    turbofire::ChanceIsomorphism iso(flop, ranges[0], ranges[1]);
    for (int i = 0, a = 0; a < 52; ++a) {
        for (int b = a + 1; b < 52; ++b, ++i) {
            cards[i] = {a,b};
            masks[i] = Hands::card_bit(a) | Hands::card_bit(b);
        }
    }
    const turbofire::SuitPermutation identity{0,1,2,3};
    for (int turn = -1; turn < 52; ++turn) {
        if (std::find(flop.begin(), flop.end(), turn) != flop.end())
            continue;
        std::map<Card, std::vector<turbofire::ChanceDeal>> grouped;
        for (const auto& deal : iso.deals(turn < 0 ? std::nullopt : std::optional<Card>(turn))) {
            auto perm = share ? deal.to_representative : identity;
            auto representative = share ? deal.representative : deal.card;
            grouped[representative].push_back({deal.card, representative, perm});
            if (permutations.count(perm))
                continue;
            auto& mapping = permutations[perm];
            for (int i = 0; i < 1326; ++i) {
                int a = turbofire::permute_card(cards[i][0], perm);
                int b = turbofire::permute_card(cards[i][1], perm);
                if (a > b)
                    std::swap(a,b);
                mapping[i] = a * (103 - a) / 2 + b - a - 1;
            }
        }
        for (auto& [card, deals] : grouped)
            groups[turn].push_back({card, std::move(deals)});
    }
}

struct Solver::SpillFile {
    int fd;
    std::uint64_t checked_until = 0;

    explicit SpillFile(std::string directory) {
        auto path = directory + "/turbofire-XXXXXX";
        fd = mkstemp(path.data());
        if (fd < 0) throw std::runtime_error("Cannot create temporary tree storage.");
        if (unlink(path.c_str()) != 0) {
            close(fd);
            throw std::runtime_error("Cannot unlink temporary tree storage.");
        }
    }

    ~SpillFile() { close(fd); }

    void reserve(std::uint64_t end) {
        if (end <= checked_until) return;
        struct statvfs info{};
        if (fstatvfs(fd, &info) || std::uint64_t(info.f_bavail) * info.f_frsize < 256ULL * 1024 * 1024)
            throw std::runtime_error("Not enough disk space for this tree.");
        checked_until = end + 16 * 1024 * 1024;
    }

    void transfer(bool write, std::int64_t offset, std::vector<float>& data) const {
        auto bytes = data.size() * sizeof(float);
        auto ptr = reinterpret_cast<char*>(data.data());
        while (bytes) {
            auto count = write ? pwrite(fd, ptr, bytes, offset) : pread(fd, ptr, bytes, offset);
            if (count < 0 && errno == EINTR) continue;
            if (count <= 0) throw std::runtime_error("Temporary tree storage unavailable.");
            bytes -= count;
            ptr += count;
            offset += count;
        }
    }
};

Solver::~Solver() = default;

const Solver::BoardHands& Solver::hands_on_board(std::uint64_t board) {
    auto [entry, inserted] = board_hands.try_emplace(board);
    auto& hands = entry->second;
    if (inserted) {
        for (int combo = 0; combo < 1326; ++combo) {
            if ((masks[combo] & board) || (range_only && !ranges[0][combo] && !ranges[1][combo]))
                continue;
            int slot = static_cast<int>(hands.combos.size());
            hands.combos.push_back(combo);
            for (int player : {P1, P2}) {
                if (ranges[player][combo] > 0)
                    hands.in_range[player].push_back(slot);
            }
        }
    }
    return hands;
}

std::vector<float> Solver::train(GameState state, std::optional<Card> turn, int iterations) {
    const auto layout = betting_root_key(state, turn);
    if (root_layout != layout) {
        std::atomic_store(&observed_pool, std::shared_ptr<const SolvePool>{});
        parallel.reset();
        tree_warm = false;
        root = Node{};
        spill.reset();
        disk_bytes = 0;
        action_nodes = 0;
        strategy_bytes = 0;
        root_layout = layout;
        iteration = 0;
    }
    auto reach = ranges;
    for (auto& player : reach)
        for (int i = 0; i < 1326; ++i)
            if (masks[i] & state.board)
                player[i] = 0;
    std::vector<float> values;
    for (int i = 0; i < iterations; ++i) {
        const auto previous = static_cast<double>(iteration++);
        const double power = previous * std::sqrt(previous);
        positive_regret_discount = previous == 0 ? 1.0f : power / (power + 1.0);
        values = run_pass(state, P1, reach, turn, Traversal::Train);
        run_pass(state, P2, reach, turn, Traversal::Train);
    }
    return values;
}

std::uint32_t Solver::restore_checkpoint(GameState state, const void* bytes, std::size_t size) {
    std::uint32_t completed;
    if (!bytes || size < sizeof(completed) || root_layout)
        throw std::invalid_argument("Invalid starter solve");
    std::memcpy(&completed, bytes, sizeof(completed));
    if (!completed || completed >= 10000)
        throw std::invalid_argument("Invalid starter iteration");
    const auto begin = static_cast<const char*>(bytes);
    auto cursor = begin + sizeof(completed);
    const auto end = begin + size;
    Node restored;
    std::size_t nodes = 0;
    auto restore = [&](auto& visit, Node& node, GameState current, std::optional<Card> turn) -> void {
        if (progress && progress->cancelled.load(std::memory_order_relaxed))
            throw std::runtime_error("Solve cancelled.");
        if (is_chance(current)) {
            const auto& deals = groups.at(turn ? static_cast<int>(*turn) : -1);
            node.children.resize(deals.size());
            for (std::size_t i = 0; i < deals.size(); ++i) {
                auto next = current;
                next.board |= Hands::card_bit(deals[i].card);
                visit(visit, node.children[i], next, turn.value_or(deals[i].card));
            }
            return;
        }
        const auto actions = get_legal_actions(current);
        if (actions.empty()) return;
        const auto& hands = hands_on_board(current.board);
        const auto slots = hands.in_range[current.active].size();
        const auto count = actions.size() * (slots + (range_only ? slots : hands.combos.size()));
        const auto length = count * sizeof(float);
        if (length > static_cast<std::size_t>(end - cursor))
            throw std::invalid_argument("Truncated starter solve");
        node.data.resize(count);
        if (length) std::memcpy(node.data.data(), cursor, length);
        cursor += length;
        ++nodes;
        node.children.resize(actions.size());
        for (std::size_t i = 0; i < actions.size(); ++i)
            visit(visit, node.children[i], next_state(current, actions[i]), turn);
    };
    restore(restore, restored, state, std::nullopt);
    if (cursor != end)
        throw std::invalid_argument("Incompatible starter solve");
    root = std::move(restored);
    root_layout = betting_root_key(state, std::nullopt);
    action_nodes = nodes;
    strategy_bytes = size - sizeof(completed);
    iteration = completed;
    if (progress) {
        progress->per_iteration = 2 * count_turn_jobs(state);
        progress->completed = completed * progress->per_iteration.load();
    }
    return completed;
}

static std::size_t subtree_visits(const Node& node) {
    std::size_t visits = 1;
    for (const auto& child : node.children)
        visits += subtree_visits(child);
    return visits;
}

std::size_t Solver::count_turn_jobs(GameState state) const {
    if (is_chance(state)) return groups.at(-1).size();
    std::size_t jobs = 0;
    for (const auto& action : get_legal_actions(state))
        jobs += count_turn_jobs(next_state(state, action));
    return jobs;
}

void Solver::plan_jobs(GameState state, Node& node, std::optional<Card> turn) {
    if (node.children.empty())
        return;
    if (!is_chance(state)) {
        const auto actions = get_legal_actions(state);
        for (std::size_t i = 0; i < actions.size(); ++i)
            plan_jobs(next_state(state, actions[i]), node.children[i], turn);
        return;
    }

    const auto& deals = groups.at(turn ? static_cast<int>(*turn) : -1);
    parallel->offsets.emplace(&node, parallel->jobs.size());
    for (std::size_t i = 0; i < deals.size(); ++i) {
        auto next = state;
        next.board |= Hands::card_bit(deals[i].card);
        auto& child = node.children[i];
        parallel->jobs.push_back({next, &child, turn.value_or(deals[i].card), subtree_visits(child)});
    }
}

std::vector<float> Solver::run_pass(GameState state, int traverser, const Reach& reach,
                                    std::optional<Card> turn, Traversal traversal) {
    if (!tree_warm) {
        if (progress && !turn) {
            progress->completed = 0;
            progress->per_iteration = 2 * count_turn_jobs(state);
        }
        phase.store(Phase::Building, std::memory_order_relaxed);
        auto values = solve(state, root, traverser, reach, turn, traversal);
        tree_warm = true;
        return values;
    }
    const bool training = traversal == Traversal::Train;
    phase.store(training ? (traverser == P1 ? Phase::TrainP1 : Phase::TrainP2)
                         : (traverser == P1 ? Phase::BestResponseP1 : Phase::BestResponseP2),
                std::memory_order_relaxed);
    if (worker_limit == 1)
        return solve(state, root, traverser, reach, turn, traversal);
    if (!parallel) {
        parallel = std::make_unique<Parallel>();
        try {
            plan_jobs(state, root, turn);
            auto& order = parallel->order;
            order.resize(parallel->jobs.size());
            std::iota(order.begin(), order.end(), std::size_t{0});
            std::stable_sort(order.begin(), order.end(), [this](auto left, auto right) {
                return parallel->jobs[left].visits > parallel->jobs[right].visits;
            });
            const auto workers = std::min<std::size_t>(worker_limit, parallel->jobs.size());
            if (workers > 1) {
                parallel->pool = std::make_shared<SolvePool>(static_cast<unsigned>(workers));
                std::atomic_store(&observed_pool, std::shared_ptr<const SolvePool>(parallel->pool));
            }
        } catch (...) {
            parallel.reset();
            throw;
        }
    }
    if (!parallel->pool)
        return solve(state, root, traverser, reach, turn, traversal);

    if (!training)
        for (auto& job : parallel->jobs)
            job.reachable = false;

    solve(state, root, traverser, reach, turn, traversal, Pass::Prepare);
    auto& selected = parallel->selected;
    if (!training) {
        selected.clear();
        for (auto index : parallel->order)
            if (parallel->jobs[index].reachable)
                selected.push_back(index);
    }
    const auto& order = training ? parallel->order : selected;
    parallel->pool->run(order.size(), [&](std::size_t index) {
        auto& job = parallel->jobs[order[index]];
        job.values = solve(job.state, *job.node, traverser, job.reach, job.turn, traversal,
                           Pass::Subtree);
        if (progress && training) progress->completed.fetch_add(1, std::memory_order_relaxed);
    });
    return solve(state, root, traverser, reach, turn, traversal, Pass::Merge);
}

void Solver::write_activity(std::ostream& out, bool finished) const {
    const char* label = "starting";
    switch (phase.load(std::memory_order_relaxed)) {
        case Phase::Starting: break;
        case Phase::Building: label = "building"; break;
        case Phase::TrainP1: label = "trainP1"; break;
        case Phase::TrainP2: label = "trainP2"; break;
        case Phase::BestResponseP1: label = "responseP1"; break;
        case Phase::BestResponseP2: label = "responseP2"; break;
    }
    out << "{\"phase\":\"" << (finished ? "finished" : label) << "\",\"workerLimit\":" << worker_limit
        << ",\"pool\":";
    if (auto pool = std::atomic_load(&observed_pool))
        pool->write_activity(out);
    else
        out << "null";
    out << '}';
}

std::vector<float> Solver::solve(GameState state, Node& node, int traverser,
                                 const Reach& reach, std::optional<Card> turn, Traversal traversal, Pass pass) {
    if (progress && progress->cancelled.load(std::memory_order_relaxed))
        throw std::runtime_error("Solve cancelled.");
    const bool prepare = pass == Pass::Prepare;
    const bool warm = pass != Pass::Serial;
    if (state.prev_act == FOLD)
        return prepare ? std::vector<float>{} : terminal(state, traverser, reach[1-traverser], warm);
    if (is_chance(state))
        return chance(state, node, traverser, reach, turn, traversal, pass);
    auto actions = get_legal_actions(state);
    if (actions.empty())
        return prepare ? std::vector<float>{} : terminal(state, traverser, reach[1-traverser], warm);
    const auto& hands = warm ? std::as_const(board_hands).at(state.board) : hands_on_board(state.board);
    const auto& in_range = hands.in_range[state.active];
    const auto legal_count = hands.combos.size();
    const auto regret_count = range_only ? in_range.size() : legal_count;
    const auto elements = (regret_count + in_range.size()) * actions.size();
    const bool building = !warm && node.children.empty();
    if (building) {
        if (should_spill && action_nodes % 128 == 0 && should_spill() && !spill)
            spill = std::make_unique<SpillFile>(scratch_directory);
        node.children.resize(actions.size());
        if (spill) {
            node.offset = disk_bytes;
            disk_bytes += elements * sizeof(float);
            spill->reserve(disk_bytes);
        } else {
            node.data.resize(elements);
        }
        ++action_nodes;
        strategy_bytes += elements * sizeof(float);
    }
    const bool training = traversal == Traversal::Train;
    const bool best_response = !training && traverser == state.active;
    const bool prune_zero_reach = !training && !best_response && tree_warm;
    std::vector<float> temporary;
    if (training && node.offset >= 0) {
        temporary.resize(elements);
        if (!building) spill->transfer(false, node.offset, temporary);
    }
    auto& data = node.offset >= 0 ? temporary : node.data;
    auto strategy = training ? get_strategy(actions.size(), regret_count, data)
        : best_response ? std::vector<float>{} : average_strategy(node, hands, state.active, actions.size());
    if (training && regret_count != legal_count) {
        std::vector<float> expanded(legal_count * actions.size(), 1.0f / actions.size());
        for (std::size_t a = 0; a < actions.size(); ++a)
            for (std::size_t j = 0; j < regret_count; ++j)
                expanded[a * legal_count + in_range[j]] = strategy[a * regret_count + j];
        strategy.swap(expanded);
    }
    std::vector<std::vector<float>> child_values;
    if (!prepare && training && traverser == state.active)
        child_values.resize(actions.size());
    std::vector<float> values(prepare ? 0 : 1326);
    for (std::size_t a = 0; a < actions.size(); ++a) {
        auto next = reach;
        const auto offset = a * legal_count;
        if (!best_response)
            for (std::size_t slot = 0; slot < legal_count; ++slot)
                next[state.active][hands.combos[slot]] *= strategy[offset + slot];
        if (prune_zero_reach && std::none_of(next[state.active].begin(), next[state.active].end(),
                                            [](float weight) { return weight != 0; }))
            continue;
        auto child = solve(next_state(state, actions[a]), node.children[a], traverser, next, turn, traversal, pass);
        if (prepare)
            continue;
        for (std::size_t slot = 0; slot < legal_count; ++slot) {
            int combo = hands.combos[slot];
            if (best_response)
                values[combo] = a == 0 ? child[combo] : std::max(values[combo], child[combo]);
            else
                values[combo] += child[combo] * (traverser == state.active ? strategy[offset + slot] : 1.0f);
        }
        if (!child_values.empty())
            child_values[a] = std::move(child);
    }
    if (!child_values.empty()) {
        const float average_weight = static_cast<float>(double(iteration) * iteration);
        for (std::size_t a = 0; a < actions.size(); ++a) {
            const auto& action_values = child_values[a];
            const auto offset = a * legal_count;
            for (std::size_t j = 0; j < regret_count; ++j) {
                int combo = hands.combos[range_only ? in_range[j] : j];
                auto& regret = data[a * regret_count + j];
                const float delta = action_values[combo] - values[combo];
                regret = regret * (regret > 0 ? positive_regret_discount : 0.5f) + delta;
            }
            for (std::size_t j = 0; j < in_range.size(); ++j) {
                int slot = in_range[j];
                data[regret_count * actions.size() + a * in_range.size() + j] +=
                    average_weight * reach[traverser][hands.combos[slot]] * strategy[offset + slot];
            }
        }
    }
    if (node.offset >= 0 && (building || !child_values.empty()))
        spill->transfer(true, node.offset, temporary);
    return values;
}

void Solver::deal_reach(Reach& next, const Reach& reach, std::uint64_t board, double denominator) const {
    for (std::size_t player = 0; player < reach.size(); ++player) {
        next[player].resize(1326);
        for (int i = 0; i < 1326; ++i)
            next[player][i] = (masks[i] & board) ? 0 : reach[player][i] / denominator;
    }
}

std::vector<float> Solver::chance(GameState state, Node& node, int traverser,
                                  const Reach& reach, std::optional<Card> turn, Traversal traversal, Pass pass) {
    const auto& deals = std::as_const(groups).at(turn ? static_cast<int>(*turn) : -1);
    if (pass == Pass::Serial && node.children.empty())
        node.children.resize(deals.size());
    const double denominator = turn ? 44.0 : 45.0;
    const auto offset = pass == Pass::Merge || pass == Pass::Prepare ? parallel->offsets.at(&node) : 0;
    if (pass == Pass::Prepare) {
        for (std::size_t index = 0; index < deals.size(); ++index) {
            auto& job = parallel->jobs[offset + index];
            deal_reach(job.reach, reach, job.state.board, denominator);
            job.reachable = true;
        }
        return {};
    }

    std::vector<double> sum(1326);
    for (std::size_t index = 0; index < deals.size(); ++index) {
        const auto& deal = deals[index];
        std::vector<float> child;
        if (pass == Pass::Merge) {
            child = std::move(parallel->jobs[offset + index].values);
        } else {
            auto next = state;
            next.board |= Hands::card_bit(deal.card);
            Reach next_reach;
            deal_reach(next_reach, reach, next.board, denominator);
            child = solve(next, node.children[index], traverser, next_reach, turn.value_or(deal.card), traversal, pass);
            if (progress && !turn && traversal == Traversal::Train)
                progress->completed.fetch_add(1, std::memory_order_relaxed);
        }
        for (const auto& physical : deal.deals) {
            const auto& mapping = std::as_const(permutations).at(physical.to_representative);
            for (int i = 0; i < 1326; ++i)
                sum[i] += child[mapping[i]];
        }
    }
    return {sum.begin(), sum.end()};
}

double Solver::exploitability(GameState state, double mass) {
    double total = 0;
    const bool matching_tree = tree_warm && root_layout == betting_root_key(state, std::nullopt);
    for (int player : {P1, P2}) {
        auto values = matching_tree
            ? run_pass(state, player, ranges, std::nullopt, Traversal::BestResponse)
            : solve(state, root, player, ranges, std::nullopt, Traversal::BestResponse);
        for (std::size_t combo = 0; combo < values.size(); ++combo)
            total += double(ranges[player][combo]) * values[combo];
    }
    return std::max(0.0, total / (2 * mass));
}

const float* Solver::strategy_sums(const Node& node, std::size_t regrets, std::size_t count,
                                   std::vector<float>& temporary) const {
    if (node.offset < 0) return node.data.data() + regrets;
    temporary.resize(count);
    spill->transfer(false, node.offset + regrets * sizeof(float), temporary);
    return temporary.data();
}

std::vector<float> Solver::average_strategy(const Node& node, const BoardHands& hands,
                                            int player, std::size_t actions) const {
    const auto count = hands.combos.size();
    const auto& slots = hands.in_range[player];
    std::vector<float> temporary;
    const auto sums = strategy_sums(node, (range_only ? slots.size() : count) * actions, slots.size() * actions, temporary);
    std::vector<float> strategy(count * actions, 1.0f / actions);
    for (std::size_t j = 0; j < slots.size(); ++j) {
        double total = 0;
        for (std::size_t a = 0; a < actions; ++a)
            total += sums[a * slots.size() + j];
        if (total > 0)
            for (std::size_t a = 0; a < actions; ++a)
                strategy[a * count + slots[j]] = sums[a * slots.size() + j] / total;
    }
    return strategy;
}

bool Solver::is_chance(const GameState& state) const {
    int count = __builtin_popcountll(state.board);
    return state.prev_act != FOLD && count < 5 && (count < state.street + 3 ||
        ((state.p1stack == 0 || state.p2stack == 0) && state.p1commit == state.p2commit));
}

int Solver::hand_index(int combo) const {
    auto [first, second] = cards[combo];
    int high = 12 - std::max(first % 13, second % 13);
    int low = 12 - std::min(first % 13, second % 13);
    bool suited = first / 13 == second / 13;
    return suited ? 13 * high + low : 13 * low + high;
}

void Solver::write_showdown(std::ostream& out, std::uint64_t board, const Reach& reach) {
    struct Outcome {
        double hero = 0, villain = 0;
        void add(int comparison, double weight) {
            hero += comparison > 0 ? weight : comparison == 0 ? weight / 2 : 0;
            villain += comparison < 0 ? weight : comparison == 0 ? weight / 2 : 0;
        }
    };
    std::array<Outcome, 169> outcomes{};
    Outcome overall;
    const auto& order = showdown_order(board);
    for (auto [hero_rank, hero] : order) {
        if (!reach[P1][hero]) continue;
        int h = hand_index(hero);
        for (auto [villain_rank, villain] : order) {
            if (!reach[P2][villain] || (masks[hero] & masks[villain])) continue;
            double mass = double(reach[P1][hero]) * reach[P2][villain];
            int v = hand_index(villain);
            int result = hero_rank - villain_rank;
            overall.add(result, mass);
            outcomes[h].add(result, mass);
            if (v != h) outcomes[v].add(result, mass);
        }
    }
    auto write_share = [&](const Outcome& result) {
        double total = result.hero + result.villain;
        if (total > 0) out << result.hero / total;
        else out << "null";
    };
    out << ",\"showdown\":{\"overall\":";
    write_share(overall);
    out << ",\"hands\":[";
    for (std::size_t i = 0; i < outcomes.size(); ++i) {
        if (i) out << ',';
        write_share(outcomes[i]);
    }
    out << "]}";
}

void Solver::write_view(std::ostream& out, GameState state, const std::vector<int>& path, bool include_showdown) {
    if (!root_layout)
        throw std::logic_error("Train before viewing the tree");
    const Node* node = &root;
    auto reach = ranges;
    std::optional<Card> turn;
    turbofire::SuitPermutation suits{0, 1, 2, 3};
    auto action_name = [](const GameState& state, BettingAction action) {
        const bool facing = state.p1commit != state.p2commit;
        if (action.kind == FOLD) return "Fold";
        if (action.kind == PASS) return facing ? "Call" : "Check";
        return facing ? "Raise" : "Bet";
    };
    for (int choice : path) {
        if (is_chance(state)) {
            if (choice < 0 || choice >= 52)
                throw std::invalid_argument("Invalid deal");
            auto canonical = turbofire::permute_card(choice, suits);
            const auto& deals = groups.at(turn ? static_cast<int>(*turn) : -1);
            bool found = false;
            for (std::size_t i = 0; i < deals.size() && !found; ++i) {
                for (const auto& deal : deals[i].deals) {
                    if (deal.card != canonical)
                        continue;
                    const auto& perm = deal.to_representative;
                    const auto& mapping = permutations.at(perm);
                    auto next = reach;
                    state.board |= Hands::card_bit(deals[i].card);
                    for (int player : {P1, P2})
                        for (int j = 0; j < 1326; ++j)
                            next[player][mapping[j]] = masks[mapping[j]] & state.board ? 0 : reach[player][j];
                    reach = std::move(next);
                    for (auto& suit : suits)
                        suit = perm[suit];
                    if (!turn)
                        turn = deals[i].card;
                    node = &node->children.at(i);
                    found = true;
                    break;
                }
            }
            if (!found)
                throw std::invalid_argument("Card is unavailable");
        } else {
            auto actions = get_legal_actions(state);
            if (choice < 0 || static_cast<std::size_t>(choice) >= actions.size())
                throw std::invalid_argument("Action is unavailable");
            const auto& hands = hands_on_board(state.board);
            auto strategy = average_strategy(*node, hands, state.active, actions.size());
            for (std::size_t j = 0; j < hands.combos.size(); ++j)
                reach[state.active][hands.combos[j]] *= strategy[choice * hands.combos.size() + j];
            state = next_state(state, actions[choice]);
            node = &node->children.at(choice);
        }
    }

    const bool deal = is_chance(state);
    auto actions = deal ? std::vector<BettingAction>{} : get_legal_actions(state);
    const char* kind = deal ? "deal" : !actions.empty() ? "action"
        : state.prev_act == FOLD ? "fold" : "showdown";
    out << "{\"kind\":\"" << kind << "\",\"pot\":" << state.pot
        << ",\"stacks\":[" << state.p1stack << ',' << state.p2stack << ']';
    if (state.prev_act == FOLD)
        out << ",\"winner\":" << state.active;
    if (deal) {
        out << ",\"cards\":[";
        bool comma = false;
        for (const auto& group : groups.at(turn ? static_cast<int>(*turn) : -1)) {
            for (const auto& entry : group.deals) {
                auto physical = std::find(suits.begin(), suits.end(), entry.card / 13) - suits.begin();
                if (comma) out << ',';
                out << physical * 13 + entry.card % 13;
                comma = true;
            }
        }
        out << ']';
    }

    const auto& hands = hands_on_board(state.board);
    if (include_showdown && !deal && actions.empty() && state.prev_act != FOLD)
        write_showdown(out, state.board, reach);
    std::array<std::array<double, 169>, 2> weights{};
    std::vector<std::array<double, 169>> breakdown(actions.size());
    std::vector<double> totals(actions.size());
    auto strategy = actions.empty() ? std::vector<float>{}
        : average_strategy(*node, hands, state.active, actions.size());
    out << ",\"suited\":{";
    bool wrote_suit = false;
    for (std::size_t j = 0; j < hands.combos.size(); ++j) {
        int combo = hands.combos[j];
        int index = hand_index(combo);
        int row = index / 13, column = index % 13;
        if (row < column && !actions.empty() && reach[state.active][combo] > 0) {
            auto physical = std::find(suits.begin(), suits.end(), cards[combo][0] / 13) - suits.begin();
            if (wrote_suit) out << ',';
            wrote_suit = true;
            out << '"' << index << '-' << physical << "\":[" << reach[state.active][combo];
            for (std::size_t a = 0; a < actions.size(); ++a)
                out << ',' << strategy[a * hands.combos.size() + j];
            out << ']';
        }
        double capacity = row == column ? 6 : row < column ? 4 : 12;
        for (int player : {P1, P2})
            weights[player][index] += reach[player][combo] / capacity;
        for (std::size_t a = 0; a < actions.size(); ++a) {
            double mass = double(reach[state.active][combo]) * strategy[a * hands.combos.size() + j];
            totals[a] += mass;
            breakdown[a][index] += mass / capacity;
        }
    }

    out << '}';
    if (!actions.empty()) {
        double total = 0;
        for (auto mass : totals) total += mass;
        out << ",\"player\":" << state.active << ",\"actions\":[";
        for (std::size_t i = 0; i < actions.size(); ++i) {
            if (i) out << ',';
            out << "{\"choice\":" << i << ",\"label\":\"" << action_name(state, actions[i]) << "\",\"chips\":"
                << actions[i].chips << ",\"frequency\":";
            if (total > 0) out << totals[i] / total;
            else out << "null";
            out << '}';
        }
        out << ']';
    }
    out << ",\"ranges\":[";
    for (int player : {P1, P2}) {
        if (player) out << ',';
        out << '[';
        for (std::size_t i = 0; i < 169; ++i) {
            if (i) out << ',';
            const auto weight = weights[player][i];
            out << '[' << weight;
            if (player == state.active && weight > 0)
                for (std::size_t a = 0; a < actions.size(); ++a)
                    out << ',' << breakdown[a][i] / weight;
            out << ']';
        }
        out << ']';
    }
    out << "]}";
}

void Solver::write_tree(std::ostream& out, GameState state, std::optional<Card> turn) {
    if (root_layout != betting_root_key(state, turn) || root.children.empty())
        throw std::logic_error("Train the tree before exporting it");
    write_node(out, state, root, turn);
}

void Solver::write_node(std::ostream& out, GameState state, const Node& node,
                        std::optional<Card> turn) {
    if (is_chance(state)) {
        const auto& groups_here = groups.at(turn ? static_cast<int>(*turn) : -1);
        out << "{\"kind\":\"deal\",\"pot\":" << state.pot << ",\"deals\":[";
        for (std::size_t i = 0; i < groups_here.size(); ++i) {
            if (i)
                out << ',';
            const auto& group = groups_here[i];
            out << "{\"cards\":[";
            for (std::size_t j = 0; j < group.deals.size(); ++j) {
                if (j)
                    out << ',';
                const auto& deal = group.deals[j];
                out << '[' << int(deal.card) << ",\"";
                for (auto suit : deal.to_representative)
                    out << int(suit);
                out << "\"]";
            }
            out << "],\"node\":";
            auto next = state;
            next.board |= Hands::card_bit(group.card);
            write_node(out, next, node.children.at(i), turn ? turn : std::optional<Card>(group.card));
            out << '}';
        }
        out << "]}";
        return;
    }

    auto actions = get_legal_actions(state);
    if (actions.empty()) {
        out << "{\"kind\":\"" << (state.prev_act == FOLD ? "fold" : "showdown")
            << "\",\"pot\":" << state.pot;
        if (state.prev_act == FOLD)
            out << ",\"winner\":" << state.active;
        out << '}';
        return;
    }

    const auto& board = hands_on_board(state.board);
    const auto combos = board.in_range[state.active].size();
    std::vector<float> temporary;
    const auto sums = strategy_sums(node, (range_only ? combos : board.combos.size()) * actions.size(), combos * actions.size(), temporary);
    std::vector<double> totals(actions.size());
    double total = 0;
    for (std::size_t i = 0; i < actions.size(); ++i) {
        for (std::size_t j = 0; j < combos; ++j)
            totals[i] += sums[i * combos + j];
        total += totals[i];
    }
    const bool facing_bet = state.p1commit != state.p2commit;
    out << "{\"kind\":\"action\",\"pot\":" << state.pot << ",\"player\":" << state.active
        << ",\"actions\":[";
    for (std::size_t i = 0; i < actions.size(); ++i) {
        if (i)
            out << ',';
        const auto action = actions[i];
        const char* label = action.kind == FOLD ? "Fold"
            : action.kind == PASS ? (facing_bet ? "Call" : "Check")
            : facing_bet ? "Raise" : "Bet";
        out << "{\"label\":\"" << label << "\",\"chips\":" << action.chips << ",\"frequency\":";
        if (total > 0)
            out << totals[i] / total;
        else
            out << "null";
        out << ",\"node\":";
        write_node(out, next_state(state, action), node.children.at(i), turn);
        out << '}';
    }
    out << "]}";
}

const std::vector<std::pair<int,int>>& Solver::showdown_order(std::uint64_t board) {
    auto& order = rankings[board];
    if (order.empty()) {
        for (int i = 0; i < 1326; ++i)
            if (!(masks[i] & board) && (!range_only || ranges[0][i] || ranges[1][i]))
                order.emplace_back(evaluate_board(masks[i], board), i);
        std::sort(order.begin(), order.end());
    }
    return order;
}

std::vector<float> Solver::terminal(GameState state, int traverser, const std::vector<float>& opponent, bool warm) {
    std::vector<float> values(1326);
    CardMass all;
    for (int i = 0; i < 1326; ++i)
        all.add(cards[i], opponent[i]);
    if (state.prev_act == FOLD) {
        double initial = (state.pot - state.p1commit - state.p2commit) * 0.5;
        int own = traverser == P1 ? state.p1commit : state.p2commit;
        int other = traverser == P1 ? state.p2commit : state.p1commit;
        double payoff = state.active == traverser ? initial + other : -initial - own;
        for (int i = 0; i < 1326; ++i)
            if (!(masks[i] & state.board))
                values[i] = payoff * (all.compatible(cards[i]) + opponent[i]);
        return values;
    }
    const auto& order = warm ? std::as_const(rankings).at(state.board) : showdown_order(state.board);
    CardMass weaker;
    for (std::size_t begin = 0; begin < order.size();) {
        std::size_t end = begin;
        CardMass tie;
        while (end < order.size() && order[end].first == order[begin].first) {
            int i = order[end++].second;
            tie.add(cards[i], opponent[i]);
        }
        for (auto j = begin; j < end; ++j) {
            int i = order[j].second;
            double net = 2 * weaker.compatible(cards[i]) + tie.compatible(cards[i]) - all.compatible(cards[i]);
            values[i] = net * state.pot * 0.5;
        }
        for (auto j = begin; j < end; ++j) {
            int i = order[j].second;
            weaker.add(cards[i], opponent[i]);
        }
        begin = end;
    }
    return values;
}
GameState Solver::next_state(GameState prev, BettingAction action) {
	auto next = prev;
	const int active_commit = prev.active == P1 ? prev.p1commit : prev.p2commit;
	const int inactive_commit = prev.active == P1 ? prev.p2commit : prev.p1commit;
	auto& next_commit = prev.active == P1 ? next.p1commit : next.p2commit;
	auto& next_stack = prev.active == P1 ? next.p1stack : next.p2stack;

	next.active = prev.active == P1 ? P2 : P1;
	next.prev_act = action.kind;
	const int to_call = std::max(0, inactive_commit - active_commit);

	if (action.kind == RAISE) {
		const int amount = action.chips;
		next.last_raise = amount - to_call;
		next_stack -= amount;
		next_commit += amount;
		next.pot += amount;
		next.raises++;
	}
	else if (action.kind == PASS) {
		if (to_call > 0) {
			const int amount = action.chips;
			next_stack -= amount;
			next_commit += amount;
			next.pot += amount;
			const int refund = to_call - amount;
			auto& opponent_commit = prev.active == P1 ? next.p2commit : next.p1commit;
			auto& opponent_stack = prev.active == P1 ? next.p2stack : next.p1stack;
			opponent_commit -= refund;
			opponent_stack += refund;
			next.pot -= refund;
		}
		if (prev.prev_act == RAISE || prev.prev_act == PASS) {
			next.street++;
			next.prev_act = NONE;
			next.raises = 0;
			next.last_raise = 0;
			next.street_start_commit = next.p1commit;
			next.active = P1;
		}
	}

	return next;
}

std::vector<BettingAction> Solver::get_legal_actions(const GameState& state) const {
	if (state.prev_act == FOLD || state.street > RIVER)
		return {};
	const int active_commit = state.active == P1 ? state.p1commit : state.p2commit;
	const int inactive_commit = state.active == P1 ? state.p2commit : state.p1commit;
	const int active_stack = state.active == P1 ? state.p1stack : state.p2stack;
	const int inactive_stack = state.active == P1 ? state.p2stack : state.p1stack;
	const int to_call = std::max(0, inactive_commit - active_commit);
	if (to_call == 0 && (active_stack == 0 || inactive_stack == 0))
		return {};

	std::vector<BettingAction> actions{{PASS, std::min(to_call, active_stack)}};
	if (to_call > 0)
		actions.push_back({FOLD, 0});
	const auto& rules = betting.at(state.street);
	if (state.raises >= rules.raise_cap || active_stack <= to_call || inactive_stack == 0)
		return actions;

	const int maximum = to_call + std::min(active_stack - to_call, inactive_stack);
	const auto& opening = state.active == P2 && rules.p2_bet_pot_fractions
	                      ? *rules.p2_bet_pot_fractions : rules.bet_pot_fractions;
	const auto& sizes = to_call ? rules.raise_to_multipliers : opening;
	for (double size : sizes) {
		double chips = size * state.pot;
		if (to_call) {
			chips = size * (inactive_commit - state.street_start_commit)
			        - (active_commit - state.street_start_commit);
			chips = std::max(chips, double(to_call) + std::max(1, state.last_raise));
		}
		int amount = static_cast<int>(std::clamp(chips, 1.0, double(maximum)));
		actions.push_back({RAISE, amount});
	}
	auto first_raise = actions.begin() + (to_call ? 2 : 1);
	std::sort(first_raise, actions.end(), [](auto a, auto b) { return a.chips < b.chips; });
	actions.erase(std::unique(first_raise, actions.end(), [](auto a, auto b) {
		return a.chips == b.chips;
	}), actions.end());
	return actions;
}

std::vector<float> Solver::get_strategy(std::size_t legal_actions, std::size_t num_combos,
                                      const std::vector<float>& regret) {
	std::vector<float> strategy(legal_actions * num_combos, 0.0);
	std::vector<float> rsum(num_combos, 0.0);

	for (std::size_t i = 0; i < legal_actions; i++) {
		for (std::size_t j = 0; j < num_combos; j++) {
			auto regret_i = (i*num_combos) + j;
			float r = std::max(0.0f, regret[regret_i]);
			strategy[regret_i] = r;
			rsum[j] += r;
		}
	}

	const float normalized_strat = 1.0 / legal_actions;

	for (std::size_t i = 0; i < legal_actions; i++) {
		for (std::size_t j = 0; j < num_combos; j++) {
			auto regret_i = (num_combos * i) + j;
			float rsum_val = rsum[j];
			if (rsum_val <= 0)
				strategy[regret_i] = normalized_strat;
			else
				strategy[regret_i] = strategy[regret_i] / rsum_val;
		}
	}

	return strategy;
}
