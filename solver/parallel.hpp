#pragma once

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <exception>
#include <functional>
#include <iosfwd>
#include <mutex>
#include <thread>
#include <vector>

unsigned available_solver_cores();

// The caller also drains the queue, so the count includes the calling thread.
class SolvePool {
public:
    explicit SolvePool(unsigned workers);
    ~SolvePool();
    void run(std::size_t jobs, std::function<void(std::size_t)> job);
    void write_activity(std::ostream& out) const;

private:
    // Keep each worker's snapshot on its own cache line.
    struct alignas(128) WorkerActivity {
        // The high word counts completions. The low word is the current job, or zero.
        std::atomic<std::uint64_t> state{0};
    };
    void work(std::size_t worker);
    void drain(std::size_t worker);
    void stop_and_join();

    std::mutex mutex;
    std::condition_variable ready, finished;
    std::vector<WorkerActivity> workers;
    std::vector<std::thread> threads;
    std::function<void(std::size_t)> job;
    std::exception_ptr error;
    std::atomic<std::size_t> next{0};
    std::atomic<std::size_t> count{0};
    std::atomic<bool> running{false};
    std::size_t generation = 0;
    std::size_t remaining = 0;
    bool stopping = false;
};
