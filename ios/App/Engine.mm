#import "Engine.h"
#include "../../solver/solver.hpp"
#include "../../solver/hands.hpp"
#include <sstream>
#include <os/proc.h>
#include <mach/mach.h>
#include <ctime>

static std::vector<float> combos(NSDictionary *range, uint64_t dead) {
    std::unordered_map<std::string, double> weights;
    for (NSString *hand in range)
        weights[hand.UTF8String] = [range[hand] doubleValue];
    return Hands::parse_range_to_combos(Hands::parse_range(weights), dead);
}

struct Session {
    std::unique_ptr<Solver> solver;
    GameState state{};
    double mass = 0;

    Session(NSDictionary *request) {
        state.street = FLOP;
        state.prev_act = NONE;
        std::array<turbofire::Card, 3> flop{};
        std::string board = [request[@"board"] UTF8String];
        for (int i = 0; i < 3; ++i) {
            auto rank = std::string("23456789TJQKA").find(board.at(i * 2));
            auto suit = std::string("shdc").find(board.at(i * 2 + 1));
            if (rank >= 13 || suit >= 4) throw std::invalid_argument("Invalid card");
            flop[i] = suit * 13 + rank;
            auto bit = Hands::card_bit(flop[i]);
            if (state.board & bit) throw std::invalid_argument("Duplicate card");
            state.board |= bit;
        }
        NSDictionary *setup = request[@"setup"];
        state.pot = [setup[@"startingPot"] intValue];
        state.p1stack = [setup[@"heroStack"] intValue];
        state.p2stack = [setup[@"villainStack"] intValue];
        auto hero = combos(setup[@"ranges"][@"hero"], state.board);
        auto villain = combos(setup[@"ranges"][@"villain"], state.board);
        for (int i = 0; i < 1326; ++i) {
            if (!hero[i]) continue;
            for (int j = 0; j < 1326; ++j)
                if (!(Hands::get_mask_for_combo(i) & Hands::get_mask_for_combo(j)))
                    mass += hero[i] * villain[j];
        }
        if (!mass) throw std::invalid_argument("No compatible hands in the ranges on this board");
        StreetBetting rules;
        rules.bet_pot_fractions.clear();
        rules.p2_bet_pot_fractions.emplace();
        rules.raise_to_multipliers.clear();
        for (NSNumber *bet in setup[@"bets"][@"hero"]) rules.bet_pot_fractions.push_back(bet.doubleValue);
        for (NSNumber *bet in setup[@"bets"][@"villain"]) rules.p2_bet_pot_fractions->push_back(bet.doubleValue);
        if (setup[@"raise"] != NSNull.null) rules.raise_to_multipliers.push_back([setup[@"raise"] doubleValue]);
        BettingConfig betting;
        betting.fill(rules);
        solver = std::make_unique<Solver>(flop, hero, villain, true, betting, 0, true);
        solver->scratch_directory = NSTemporaryDirectory().fileSystemRepresentation;
#if !TARGET_OS_SIMULATOR && !TARGET_OS_MACCATALYST
        solver->should_spill = [] {
            const auto available = os_proc_available_memory();
            if (available < 128ULL * 1024 * 1024)
                throw std::runtime_error("Not enough memory for this tree.");
            return available < 512ULL * 1024 * 1024;
        };
#endif
    }

    id run(NSDictionary *message) {
        if (NSArray *path = message[@"path"]) {
            std::vector<int> choices;
            for (NSNumber *choice in path) choices.push_back(choice.intValue);
            std::ostringstream out;
            out << std::setprecision(10);
            solver->write_view(out, state, choices, true);
            return [NSString stringWithUTF8String:out.str().c_str()];
        }
        if (message[@"check"])
            return @(100 * solver->exploitability(state, mass) / state.pot);
        solver->train(state, std::nullopt, 1);
        return NSNull.null;
    }
};

@implementation Engine {
    dispatch_queue_t _queue;
    std::unique_ptr<Session> _session;
    std::shared_ptr<SolveProgress> _progress;
}

+ (uint64_t)memoryBytes {
    task_vm_info_data_t usage{};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&usage), &count);
    return usage.phys_footprint;
}

+ (double)cpuSeconds {
    return double(std::clock()) / CLOCKS_PER_SEC;
}

- (instancetype)init {
    if ((self = [super init])) _queue = dispatch_queue_create("TurboFire.solve", DISPATCH_QUEUE_SERIAL);
    return self;
}

- (double)completedIterations {
    auto progress = std::atomic_load(&_progress);
    if (!progress) return 0;
    auto total = progress->per_iteration.load();
    return total ? double(progress->completed.load()) / total : 0;
}

- (void)run:(NSDictionary<NSString *, id> *)body completionHandler:(void (^)(id, NSError *))reply {
    if (body[@"clear"] || body[@"setup"]) {
        auto next = body[@"setup"] ? std::make_shared<SolveProgress>() : nullptr;
        if (auto prior = std::atomic_exchange(&_progress, next)) prior->cancelled = true;
    }
    auto progress = std::atomic_load(&_progress);
    dispatch_async(_queue, ^{
        id value = NSNull.null;
        NSError *error = nil;
        try {
            if (body[@"clear"] || body[@"setup"]) self->_session.reset();
            if (body[@"setup"]) {
                self->_session = std::make_unique<Session>(body);
                self->_session->solver->progress = progress;
                if ([body[@"starter"] boolValue]) {
                    NSURL *url = [NSBundle.mainBundle URLForResource:@"starter" withExtension:@"lzfse" subdirectory:@"site"];
                    NSData *packed = url ? [NSData dataWithContentsOfURL:url] : nil;
                    NSData *data = [packed decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmLZFSE error:nil];
                    if (data) {
                        auto& session = *self->_session;
                        try {
                            value = @(session.solver->restore_checkpoint(session.state, data.bytes, data.length));
                        } catch (const std::invalid_argument&) {
                            self->_session = std::make_unique<Session>(body);
                            self->_session->solver->progress = progress;
                        }
                    }
                }
            } else if (!body[@"clear"]) {
                if (!self->_session) throw std::runtime_error("Solver unavailable.");
                value = self->_session->run(body);
            }
        } catch (const std::exception &e) {
            if (!body[@"path"]) self->_session.reset();
            error = [NSError errorWithDomain:@"TurboFire" code:1 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithUTF8String:e.what()]}];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ reply(error ? nil : value, error); });
    });
}
@end
