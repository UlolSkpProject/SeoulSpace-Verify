#include "orientation_session.h"

#include <algorithm>
#include <exception>
#include <stdexcept>
#include <utility>

namespace SeoulSpaceVerifyOrientationNative
{
OrientationSession::~OrientationSession()
{
    clear();
}

std::size_t OrientationSession::load_batch(const std::uint8_t* data, std::size_t size)
{
    if (running_.load(std::memory_order_acquire))
    {
        throw std::runtime_error("cannot load orientation batch while a check is running");
    }
    join_workers();
    solids_ = parse_orientation_batch(data, size);
    return solids_.size();
}

void OrientationSession::start_check()
{
    if (running_.load(std::memory_order_acquire))
    {
        throw std::runtime_error("orientation check is already running");
    }
    join_workers();
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        results_.clear();
    }
    current_.store(0, std::memory_order_relaxed);
    next_solid_.store(0, std::memory_order_relaxed);
    elapsed_ms_.store(0, std::memory_order_relaxed);
    active_workers_.store(0, std::memory_order_relaxed);
    worker_count_.store(0, std::memory_order_relaxed);
    cancel_requested_.store(false, std::memory_order_relaxed);
    completed_.store(false, std::memory_order_relaxed);
    if (solids_.empty())
    {
        running_.store(false, std::memory_order_release);
        completed_.store(true, std::memory_order_release);
        return;
    }

    const unsigned int hardware_threads = std::max(1u, std::thread::hardware_concurrency());
    const std::size_t worker_count = std::min<std::size_t>(solids_.size(), std::min(hardware_threads, 8u));
    started_at_ = std::chrono::steady_clock::now();
    active_workers_.store(static_cast<std::uint32_t>(worker_count), std::memory_order_relaxed);
    worker_count_.store(static_cast<std::uint32_t>(worker_count), std::memory_order_relaxed);
    running_.store(true, std::memory_order_release);
    workers_.reserve(worker_count);
    for (std::size_t index = 0; index < worker_count; ++index)
    {
        workers_.emplace_back(&OrientationSession::worker_loop, this);
    }
}

void OrientationSession::worker_loop()
{
    ResultTable local_results;
    while (!cancel_requested_.load(std::memory_order_acquire))
    {
        const std::uint64_t solid_index = next_solid_.fetch_add(1, std::memory_order_relaxed);
        if (solid_index >= solids_.size())
        {
            break;
        }
        const SolidData& solid = solids_[static_cast<std::size_t>(solid_index)];
        try
        {
            OrientationResult result = check_orientation(solid);
            local_results.emplace(solid.key, std::move(result.reversed_face_ids));
        }
        catch (const std::exception&)
        {
        }
        catch (...)
        {
        }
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
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - started_at_
        );
        elapsed_ms_.store(static_cast<std::uint64_t>(elapsed.count()), std::memory_order_relaxed);
        running_.store(false, std::memory_order_release);
        completed_.store(true, std::memory_order_release);
    }
}

ProgressSnapshot OrientationSession::get_progress() const
{
    ProgressSnapshot snapshot;
    snapshot.current = current_.load(std::memory_order_acquire);
    snapshot.total = static_cast<std::uint64_t>(solids_.size());
    snapshot.elapsed_ms = elapsed_ms_.load(std::memory_order_acquire);
    snapshot.worker_count = worker_count_.load(std::memory_order_acquire);
    snapshot.running = running_.load(std::memory_order_acquire);
    snapshot.completed = completed_.load(std::memory_order_acquire);
    return snapshot;
}

OrientationSession::ResultTable OrientationSession::get_results()
{
    if (running_.load(std::memory_order_acquire))
    {
        throw std::runtime_error("orientation check is still running");
    }
    join_workers();
    std::lock_guard<std::mutex> lock(result_mutex_);
    return results_;
}

void OrientationSession::clear()
{
    cancel_requested_.store(true, std::memory_order_release);
    join_workers();
    solids_.clear();
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        results_.clear();
    }
    current_.store(0, std::memory_order_relaxed);
    next_solid_.store(0, std::memory_order_relaxed);
    elapsed_ms_.store(0, std::memory_order_relaxed);
    active_workers_.store(0, std::memory_order_relaxed);
    worker_count_.store(0, std::memory_order_relaxed);
    running_.store(false, std::memory_order_relaxed);
    completed_.store(false, std::memory_order_relaxed);
    cancel_requested_.store(false, std::memory_order_relaxed);
}

void OrientationSession::join_workers()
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
} // namespace SeoulSpaceVerifyOrientationNative
