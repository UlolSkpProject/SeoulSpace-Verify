#include "adjacency_session.h"

#include <algorithm>
#include <cmath>
#include <stdexcept>
#include <utility>

namespace SeoulSpaceVerifyAdjacencyNative
{
AdjacencySession::~AdjacencySession()
{
    clear();
}

std::size_t AdjacencySession::load_batch(const std::uint8_t* data, std::size_t size)
{
    if (running_.load(std::memory_order_acquire))
    {
        throw std::runtime_error("cannot load adjacency batch while a check is running");
    }
    join_workers();
    solids_ = parse_adjacency_batch(data, size);
    door_indices_.clear();
    target_indices_.clear();
    for (std::size_t index = 0; index < solids_.size(); ++index)
    {
        if (solids_[index].role == SolidRole::Door)
        {
            door_indices_.push_back(index);
        }
        else
        {
            target_indices_.push_back(index);
        }
    }
    return solids_.size();
}

void AdjacencySession::start_check(double length_tolerance, double normal_tolerance)
{
    if (running_.load(std::memory_order_acquire))
    {
        throw std::runtime_error("adjacency check is already running");
    }
    if (!std::isfinite(length_tolerance) || !std::isfinite(normal_tolerance) ||
        length_tolerance < 0 || normal_tolerance < 0)
    {
        throw std::invalid_argument("adjacency tolerances must be finite and non-negative");
    }
    join_workers();
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        results_.clear();
    }
    length_tolerance_ = length_tolerance;
    normal_tolerance_ = normal_tolerance;
    candidates_ = sweep_candidates(solids_, door_indices_, target_indices_, length_tolerance_);
    current_.store(0, std::memory_order_relaxed);
    next_door_.store(0, std::memory_order_relaxed);
    active_workers_.store(0, std::memory_order_relaxed);
    cancel_requested_.store(false, std::memory_order_relaxed);
    completed_.store(false, std::memory_order_relaxed);
    if (door_indices_.empty())
    {
        running_.store(false, std::memory_order_release);
        completed_.store(true, std::memory_order_release);
        return;
    }

    const unsigned int hardware_threads = std::max(1u, std::thread::hardware_concurrency());
    const std::size_t worker_count = std::min<std::size_t>(door_indices_.size(), std::min(hardware_threads, 8u));
    active_workers_.store(static_cast<std::uint32_t>(worker_count), std::memory_order_relaxed);
    running_.store(true, std::memory_order_release);
    workers_.reserve(worker_count);
    for (std::size_t index = 0; index < worker_count; ++index)
    {
        workers_.emplace_back(&AdjacencySession::worker_loop, this);
    }
}

void AdjacencySession::worker_loop()
{
    ResultTable local_results;
    while (!cancel_requested_.load(std::memory_order_acquire))
    {
        const std::uint64_t door_position = next_door_.fetch_add(1, std::memory_order_relaxed);
        if (door_position >= door_indices_.size())
        {
            break;
        }
        const SolidData& door = solids_[door_indices_[static_cast<std::size_t>(door_position)]];
        DoorResult result;
        for (const std::size_t target_index : candidates_[static_cast<std::size_t>(door_position)])
        {
            const SolidData& target = solids_[target_index];
            if (solids_adjacent(door, target, length_tolerance_, normal_tolerance_))
            {
                result.adjacent_target_keys.push_back(target.key);
            }
        }
        std::sort(result.adjacent_target_keys.begin(), result.adjacent_target_keys.end());
        result.adjacent_count = static_cast<std::uint64_t>(result.adjacent_target_keys.size());
        local_results.emplace(door.key, std::move(result));
        current_.fetch_add(1, std::memory_order_release);
    }
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        for (auto& entry : local_results)
        {
            results_.emplace(std::move(entry.first), std::move(entry.second));
        }
    }
    if (active_workers_.fetch_sub(1, std::memory_order_acq_rel) == 1)
    {
        running_.store(false, std::memory_order_release);
        completed_.store(true, std::memory_order_release);
    }
}

ProgressSnapshot AdjacencySession::get_progress() const
{
    ProgressSnapshot snapshot;
    snapshot.current = current_.load(std::memory_order_acquire);
    snapshot.total = static_cast<std::uint64_t>(door_indices_.size());
    snapshot.running = running_.load(std::memory_order_acquire);
    snapshot.completed = completed_.load(std::memory_order_acquire);
    return snapshot;
}

AdjacencySession::ResultTable AdjacencySession::get_results()
{
    if (running_.load(std::memory_order_acquire))
    {
        throw std::runtime_error("adjacency check is still running");
    }
    join_workers();
    std::lock_guard<std::mutex> lock(result_mutex_);
    return results_;
}

void AdjacencySession::clear()
{
    cancel_requested_.store(true, std::memory_order_release);
    join_workers();
    solids_.clear();
    door_indices_.clear();
    target_indices_.clear();
    candidates_.clear();
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        results_.clear();
    }
    current_.store(0, std::memory_order_relaxed);
    next_door_.store(0, std::memory_order_relaxed);
    active_workers_.store(0, std::memory_order_relaxed);
    running_.store(false, std::memory_order_relaxed);
    completed_.store(false, std::memory_order_relaxed);
    cancel_requested_.store(false, std::memory_order_relaxed);
}

void AdjacencySession::join_workers()
{
    for (std::thread& worker : workers_)
    {
        if (worker.joinable())
        {
            worker.join();
        }
    }
    workers_.clear();
}
} // namespace SeoulSpaceVerifyAdjacencyNative
