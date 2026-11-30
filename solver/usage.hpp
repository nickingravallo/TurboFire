#pragma once

#include "solver.hpp"
#include <chrono>
#include <condition_variable>
#include <ctime>
#include <fstream>
#include <iostream>
#include <mutex>
#include <optional>
#include <thread>

#if defined(__APPLE__)
#include <mach/mach.h>
#elif defined(__linux__)
#include <unistd.h>
#endif

class SolveUsage {
public:
    explicit SolveUsage(const Solver& solver) : solver(solver), sampler([this] { sample_periodically(); }) {}

    ~SolveUsage() {
        {
            std::lock_guard<std::mutex> lock(mutex);
            finished = true;
        }
        wake.notify_one();
        sampler.join();
    }

    void progress(int iteration, double exploitability, const char* status, bool final) {
        std::lock_guard<std::mutex> lock(mutex);
        finished = final;
        std::cout << "{\"status\":\"" << status << "\",\"iteration\":" << iteration
                  << ",\"exploitability\":" << exploitability;
        write_usage();
        if (final)
            write_activity(true);
        std::cout << '}' << std::endl;
        if (final)
            wake.notify_one();
    }

private:
    using Clock = std::chrono::steady_clock;
    const Solver& solver;
    const Clock::time_point started = Clock::now();
    const std::clock_t cpu_started = std::clock();
    std::mutex mutex;
    std::condition_variable wake;
    bool finished = false;
    std::thread sampler;

    static std::optional<unsigned long long> resident_bytes() {
#if defined(__APPLE__)
        mach_task_basic_info info{};
        mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
        if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO,
                      reinterpret_cast<task_info_t>(&info), &count) == KERN_SUCCESS)
            return info.resident_size;
#elif defined(__linux__)
        std::ifstream stat("/proc/self/statm");
        unsigned long long virtual_pages, resident_pages;
        const auto page_size = sysconf(_SC_PAGESIZE);
        if (page_size > 0 && stat >> virtual_pages >> resident_pages)
            return resident_pages * page_size;
#endif
        return std::nullopt;
    }

    void write_usage() const {
        const double elapsed = std::chrono::duration<double>(Clock::now() - started).count();
        const auto cpu = std::clock();
        std::cout << ",\"cpuPercent\":";
        if (elapsed > 0 && cpu != std::clock_t(-1) && cpu_started != std::clock_t(-1))
            std::cout << 100.0 * (cpu - cpu_started) / CLOCKS_PER_SEC / elapsed;
        else
            std::cout << "null";
        std::cout << ",\"ramBytes\":";
        if (auto ram = resident_bytes())
            std::cout << *ram;
        else
            std::cout << "null";
    }

    void write_activity(bool final) const {
        std::cout << ",\"activity\":";
        solver.write_activity(std::cout, final);
    }

    void sample_periodically() {
        std::unique_lock<std::mutex> lock(mutex);
        while (!wake.wait_for(lock, std::chrono::seconds(1), [this] { return finished; })) {
            std::cout << "{\"status\":\"training\"";
            write_usage();
            write_activity(false);
            std::cout << '}' << std::endl;
        }
    }
};
