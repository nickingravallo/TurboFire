#include "parallel.hpp"

#include <algorithm>
#include <ostream>
#include <sys/sysctl.h>

unsigned available_solver_cores() {
    unsigned cores = 0;
    std::size_t size = sizeof(cores);
    if (sysctlbyname("hw.physicalcpu", &cores, &size, nullptr, 0) == 0 && cores)
        return cores;
    return std::max(1U, std::thread::hardware_concurrency());
}

SolvePool::SolvePool(unsigned size) : workers(size) {
    threads.reserve(size - 1);
    try {
        for (unsigned i = 1; i < size; ++i)
            threads.emplace_back(&SolvePool::work, this, i);
    } catch (...) {
        stop_and_join();
        throw;
    }
}

SolvePool::~SolvePool() {
    stop_and_join();
}

void SolvePool::stop_and_join() {
    {
        std::lock_guard<std::mutex> lock(mutex);
        stopping = true;
    }
    ready.notify_all();
    for (auto& thread : threads)
        thread.join();
}

void SolvePool::run(std::size_t jobs, std::function<void(std::size_t)> work_item) {
    {
        std::lock_guard<std::mutex> lock(mutex);
        job = std::move(work_item);
        count.store(jobs, std::memory_order_relaxed);
        next.store(0, std::memory_order_relaxed);
        for (auto& worker : workers)
            worker.state.store(0, std::memory_order_relaxed);
        remaining = threads.size();
        error = nullptr;
        ++generation;
        running.store(true, std::memory_order_release);
    }
    ready.notify_all();
    drain(0);
    std::unique_lock<std::mutex> lock(mutex);
    finished.wait(lock, [this] { return remaining == 0; });
    running.store(false, std::memory_order_release);
    job = {};
    if (error)
        std::rethrow_exception(error);
}

void SolvePool::work(std::size_t worker) {
    std::size_t seen = 0;
    std::unique_lock<std::mutex> lock(mutex);
    for (;;) {
        ready.wait(lock, [this, &seen] { return stopping || generation != seen; });
        if (stopping)
            return;
        seen = generation;
        lock.unlock();
        drain(worker);
        lock.lock();
        if (--remaining == 0)
            finished.notify_one();
    }
}

void SolvePool::drain(std::size_t worker) {
    auto& activity = workers[worker];
    const auto total = count.load(std::memory_order_relaxed);
    std::uint64_t completed = 0;
    try {
        for (std::size_t index = next.fetch_add(1, std::memory_order_relaxed);
             index < total; index = next.fetch_add(1, std::memory_order_relaxed)) {
            activity.state.store((completed << 32) | (index + 1), std::memory_order_relaxed);
            job(index);
            ++completed;
        }
    } catch (...) {
        next.store(total, std::memory_order_relaxed);
        std::lock_guard<std::mutex> lock(mutex);
        if (!error)
            error = std::current_exception();
    }
    activity.state.store(completed << 32, std::memory_order_relaxed);
}

void SolvePool::write_activity(std::ostream& out) const {
    const bool active = running.load(std::memory_order_acquire);
    const auto total = count.load(std::memory_order_relaxed);
    std::size_t completed = 0;
    out << "{\"state\":\"" << (active ? "running" : "idle") << "\",\"jobs\":" << total
        << ",\"workers\":[";
    for (std::size_t i = 0; i < workers.size(); ++i) {
        const auto snapshot = workers[i].state.load(std::memory_order_relaxed);
        const auto jobs = static_cast<std::uint32_t>(snapshot >> 32);
        const auto current = active ? static_cast<std::uint32_t>(snapshot) : 0;
        if (i)
            out << ',';
        out << "{\"job\":" << current << ",\"completed\":" << jobs << '}';
        completed += jobs;
    }
    out << "],\"completed\":" << std::min(total, completed) << '}';
}
