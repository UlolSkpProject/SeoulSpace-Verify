#pragma once

#include "overlap_result.h"
#include "solid_data.h"

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace SeoulSpaceVerifyNative
{
enum class CheckType
{
    Modeling,
    RM,
    ModelingRM
};

struct OverlapStatistics
{
    std::uint64_t non_positive_volume_count = 0;
    std::uint64_t thin_count = 0;
    std::uint64_t thick_count = 0;
    std::uint64_t direct_overlap_count = 0;
    std::uint64_t uncertain_count = 0;
    std::uint64_t failed_count = 0;
};

struct ProgressSnapshot
{
    std::uint64_t current = 0;
    std::uint64_t total = 0;
    std::uint64_t overlap_count = 0;
    OverlapStatistics statistics;
    bool running = false;
    bool completed = false;
    std::vector<std::string> overlap_keys;
    std::vector<std::string> direct_overlap_keys;
};

class InspectionSession
{
public:
    InspectionSession() = default;
    ~InspectionSession();

    InspectionSession(const InspectionSession&) = delete;
    InspectionSession& operator=(const InspectionSession&) = delete;

    std::size_t load_modeling_batch(const std::uint8_t* data, std::size_t size);
    std::size_t load_rm_batch(const std::uint8_t* data, std::size_t size);
    void start_check(CheckType type, double thin_threshold, double direct_overlap_threshold);
    ProgressSnapshot get_progress();
    const OverlapResult* get_overlap(CheckType type, const std::string& pair_key) const;
    bool release_solid_pools();
    void clear();

private:
    using SolidPool = std::vector<SolidData>;
    using ResultTable = std::unordered_map<std::string, OverlapResult>;

    struct CheckState
    {
        std::atomic<std::uint64_t> current{0};
        std::atomic<std::uint64_t> next_pair{0};
        std::atomic<std::uint32_t> active_workers{0};
        std::atomic<bool> running{false};
        std::atomic<bool> completed{false};
        std::atomic<bool> cancel_requested{false};
        std::uint64_t total = 0;
        double thin_threshold = 0.0;
        double direct_overlap_threshold = 0.0;
        CheckType type = CheckType::Modeling;
    };

    std::size_t load_batch(SolidPool& pool, const std::uint8_t* data, std::size_t size);
    ResultTable& result_table(CheckType type);
    const ResultTable& result_table(CheckType type) const;
    void worker_loop(std::size_t worker_index, const SolidPool* first_pool, const SolidPool* second_pool);
    void join_workers();
    static std::string pair_key(const std::string& first, const std::string& second);

    SolidPool modeling_pool_;
    SolidPool rm_pool_;
    ResultTable modeling_results_;
    ResultTable rm_results_;
    ResultTable modeling_rm_results_;
    std::vector<std::string> rejected_solids_;
    std::vector<std::string> failed_pairs_;
    mutable std::mutex result_mutex_;
    std::vector<std::thread> workers_;
    std::vector<std::uint64_t> pair_row_offsets_;
    OverlapStatistics statistics_;
    CheckState state_;
};
} // namespace SeoulSpaceVerifyNative
