#include "parallel.hpp"

#include <algorithm>
#include <ostream>

#if defined(__APPLE__)
#include <sys/sysctl.h>
#elif defined(__linux__)
#include <charconv>
#include <filesystem>
#include <fstream>
#include <sched.h>
#include <set>
#elif defined(_WIN32)
#define NOMINMAX
#include <windows.h>
#endif

#if defined(__linux__)
static unsigned linux_cpu_quota(unsigned available) {
    std::ifstream cgroups("/proc/self/cgroup");
    for (std::string line; std::getline(cgroups, line);) {
        if (line.compare(0, 4, "0::/") != 0)
            continue;
        const std::filesystem::path mount("/sys/fs/cgroup");
        auto group = (mount / line.substr(4)).lexically_normal();
        // A namespaced mount can expose only the current group's directory.
        if (group.lexically_relative(mount).string().compare(0, 2, "..") == 0)
            group = mount;
        for (;;) {
            std::ifstream control(group / "cpu.max");
            std::string limit;
            unsigned long long period, quota;
            if (control >> limit >> period) {
                const char* end = limit.data() + limit.size();
                const auto parsed = std::from_chars(limit.data(), end, quota);
                if (parsed.ec == std::errc{} && parsed.ptr == end && quota && period)
                    available = std::min<unsigned long long>(available, (quota - 1) / period + 1);
            }
            if (group == mount)
                break;
            group = group.parent_path();
        }
        break;
    }
    return available;
}
#endif

unsigned available_solver_cores() {
    const unsigned fallback = std::max(1U, std::thread::hardware_concurrency());
#if defined(__APPLE__)
    unsigned cores = 0;
    std::size_t size = sizeof(cores);
    if (sysctlbyname("hw.physicalcpu", &cores, &size, nullptr, 0) == 0 && cores)
        return cores;
#elif defined(__linux__)
    cpu_set_t allowed;
    if (sched_getaffinity(0, sizeof(allowed), &allowed) == 0) {
        std::set<std::string> cores;
        for (int cpu = 0; cpu < CPU_SETSIZE; ++cpu) {
            if (!CPU_ISSET(cpu, &allowed))
                continue;
            std::ifstream topology("/sys/devices/system/cpu/cpu" + std::to_string(cpu)
                                   + "/topology/thread_siblings_list");
            std::string siblings;
            if (topology >> siblings)
                cores.insert(siblings);
            else
                cores.insert("cpu" + std::to_string(cpu));
        }
        if (!cores.empty())
            return linux_cpu_quota(static_cast<unsigned>(cores.size()));
    }
    return linux_cpu_quota(fallback);
#elif defined(_WIN32)
    DWORD bytes = 0;
    GetLogicalProcessorInformationEx(RelationProcessorCore, nullptr, &bytes);
    if (bytes) {
        std::vector<unsigned char> buffer(bytes);
        auto* info = reinterpret_cast<PSYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX>(buffer.data());
        if (GetLogicalProcessorInformationEx(RelationProcessorCore, info, &bytes)) {
            DWORD_PTR allowed = 0, system = 0;
            const bool single_group = GetActiveProcessorGroupCount() == 1;
            if (single_group)
                GetProcessAffinityMask(GetCurrentProcess(), &allowed, &system);
            unsigned cores = 0;
            for (DWORD offset = 0; offset < bytes; ) {
                const auto& core = *reinterpret_cast<PSYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX>(
                    buffer.data() + offset);
                if (!allowed || (allowed & core.Processor.GroupMask[0].Mask))
                    ++cores;
                offset += core.Size;
            }
            if (cores)
                return cores;
        }
    }
#endif
    return fallback;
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
