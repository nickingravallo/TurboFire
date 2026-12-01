#include "solver.hpp"
#include "hands.hpp"
#include "evaluator.hpp"
#include "parallel.hpp"
#include <numeric>
#include <stdexcept>
#include <utility>

using turbofire::Card;

namespace {

constexpr unsigned sampling_seed = 42;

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
        std::array<std::vector<float>, 2> reference{}; // Values per unit of opponent reach.
        double inclusion = 1;
        double opponent_mass = 0;
    };
    std::unordered_map<const Node*, std::size_t> offsets;
    std::vector<Job> jobs;
    std::vector<std::size_t> order;
    std::vector<std::size_t> selected;
    std::array<bool, 2> references_seeded{};
    double root_mass = 0;
    std::shared_ptr<SolvePool> pool;
};

Solver::Solver(std::array<Card,3> flop, std::vector<float> hero, std::vector<float> villain, bool share,
               BettingConfig config, unsigned workers, double cutoff)
    : betting(std::move(config)), ranges{std::move(hero), std::move(villain)},
      worker_limit(workers ? workers : available_solver_cores()), rare_action_cutoff(cutoff) {
    if (!std::isfinite(cutoff) || cutoff < 0 || cutoff > 1)
        throw std::invalid_argument("Rare action cutoff must be between 0 and 100 percent");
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

Solver::~Solver() = default;

const Solver::BoardHands& Solver::hands_on_board(std::uint64_t board) {
    auto [entry, inserted] = board_hands.try_emplace(board);
    auto& hands = entry->second;
    if (inserted) {
        for (int combo = 0; combo < 1326; ++combo) {
            if (masks[combo] & board)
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

std::vector<float> Solver::train(GameState state, std::optional<Card> turn, int iterations, bool sample_chance) {
    // Reuse regrets only for the same starting tree.
    const auto layout = betting_root_key(state, turn);
    if (root_layout != layout) {
        std::atomic_store(&observed_pool, std::shared_ptr<const SolvePool>{});
        parallel.reset();
        tree_warm = false;
        root = Node{};
        action_nodes = 0;
        strategy_bytes = 0;
        root_layout = layout;
        positive_regret_discounts.resize(1);
        sampling_random.seed(sampling_seed);
    }
    auto reach = ranges;
    for (auto& player : reach)
        for (int i = 0; i < 1326; ++i)
            if (masks[i] & state.board)
                player[i] = 0;
    std::vector<float> values;
    const auto traversal = sample_chance ? Traversal::Sample : Traversal::Train;
    for (int i = 0; i < iterations; ++i) {
        // DCFR(3/2, 0, 2). Entry t contains the cumulative positive discount before iteration t.
        const auto previous = static_cast<double>(positive_regret_discounts.size() - 1);
        const double power = previous * std::sqrt(previous);
        positive_regret_discounts.push_back(previous == 0 ? 1.0
            : positive_regret_discounts.back() * (power / (power + 1.0)));
        values = run_pass(state, P1, reach, turn, traversal);
        run_pass(state, P2, reach, turn, traversal);
    }
    return values;
}

static std::size_t subtree_visits(const Node& node) {
    std::size_t visits = 1;
    for (const auto& child : node.children)
        visits += subtree_visits(child);
    return visits;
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

    // Stop at the first deal on each betting line. Every child owns its full subtree.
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
        phase.store(Phase::Building, std::memory_order_relaxed);
        auto values = solve(state, root, traverser, reach, turn, traversal);
        tree_warm = true; // This pass visits every branch and fills both board caches.
        return values;
    }
    const bool training = traversal != Traversal::BestResponse;
    phase.store(training ? (traverser == P1 ? Phase::TrainP1 : Phase::TrainP2)
                         : (traverser == P1 ? Phase::BestResponseP1 : Phase::BestResponseP2),
                std::memory_order_relaxed);
    const bool sampling_requested = traversal == Traversal::Sample;
    const bool cutoff_enabled = rare_action_cutoff > 0;
    if (worker_limit == 1 && !sampling_requested && !cutoff_enabled)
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
    if (parallel->jobs.empty() || (!parallel->pool && !sampling_requested && !cutoff_enabled))
        return solve(state, root, traverser, reach, turn, traversal);

    // The first pass for each player records references for every reachable chance group.
    if (sampling_requested && !parallel->references_seeded[traverser]) {
        traversal = Traversal::SeedSampling;
        parallel->references_seeded[traverser] = true;
    }
    const bool sampling = traversal == Traversal::Sample;
    if (sampling)
        parallel->root_mass = joint_deal_mass(reach).total;
    const bool filter_jobs = sampling || cutoff_enabled || !training;
    if (filter_jobs)
        for (auto& job : parallel->jobs)
            job.inclusion = 0;

    // Prepare reaches without updating ancestors. Merge after all jobs finish, in tree order.
    solve(state, root, traverser, reach, turn, traversal, Pass::Prepare);
    auto& selected = parallel->selected;
    if (filter_jobs) {
        selected.clear();
        for (auto index : parallel->order)
            if (parallel->jobs[index].inclusion > 0)
                selected.push_back(index);
    }
    const auto& order = filter_jobs ? selected : parallel->order;
    auto run_job = [&](std::size_t index) {
        auto& job = parallel->jobs[order[index]];
        job.values = solve(job.state, *job.node, traverser, job.reach, job.turn, traversal,
                           Pass::Subtree);
    };
    if (parallel->pool)
        parallel->pool->run(order.size(), run_job);
    else
        for (std::size_t index = 0; index < order.size(); ++index)
            run_job(index);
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
    if (!warm && node.children.empty()) {
        node.children.resize(actions.size());
        node.regret_sum.resize(legal_count * actions.size());
        node.strategy_sum.resize(in_range.size() * actions.size());
        ++action_nodes;
        strategy_bytes += (node.regret_sum.size() + node.strategy_sum.size()) * sizeof(float);
    }
    const bool training = traversal != Traversal::BestResponse;
    const bool best_response = !training && traverser == state.active;
    const bool prune_zero_reach = !training && !best_response && tree_warm;
    const auto excluded = tree_warm && !best_response
        ? excluded_actions(node, hands, state.active, reach[state.active], actions.size()) : std::vector<bool>{};
    auto strategy = training ? get_strategy(actions.size(), legal_count, node.regret_sum, excluded)
        : best_response ? std::vector<float>{} : average_strategy(node, hands, state.active, actions.size());
    if (!training)
        restrict_strategy(strategy, legal_count, excluded);
    std::vector<std::vector<float>> child_values;
    if (!prepare && training && traverser == state.active)
        child_values.resize(actions.size());
    std::vector<float> values(prepare ? 0 : 1326);
    for (std::size_t a = 0; a < actions.size(); ++a) {
        if (!excluded.empty() && excluded[a])
            continue;
        auto next = reach;
        const auto offset = a * legal_count;
        if (!best_response)
            for (std::size_t slot = 0; slot < legal_count; ++slot)
                next[state.active][hands.combos[slot]] *= strategy[offset + slot];
        // The best responder can deviate from its own strategy. Only prune its opponent's zero reach.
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
        const auto iteration = positive_regret_discounts.size() - 1;
        const auto elapsed_iterations = iteration - node.regret_iteration;
        // The ratio includes iterations skipped by sampling or pruning. Regret matching is
        // unchanged by a common positive discount, so discount as the regrets are updated.
        const auto positive_discount = static_cast<float>(positive_regret_discounts[iteration] /
                                                          positive_regret_discounts[node.regret_iteration]);
        const float negative_discount = elapsed_iterations == 1 ? 0.5f : std::exp2(-static_cast<float>(elapsed_iterations));
        const float average_weight = static_cast<float>(double(iteration) * iteration); // Normalized weights are proportional to t².
        for (std::size_t a = 0; a < actions.size(); ++a) {
            const auto& action_values = child_values[a];
            const auto offset = a * legal_count;
            for (std::size_t slot = 0; slot < legal_count; ++slot) {
                int combo = hands.combos[slot];
                auto& regret = node.regret_sum[offset + slot];
                const float delta = action_values.empty() ? 0.0f : action_values[combo] - values[combo];
                regret = regret * (regret > 0 ? positive_discount : negative_discount) + delta;
            }
            if (action_values.empty())
                continue;
            for (std::size_t j = 0; j < in_range.size(); ++j) {
                int slot = in_range[j];
                node.strategy_sum[a * in_range.size() + j] +=
                    average_weight * reach[traverser][hands.combos[slot]] * strategy[offset + slot];
            }
        }
        node.regret_iteration = iteration;
    }
    return values;
}

void Solver::deal_reach(Reach& next, const Reach& reach, std::uint64_t board, double denominator) const {
    for (std::size_t player = 0; player < reach.size(); ++player) {
        next[player].resize(1326);
        for (int i = 0; i < 1326; ++i)
            next[player][i] = (masks[i] & board) ? 0 : reach[player][i] / denominator;
    }
}

Solver::DealMass Solver::joint_deal_mass(const Reach& reach) const {
    std::array<CardMass, 2> players;
    for (int player : {P1, P2})
        for (std::size_t i = 0; i < cards.size(); ++i)
            players[player].add(cards[i], reach[player][i]);

    DealMass joint;
    for (int player : {P1, P2}) {
        const auto& opponent = players[1 - player];
        for (std::size_t i = 0; i < cards.size(); ++i) {
            if (reach[player][i] == 0)
                continue;
            // The identical hand was subtracted twice, once for each blocked card.
            const double compatible = opponent.compatible(cards[i]) + reach[1 - player][i];
            const double pair_mass = reach[player][i] * compatible;
            if (player == P1)
                joint.total += pair_mass;
            for (int card : cards[i])
                joint.held[card] += pair_mass;
        }
    }
    return joint;
}

std::vector<float> Solver::chance(GameState state, Node& node, int traverser,
                                  const Reach& reach, std::optional<Card> turn, Traversal traversal, Pass pass) {
    const auto& deals = std::as_const(groups).at(turn ? static_cast<int>(*turn) : -1);
    if (pass == Pass::Serial && node.children.empty())
        node.children.resize(deals.size());
    const double denominator = turn ? 44.0 : 45.0;
    const auto offset = pass == Pass::Merge || pass == Pass::Prepare ? parallel->offsets.at(&node) : 0;
    const bool sampling = traversal == Traversal::Sample;
    if (pass == Pass::Prepare) {
        CardMass opponent;
        if (sampling || traversal == Traversal::SeedSampling)
            for (std::size_t i = 0; i < cards.size(); ++i)
                opponent.add(cards[i], reach[1 - traverser][i]);
        const auto joint = sampling ? joint_deal_mass(reach) : DealMass{};
        std::array<std::size_t, 52> order;
        double draw = 0, cumulative = 0;
        if (sampling) {
            // A randomized systematic draw keeps each group's inclusion probability and
            // keeps the number of visits on a betting line close to its expected count.
            const auto end = order.begin() + deals.size();
            std::iota(order.begin(), end, std::size_t{0});
            std::shuffle(order.begin(), end, sampling_random);
            draw = std::uniform_real_distribution<double>{}(sampling_random);
        }
        for (std::size_t position = 0; position < deals.size(); ++position) {
            const auto index = sampling ? order[position] : position;
            auto& job = parallel->jobs[offset + index];
            job.inclusion = 1;
            job.opponent_mass = std::max(0.0, opponent.total - opponent.held[deals[index].card]);
            if (sampling) {
                double mass = 0;
                for (const auto& deal : deals[index].deals)
                    mass += joint.total - joint.held[deal.card];
                // Compare the group to a uniformly likely deal group at the root.
                const double relative = parallel->root_mass > 0
                    ? std::clamp(mass * deals.size() / (denominator * parallel->root_mass), 0.0, 1.0) : 0;
                const double inclusion = 0.35 + 0.55 * std::sqrt(relative);
                cumulative += inclusion;
                job.inclusion = draw < cumulative ? inclusion : 0;
                if (job.inclusion == 0)
                    continue;
                draw += 1;
            }
            // Scaling both reaches weights descendant regrets and strategy averages by 1 / inclusion.
            deal_reach(job.reach, reach, job.state.board, denominator * job.inclusion);
        }
        return {};
    }

    std::vector<double> sum(1326);
    for (std::size_t index = 0; index < deals.size(); ++index) {
        const auto& deal = deals[index];
        std::vector<float> child;
        if (pass == Pass::Merge) {
            auto& job = parallel->jobs[offset + index];
            if (sampling) {
                // Child values already carry the 1 / inclusion factor from the opponent's reach.
                // Add the sampled correction to the cached value for each physical deal.
                auto& reference = job.reference[traverser];
                const bool selected = job.inclusion > 0;
                // A line that returns above the cutoff may have no cached reference yet.
                const double reference_weight = reference.empty() ? 0
                    : job.opponent_mass * (selected ? 1 - 1 / job.inclusion : 1);
                if (!selected && reference_weight == 0)
                    continue;
                for (const auto& physical : deal.deals) {
                    const auto& mapping = std::as_const(permutations).at(physical.to_representative);
                    for (int i = 0; i < 1326; ++i) {
                        const int combo = mapping[i];
                        double value = reference_weight == 0 ? 0 : reference[combo] * reference_weight;
                        if (selected)
                            value += job.values[combo];
                        sum[i] += value;
                    }
                }
                if (selected) {
                    const double normalize = job.opponent_mass > 0 ? job.inclusion / job.opponent_mass : 0;
                    for (auto& value : job.values)
                        value *= normalize;
                    reference = std::move(job.values);
                }
                continue;
            }
            if (traversal == Traversal::SeedSampling) {
                auto& reference = job.reference[traverser];
                reference.resize(job.values.size());
                const double normalize = job.opponent_mass > 0 ? 1 / job.opponent_mass : 0;
                for (std::size_t i = 0; i < job.values.size(); ++i)
                    reference[i] = job.values[i] * normalize;
            }
            child = std::move(job.values);
        } else {
            auto next = state;
            next.board |= Hands::card_bit(deal.card);
            Reach next_reach;
            deal_reach(next_reach, reach, next.board, denominator);
            child = solve(next, node.children[index], traverser, next_reach, turn.value_or(deal.card), traversal, pass);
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

std::vector<float> Solver::average_strategy(const Node& node, const BoardHands& hands,
                                            int player, std::size_t actions) const {
    const auto count = hands.combos.size();
    const auto& slots = hands.in_range[player];
    std::vector<float> strategy(count * actions, 1.0f / actions);
    for (std::size_t j = 0; j < slots.size(); ++j) {
        double total = 0;
        for (std::size_t a = 0; a < actions; ++a)
            total += node.strategy_sum[a * slots.size() + j];
        if (total > 0)
            for (std::size_t a = 0; a < actions; ++a)
                strategy[a * count + slots[j]] = node.strategy_sum[a * slots.size() + j] / total;
    }
    return strategy;
}

std::vector<bool> Solver::excluded_actions(const Node& node, const BoardHands& hands, int player,
                                          const std::vector<float>& reach, std::size_t actions) const {
    if (rare_action_cutoff == 0 || actions < 2)
        return {};
    const auto& slots = hands.in_range[player];
    std::vector<double> masses(actions);
    for (std::size_t j = 0; j < slots.size(); ++j) {
        const double weight = reach[hands.combos[slots[j]]];
        if (weight <= 0)
            continue;
        double total = 0;
        for (std::size_t a = 0; a < actions; ++a)
            total += node.strategy_sum[a * slots.size() + j];
        for (std::size_t a = 0; a < actions; ++a) {
            const double frequency = total > 0 ? node.strategy_sum[a * slots.size() + j] / total : 1.0 / actions;
            masses[a] += weight * frequency;
        }
    }
    const auto minimum = rare_action_cutoff * std::accumulate(masses.begin(), masses.end(), 0.0);
    if (std::all_of(masses.begin(), masses.end(), [minimum](double mass) { return mass >= minimum; }))
        return {};

    std::vector<bool> excluded(actions);
    for (std::size_t a = 0; a < actions; ++a)
        excluded[a] = masses[a] < minimum;
    // Keep a playable action even when the cutoff exceeds every action's frequency.
    excluded[std::max_element(masses.begin(), masses.end()) - masses.begin()] = false;
    return excluded;
}

void Solver::restrict_strategy(std::vector<float>& strategy, std::size_t combos,
                               const std::vector<bool>& excluded) {
    if (excluded.empty())
        return;
    const auto uniform = 1.0f / std::count(excluded.begin(), excluded.end(), false);
    for (std::size_t j = 0; j < combos; ++j) {
        double total = 0;
        for (std::size_t a = 0; a < excluded.size(); ++a)
            if (!excluded[a])
                total += strategy[a * combos + j];
        for (std::size_t a = 0; a < excluded.size(); ++a) {
            auto& weight = strategy[a * combos + j];
            weight = excluded[a] ? 0 : total > 0 ? weight / total : uniform;
        }
    }
}

bool Solver::is_chance(const GameState& state) const {
    int count = __builtin_popcountll(state.board);
    return state.prev_act != FOLD && count < 5 && (count < state.street + 3 ||
        ((state.p1stack == 0 || state.p2stack == 0) && state.p1commit == state.p2commit));
}

void Solver::write_view(std::ostream& out, GameState state, const std::vector<int>& path) {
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
            const auto excluded = excluded_actions(*node, hands, state.active, reach[state.active], actions.size());
            if (!excluded.empty() && excluded[choice])
                throw std::invalid_argument("Action is unavailable");
            restrict_strategy(strategy, hands.combos.size(), excluded);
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
    out << "{\"kind\":\"" << kind << "\",\"pot\":" << state.pot;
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
    std::array<std::array<double, 169>, 2> weights{};
    std::vector<std::array<double, 169>> breakdown(actions.size());
    std::vector<double> totals(actions.size());
    auto strategy = actions.empty() ? std::vector<float>{}
        : average_strategy(*node, hands, state.active, actions.size());
    const auto excluded = excluded_actions(*node, hands, state.active, reach[state.active], actions.size());
    restrict_strategy(strategy, hands.combos.size(), excluded);
    for (std::size_t j = 0; j < hands.combos.size(); ++j) {
        int combo = hands.combos[j];
        auto [first, second] = cards[combo];
        int high = 12 - std::max(first % 13, second % 13);
        int low = 12 - std::min(first % 13, second % 13);
        bool suited = first / 13 == second / 13;
        int index = suited ? 13 * high + low : 13 * low + high;
        double capacity = high == low ? 6 : suited ? 4 : 12;
        for (int player : {P1, P2})
            weights[player][index] += reach[player][combo] / capacity;
        for (std::size_t a = 0; a < actions.size(); ++a) {
            double mass = double(reach[state.active][combo]) * strategy[a * hands.combos.size() + j];
            totals[a] += mass;
            breakdown[a][index] += mass / capacity;
        }
    }

    if (!actions.empty()) {
        double total = 0;
        for (auto mass : totals) total += mass;
        out << ",\"player\":" << state.active << ",\"actions\":[";
        bool comma = false;
        for (std::size_t i = 0; i < actions.size(); ++i) {
            if (!excluded.empty() && excluded[i])
                continue;
            if (comma) out << ',';
            comma = true;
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
                    if (excluded.empty() || !excluded[a])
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

    const auto combos = hands_on_board(state.board).in_range[state.active].size();
    std::vector<double> totals(actions.size());
    double total = 0;
    for (std::size_t i = 0; i < actions.size(); ++i) {
        for (std::size_t j = 0; j < combos; ++j)
            totals[i] += node.strategy_sum[i * combos + j];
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
            if (!(masks[i] & board))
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
                                      const std::vector<float>& regret, const std::vector<bool>& excluded) {
	std::vector<float> strategy(legal_actions * num_combos, 0.0);
	std::vector<float> rsum(num_combos, 0.0);

	for (std::size_t i = 0; i < legal_actions; i++) {
		if (!excluded.empty() && excluded[i])
			continue;
		for (std::size_t j = 0; j < num_combos; j++) {
			auto regret_i = (i*num_combos) + j;
			float r = std::max(0.0f, regret[regret_i]);
			strategy[regret_i] = r;
			rsum[j] += r;
		}
	}

	const auto available = excluded.empty() ? legal_actions : std::count(excluded.begin(), excluded.end(), false);
	const float normalized_strat = 1.0 / available;

	for (std::size_t i = 0; i < legal_actions; i++) {
		if (!excluded.empty() && excluded[i])
			continue;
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
