#include "edge_session.h"

#include <algorithm>
#include <exception>
#include <stdexcept>
#include <utility>

namespace SeoulSpaceVerifyEdgeNative
{
EdgeSession::~EdgeSession()
{
    clear();
}

std::size_t EdgeSession::load_batch(const std::uint8_t* data, std::size_t size)
{
    if (running_.load(std::memory_order_acquire))
    {
        throw std::runtime_error("cannot load edge batch while a check is running");
    }
    join_workers();
    geometries_ = parse_edge_batch(data, size);
    return geometries_.size();
}

void EdgeSession::start_check()
{
    if (running_.load(std::memory_order_acquire))
    {
        throw std::runtime_error("edge check is already running");
    }
    join_workers();
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        results_.clear();
    }
    current_.store(0, std::memory_order_relaxed);
    next_geometry_.store(0, std::memory_order_relaxed);
    elapsed_us_.store(0, std::memory_order_relaxed);
    active_workers_.store(0, std::memory_order_relaxed);
    worker_count_.store(0, std::memory_order_relaxed);
    cancel_requested_.store(false, std::memory_order_relaxed);
    completed_.store(false, std::memory_order_relaxed);
    if (geometries_.empty())
    {
        running_.store(false, std::memory_order_release);
        completed_.store(true, std::memory_order_release);
        return;
    }

    const unsigned int hardware_threads = std::max(1u, std::thread::hardware_concurrency());
    const std::size_t worker_count = std::min<std::size_t>(geometries_.size(), std::min(hardware_threads, 8u));
    started_at_ = std::chrono::steady_clock::now();
    active_workers_.store(static_cast<std::uint32_t>(worker_count), std::memory_order_relaxed);
    worker_count_.store(static_cast<std::uint32_t>(worker_count), std::memory_order_relaxed);
    running_.store(true, std::memory_order_release);
    workers_.reserve(worker_count);
    for (std::size_t index = 0; index < worker_count; ++index)
    {
        workers_.emplace_back(&EdgeSession::worker_loop, this);
    }
}

void EdgeSession::worker_loop()
{
    ResultTable local_results;
    while (!cancel_requested_.load(std::memory_order_acquire))
    {
        const std::uint64_t geometry_index = next_geometry_.fetch_add(1, std::memory_order_relaxed);
        if (geometry_index >= geometries_.size())
        {
            break;
        }
        const GeometryData& geometry = geometries_[static_cast<std::size_t>(geometry_index)];
        try
        {
            local_results.emplace(geometry.key, check_geometry(geometry));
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
        const auto elapsed = std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::steady_clock::now() - started_at_
        );
        elapsed_us_.store(static_cast<std::uint64_t>(elapsed.count()), std::memory_order_relaxed);
        running_.store(false, std::memory_order_release);
        completed_.store(true, std::memory_order_release);
    }
}

ProgressSnapshot EdgeSession::get_progress() const
{
    ProgressSnapshot snapshot;
    snapshot.current = current_.load(std::memory_order_acquire);
    snapshot.total = static_cast<std::uint64_t>(geometries_.size());
    snapshot.elapsed_us = elapsed_us_.load(std::memory_order_acquire);
    snapshot.worker_count = worker_count_.load(std::memory_order_acquire);
    snapshot.running = running_.load(std::memory_order_acquire);
    snapshot.completed = completed_.load(std::memory_order_acquire);
    return snapshot;
}

EdgeSession::ResultTable EdgeSession::get_results()
{
    if (running_.load(std::memory_order_acquire))
    {
        throw std::runtime_error("edge check is still running");
    }
    join_workers();
    std::lock_guard<std::mutex> lock(result_mutex_);
    return results_;
}

std::vector<std::uint64_t> EdgeSession::get_edge_ids(const std::string& type)
{
    if (running_.load(std::memory_order_acquire))
    {
        throw std::runtime_error("edge check is still running");
    }
    join_workers();
    std::lock_guard<std::mutex> lock(result_mutex_);
    std::vector<std::uint64_t> edge_ids;
    for (const auto& entry : results_)
    {
        const std::vector<std::uint64_t>* source = nullptr;
        if (type == "unnecessary_edge")
        {
            source = &entry.second.unnecessary_edge_ids;
        }
        else if (type == "soft_edge")
        {
            source = &entry.second.soft_edge_ids;
        }
        else
        {
            throw std::invalid_argument("unknown edge result type");
        }
        edge_ids.insert(edge_ids.end(), source->begin(), source->end());
    }
    return edge_ids;
}

void EdgeSession::clear()
{
    cancel_requested_.store(true, std::memory_order_release);
    join_workers();
    geometries_.clear();
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        results_.clear();
    }
    current_.store(0, std::memory_order_relaxed);
    next_geometry_.store(0, std::memory_order_relaxed);
    elapsed_us_.store(0, std::memory_order_relaxed);
    active_workers_.store(0, std::memory_order_relaxed);
    worker_count_.store(0, std::memory_order_relaxed);
    running_.store(false, std::memory_order_relaxed);
    completed_.store(false, std::memory_order_relaxed);
    cancel_requested_.store(false, std::memory_order_relaxed);
}

void EdgeSession::join_workers()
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
} // namespace SeoulSpaceVerifyEdgeNative
