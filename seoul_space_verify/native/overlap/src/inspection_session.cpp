#include "inspection_session.h"

#include "manifold_adapter.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <exception>
#include <limits>
#include <stdexcept>
#include <utility>

namespace
{
using namespace SeoulSpaceVerifyNative;

std::uint64_t same_pool_pair_count(std::size_t size)
{
    if (size < 2)
    {
        return 0;
    }
    const std::uint64_t count = static_cast<std::uint64_t>(size);
    if (count > std::numeric_limits<std::uint64_t>::max() / (count - 1))
    {
        throw std::overflow_error("solid pair count is too large");
    }
    return count * (count - 1) / 2;
}

std::uint64_t cross_pool_pair_count(std::size_t first_size, std::size_t second_size)
{
    const std::uint64_t first = static_cast<std::uint64_t>(first_size);
    const std::uint64_t second = static_cast<std::uint64_t>(second_size);
    if (second != 0 && first > std::numeric_limits<std::uint64_t>::max() / second)
    {
        throw std::overflow_error("solid pair count is too large");
    }
    return first * second;
}
} // namespace

namespace SeoulSpaceVerifyNative
{
InspectionSession::~InspectionSession()
{
    clear();
}

std::size_t InspectionSession::load_modeling_batch(const std::uint8_t* data, std::size_t size)
{
    if (state_.running.load(std::memory_order_acquire))
    {
        throw std::runtime_error("cannot load a batch while a check is running");
    }
    return load_batch(modeling_pool_, data, size);
}

std::size_t InspectionSession::load_rm_batch(const std::uint8_t* data, std::size_t size)
{
    if (state_.running.load(std::memory_order_acquire))
    {
        throw std::runtime_error("cannot load a batch while a check is running");
    }
    return load_batch(rm_pool_, data, size);
}

std::size_t InspectionSession::load_batch(SolidPool& pool, const std::uint8_t* data, std::size_t size)
{
    join_workers();
    std::vector<ParsedSolid> parsed = parse_solid_batch(data, size);
    SolidPool loaded;
    loaded.reserve(parsed.size());
    for (ParsedSolid& candidate : parsed)
    {
        const std::string key = candidate.key;
        try
        {
            std::optional<manifold::Manifold> manifold = build_manifold(std::move(candidate));
            if (manifold)
            {
                loaded.push_back(SolidData{key, std::move(*manifold)});
            }
            else
            {
                rejected_solids_.push_back(key);
            }
        }
        catch (const std::exception&)
        {
            rejected_solids_.push_back(key);
        }
        catch (...)
        {
            rejected_solids_.push_back(key);
        }
    }
    pool = std::move(loaded);
    return pool.size();
}

void InspectionSession::start_check(
    CheckType type,
    double thin_threshold,
    double direct_overlap_threshold
)
{
    if (!std::isfinite(thin_threshold) || thin_threshold <= 0.0)
    {
        throw std::invalid_argument("overlap thin threshold must be finite and positive");
    }
    if (!std::isfinite(direct_overlap_threshold) || direct_overlap_threshold <= thin_threshold)
    {
        throw std::invalid_argument("direct overlap threshold must be greater than the thin threshold");
    }
    if (state_.running.load(std::memory_order_acquire))
    {
        throw std::runtime_error("another overlap check is already running");
    }
    join_workers();

    const SolidPool* first_pool = nullptr;
    const SolidPool* second_pool = nullptr;
    if (type == CheckType::Modeling)
    {
        first_pool = &modeling_pool_;
        second_pool = first_pool;
    }
    else if (type == CheckType::RM)
    {
        first_pool = &rm_pool_;
        second_pool = first_pool;
    }
    else
    {
        first_pool = &modeling_pool_;
        second_pool = &rm_pool_;
    }

    state_.type = type;
    state_.thin_threshold = thin_threshold;
    state_.direct_overlap_threshold = direct_overlap_threshold;
    state_.current.store(0, std::memory_order_relaxed);
    state_.next_pair.store(0, std::memory_order_relaxed);
    state_.cancel_requested.store(false, std::memory_order_relaxed);
    state_.completed.store(false, std::memory_order_relaxed);
    state_.total = type == CheckType::ModelingRM
        ? cross_pool_pair_count(first_pool->size(), second_pool->size())
        : same_pool_pair_count(first_pool->size());
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        result_table(type).clear();
        failed_pairs_.clear();
        statistics_ = {};
    }

    pair_row_offsets_.clear();
    if (type != CheckType::ModelingRM && first_pool->size() > 1)
    {
        pair_row_offsets_.reserve(first_pool->size());
        std::uint64_t offset = 0;
        for (std::size_t row = 0; row < first_pool->size() - 1; ++row)
        {
            pair_row_offsets_.push_back(offset);
            offset += static_cast<std::uint64_t>(first_pool->size() - row - 1);
        }
        pair_row_offsets_.push_back(state_.total);
    }

    if (state_.total == 0)
    {
        state_.running.store(false, std::memory_order_release);
        state_.completed.store(true, std::memory_order_release);
        return;
    }

    const unsigned int hardware_threads = std::max(1u, std::thread::hardware_concurrency());
    const std::uint64_t desired_workers = std::min<std::uint64_t>(hardware_threads, 8);
    const std::size_t worker_count = static_cast<std::size_t>(std::min(state_.total, desired_workers));
    state_.active_workers.store(static_cast<std::uint32_t>(worker_count), std::memory_order_relaxed);
    state_.running.store(true, std::memory_order_release);
    workers_.reserve(worker_count);
    for (std::size_t index = 0; index < worker_count; ++index)
    {
        workers_.emplace_back(&InspectionSession::worker_loop, this, index, first_pool, second_pool);
    }
}

void InspectionSession::worker_loop(std::size_t worker_index, const SolidPool* first_pool, const SolidPool* second_pool)
{
    (void)worker_index;
    std::vector<std::pair<std::string, OverlapResult>> local_results;
    std::vector<std::string> local_failures;
    OverlapStatistics local_statistics;
    while (!state_.cancel_requested.load(std::memory_order_acquire))
    {
        const std::uint64_t pair_index = state_.next_pair.fetch_add(1, std::memory_order_relaxed);
        if (pair_index >= state_.total)
        {
            break;
        }

        std::size_t first_index = 0;
        std::size_t second_index = 0;
        if (state_.type == CheckType::ModelingRM)
        {
            const std::uint64_t second_size = static_cast<std::uint64_t>(second_pool->size());
            first_index = static_cast<std::size_t>(pair_index / second_size);
            second_index = static_cast<std::size_t>(pair_index % second_size);
        }
        else
        {
            const auto upper = std::upper_bound(pair_row_offsets_.begin(), pair_row_offsets_.end(), pair_index);
            first_index = static_cast<std::size_t>(std::distance(pair_row_offsets_.begin(), upper) - 1);
            second_index = first_index + 1 + static_cast<std::size_t>(pair_index - pair_row_offsets_[first_index]);
        }

        const SolidData& first = (*first_pool)[first_index];
        const SolidData& second = (*second_pool)[second_index];
        const std::string key = pair_key(first.key, second.key);
        try
        {
            OverlapDisposition disposition = OverlapDisposition::NonPositiveVolume;
            std::optional<OverlapResult> result = intersect_manifolds(
                first.manifold,
                second.manifold,
                state_.thin_threshold,
                state_.direct_overlap_threshold,
                &disposition
            );
            switch (disposition)
            {
            case OverlapDisposition::NonPositiveVolume:
                ++local_statistics.non_positive_volume_count;
                break;
            case OverlapDisposition::Thin:
                ++local_statistics.thin_count;
                break;
            case OverlapDisposition::Thick:
                ++local_statistics.thick_count;
                break;
            case OverlapDisposition::DirectOverlap:
                ++local_statistics.direct_overlap_count;
                break;
            case OverlapDisposition::Uncertain:
                ++local_statistics.uncertain_count;
                break;
            }
            if (result)
            {
                local_results.emplace_back(key, std::move(*result));
            }
        }
        catch (const std::exception&)
        {
            ++local_statistics.failed_count;
            local_failures.push_back(key);
        }
        catch (...)
        {
            ++local_statistics.failed_count;
            local_failures.push_back(key);
        }
        state_.current.fetch_add(1, std::memory_order_release);
    }

    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        ResultTable& table = result_table(state_.type);
        for (auto& entry : local_results)
        {
            table.emplace(std::move(entry.first), std::move(entry.second));
        }
        failed_pairs_.insert(failed_pairs_.end(), local_failures.begin(), local_failures.end());
        statistics_.non_positive_volume_count += local_statistics.non_positive_volume_count;
        statistics_.thin_count += local_statistics.thin_count;
        statistics_.thick_count += local_statistics.thick_count;
        statistics_.direct_overlap_count += local_statistics.direct_overlap_count;
        statistics_.uncertain_count += local_statistics.uncertain_count;
        statistics_.failed_count += local_statistics.failed_count;
    }
    if (state_.active_workers.fetch_sub(1, std::memory_order_acq_rel) == 1)
    {
        state_.running.store(false, std::memory_order_release);
        state_.completed.store(true, std::memory_order_release);
    }
}

ProgressSnapshot InspectionSession::get_progress()
{
    ProgressSnapshot snapshot;
    snapshot.current = state_.current.load(std::memory_order_acquire);
    snapshot.total = state_.total;
    snapshot.running = state_.running.load(std::memory_order_acquire);
    snapshot.completed = state_.completed.load(std::memory_order_acquire);
    if (snapshot.completed)
    {
        join_workers();
        std::lock_guard<std::mutex> lock(result_mutex_);
        const ResultTable& table = result_table(state_.type);
        snapshot.overlap_count = static_cast<std::uint64_t>(table.size());
        snapshot.statistics = statistics_;
        snapshot.overlap_keys.reserve(table.size());
        snapshot.direct_overlap_keys.reserve(
            static_cast<std::size_t>(snapshot.statistics.direct_overlap_count)
        );
        for (const auto& entry : table)
        {
            snapshot.overlap_keys.push_back(entry.first);
            if (entry.second.direct_overlap)
            {
                snapshot.direct_overlap_keys.push_back(entry.first);
            }
        }
        std::sort(snapshot.overlap_keys.begin(), snapshot.overlap_keys.end());
        std::sort(snapshot.direct_overlap_keys.begin(), snapshot.direct_overlap_keys.end());
    }
    return snapshot;
}

const OverlapResult* InspectionSession::get_overlap(CheckType type, const std::string& key) const
{
    std::lock_guard<std::mutex> lock(result_mutex_);
    const ResultTable& table = result_table(type);
    const auto found = table.find(key);
    return found == table.end() ? nullptr : &found->second;
}

bool InspectionSession::release_solid_pools()
{
    if (state_.running.load(std::memory_order_acquire))
    {
        return false;
    }
    join_workers();
    modeling_pool_.clear();
    rm_pool_.clear();
    modeling_pool_.shrink_to_fit();
    rm_pool_.shrink_to_fit();
    pair_row_offsets_.clear();
    pair_row_offsets_.shrink_to_fit();
    return true;
}

void InspectionSession::clear()
{
    state_.cancel_requested.store(true, std::memory_order_release);
    join_workers();
    modeling_pool_.clear();
    rm_pool_.clear();
    {
        std::lock_guard<std::mutex> lock(result_mutex_);
        modeling_results_.clear();
        rm_results_.clear();
        modeling_rm_results_.clear();
        rejected_solids_.clear();
        failed_pairs_.clear();
        statistics_ = {};
    }
    pair_row_offsets_.clear();
    state_.current.store(0, std::memory_order_relaxed);
    state_.next_pair.store(0, std::memory_order_relaxed);
    state_.active_workers.store(0, std::memory_order_relaxed);
    state_.running.store(false, std::memory_order_relaxed);
    state_.completed.store(false, std::memory_order_relaxed);
    state_.cancel_requested.store(false, std::memory_order_relaxed);
    state_.total = 0;
    state_.thin_threshold = 0.0;
    state_.direct_overlap_threshold = 0.0;
    state_.type = CheckType::Modeling;
}

InspectionSession::ResultTable& InspectionSession::result_table(CheckType type)
{
    if (type == CheckType::Modeling)
    {
        return modeling_results_;
    }
    if (type == CheckType::RM)
    {
        return rm_results_;
    }
    return modeling_rm_results_;
}

const InspectionSession::ResultTable& InspectionSession::result_table(CheckType type) const
{
    if (type == CheckType::Modeling)
    {
        return modeling_results_;
    }
    if (type == CheckType::RM)
    {
        return rm_results_;
    }
    return modeling_rm_results_;
}

void InspectionSession::join_workers()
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

std::string InspectionSession::pair_key(const std::string& first, const std::string& second)
{
    return first <= second ? first + ":" + second : second + ":" + first;
}
} // namespace SeoulSpaceVerifyNative
