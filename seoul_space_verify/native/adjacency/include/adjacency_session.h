#pragma once

#include "adjacency_checker.h"
#include "adjacency_data.h"

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace SeoulSpaceVerifyAdjacencyNative
{
struct DoorResult
{
    std::uint64_t adjacent_count = 0;
    std::vector<std::string> adjacent_target_keys;
};

struct ProgressSnapshot
{
    std::uint64_t current = 0;
    std::uint64_t total = 0;
    bool running = false;
    bool completed = false;
};

class AdjacencySession
{
public:
    using ResultTable = std::unordered_map<std::string, DoorResult>;

    AdjacencySession() = default;
    ~AdjacencySession();

    AdjacencySession(const AdjacencySession&) = delete;
    AdjacencySession& operator=(const AdjacencySession&) = delete;

    std::size_t load_batch(const std::uint8_t* data, std::size_t size);
    void start_check(double length_tolerance, double normal_tolerance);
    ProgressSnapshot get_progress() const;
    ResultTable get_results();
    void clear();

private:
    void worker_loop();
    void join_workers();

    std::vector<SolidData> solids_;
    std::vector<std::size_t> door_indices_;
    std::vector<std::size_t> target_indices_;
    std::vector<std::vector<std::size_t>> candidates_;
    ResultTable results_;
    mutable std::mutex result_mutex_;
    std::vector<std::thread> workers_;
    double length_tolerance_ = 0.001;
    double normal_tolerance_ = 0.000001;
    std::atomic<std::uint64_t> current_{0};
    std::atomic<std::uint64_t> next_door_{0};
    std::atomic<std::uint32_t> active_workers_{0};
    std::atomic<bool> running_{false};
    std::atomic<bool> completed_{false};
    std::atomic<bool> cancel_requested_{false};
};
} // namespace SeoulSpaceVerifyAdjacencyNative
