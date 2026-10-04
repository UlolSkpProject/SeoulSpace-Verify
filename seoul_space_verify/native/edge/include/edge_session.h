#pragma once

#include "edge_checker.h"
#include "edge_data.h"

#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace SeoulSpaceVerifyEdgeNative
{
struct ProgressSnapshot
{
    std::uint64_t current = 0;
    std::uint64_t total = 0;
    std::uint64_t elapsed_us = 0;
    std::uint32_t worker_count = 0;
    bool running = false;
    bool completed = false;
};

class EdgeSession
{
public:
    using ResultTable = std::unordered_map<std::string, GeometryResult>;

    EdgeSession() = default;
    ~EdgeSession();

    EdgeSession(const EdgeSession&) = delete;
    EdgeSession& operator=(const EdgeSession&) = delete;

    std::size_t load_batch(const std::uint8_t* data, std::size_t size);
    void start_check();
    ProgressSnapshot get_progress() const;
    ResultTable get_results();
    std::vector<std::uint64_t> get_edge_ids(const std::string& type);
    void clear();

private:
    void worker_loop();
    void join_workers();

    std::vector<GeometryData> geometries_;
    ResultTable results_;
    mutable std::mutex result_mutex_;
    std::vector<std::thread> workers_;
    std::chrono::steady_clock::time_point started_at_;
    std::atomic<std::uint64_t> current_{0};
    std::atomic<std::uint64_t> next_geometry_{0};
    std::atomic<std::uint64_t> elapsed_us_{0};
    std::atomic<std::uint32_t> active_workers_{0};
    std::atomic<std::uint32_t> worker_count_{0};
    std::atomic<bool> running_{false};
    std::atomic<bool> completed_{false};
    std::atomic<bool> cancel_requested_{false};
};
} // namespace SeoulSpaceVerifyEdgeNative
