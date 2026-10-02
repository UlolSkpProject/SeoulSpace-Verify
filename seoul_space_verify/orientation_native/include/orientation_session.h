#pragma once

#include "orientation_checker.h"
#include "orientation_data.h"

#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace SeoulSpaceVerifyOrientationNative
{
struct ProgressSnapshot
{
    std::uint64_t current = 0;
    std::uint64_t total = 0;
    std::uint64_t elapsed_ms = 0;
    std::uint32_t worker_count = 0;
    bool running = false;
    bool completed = false;
};

class OrientationSession
{
public:
    using ResultTable = std::unordered_map<std::string, std::vector<std::uint64_t>>;

    OrientationSession() = default;
    ~OrientationSession();

    OrientationSession(const OrientationSession&) = delete;
    OrientationSession& operator=(const OrientationSession&) = delete;

    std::size_t load_batch(const std::uint8_t* data, std::size_t size);
    void start_check();
    ProgressSnapshot get_progress() const;
    ResultTable get_results();
    void clear();

private:
    void worker_loop();
    void join_workers();

    std::vector<SolidData> solids_;
    ResultTable results_;
    mutable std::mutex result_mutex_;
    std::vector<std::thread> workers_;
    std::chrono::steady_clock::time_point started_at_;
    std::atomic<std::uint64_t> current_{0};
    std::atomic<std::uint64_t> next_solid_{0};
    std::atomic<std::uint64_t> elapsed_ms_{0};
    std::atomic<std::uint32_t> active_workers_{0};
    std::atomic<std::uint32_t> worker_count_{0};
    std::atomic<bool> running_{false};
    std::atomic<bool> completed_{false};
    std::atomic<bool> cancel_requested_{false};
};
} // namespace SeoulSpaceVerifyOrientationNative
