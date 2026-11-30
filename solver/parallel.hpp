#pragma once

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <exception>
#include <functional>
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

private:
    void work();
    void drain();
    void stop_and_join();

    std::mutex mutex;
    std::condition_variable ready, finished;
    std::vector<std::thread> threads;
    std::function<void(std::size_t)> job;
    std::exception_ptr error;
    std::atomic<std::size_t> next{0};
    std::size_t count = 0;
    std::size_t generation = 0;
    std::size_t remaining = 0;
    bool stopping = false;
};
