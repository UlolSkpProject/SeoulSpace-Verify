#include "inspection_session.h"

#include <chrono>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <stdexcept>
#include <string>
#include <thread>
#include <tuple>
#include <vector>

namespace
{
using namespace SeoulSpaceVerifyNative;

void append_u64(std::vector<std::uint8_t>& output, std::uint64_t value)
{
    for (unsigned int index = 0; index < 8; ++index)
    {
        output.push_back(static_cast<std::uint8_t>((value >> (index * 8)) & 0xff));
    }
}

void append_double(std::vector<std::uint8_t>& output, double value)
{
    std::uint64_t bits = 0;
    std::memcpy(&bits, &value, sizeof(bits));
    append_u64(output, bits);
}

void append_cube(std::vector<std::uint8_t>& output, const std::string& key, double x, double y, double z, double size)
{
    const std::vector<double> vertices = {
        0, 0, 0, size, 0, 0, size, size, 0, 0, size, 0,
        0, 0, size, size, 0, size, size, size, size, 0, size, size
    };
    const std::vector<std::uint64_t> triangles = {
        0, 2, 1, 0, 3, 2, 4, 5, 6, 4, 6, 7,
        0, 1, 5, 0, 5, 4, 3, 7, 6, 3, 6, 2,
        0, 4, 7, 0, 7, 3, 1, 2, 6, 1, 6, 5
    };
    const std::size_t padded_key_size = (key.size() + 7) & ~static_cast<std::size_t>(7);
    const std::uint64_t record_size = static_cast<std::uint64_t>(
        32 + padded_key_size + 16 * sizeof(double) + vertices.size() * sizeof(double) +
        triangles.size() * sizeof(std::uint64_t)
    );
    append_u64(output, record_size);
    append_u64(output, key.size());
    append_u64(output, vertices.size() / 3);
    append_u64(output, triangles.size() / 3);
    output.insert(output.end(), key.begin(), key.end());
    output.insert(output.end(), padded_key_size - key.size(), 0);
    const double transform[16] = {
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        x, y, z, 1
    };
    for (double value : transform)
    {
        append_double(output, value);
    }
    for (double value : vertices)
    {
        append_double(output, value);
    }
    for (std::uint64_t value : triangles)
    {
        append_u64(output, value);
    }
}

std::vector<std::uint8_t> cube_batch(const std::vector<std::tuple<std::string, double, double, double, double>>& cubes)
{
    std::vector<std::uint8_t> output;
    append_u64(output, cubes.size());
    for (const auto& cube : cubes)
    {
        append_cube(
            output,
            std::get<0>(cube),
            std::get<1>(cube),
            std::get<2>(cube),
            std::get<3>(cube),
            std::get<4>(cube)
        );
    }
    return output;
}

ProgressSnapshot wait_for_completion(InspectionSession& session)
{
    for (int attempt = 0; attempt < 10000; ++attempt)
    {
        ProgressSnapshot progress = session.get_progress();
        if (progress.completed)
        {
            return progress;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    throw std::runtime_error("native overlap check timed out");
}

void require(bool condition, const char* message)
{
    if (!condition)
    {
        throw std::runtime_error(message);
    }
}
} // namespace

int main()
{
    try
    {
        InspectionSession empty_session;
        const std::vector<std::uint8_t> empty = cube_batch({});
        require(empty_session.load_modeling_batch(empty.data(), empty.size()) == 0, "empty batch load failed");
        empty_session.start_check(CheckType::Modeling);
        ProgressSnapshot empty_progress = empty_session.get_progress();
        require(empty_progress.completed, "empty check did not complete");
        require(empty_progress.total == 0 && empty_progress.current == 0, "empty progress is invalid");
        require(empty_progress.overlap_count == 0 && empty_progress.failed_count == 0, "empty result is invalid");

        InspectionSession session;
        const std::vector<std::uint8_t> modeling = cube_batch({
            {"10.21.123", 0, 0, 0, 2},
            {"10.25.456", 1, 1, 1, 2}
        });
        const std::vector<std::uint8_t> rm = cube_batch({
            {"20.1", 0.5, 0.5, 0.5, 1},
            {"20.2", 1.25, 1.25, 1.25, 1}
        });
        require(session.load_modeling_batch(modeling.data(), modeling.size()) == 2, "modeling batch load failed");
        require(session.load_rm_batch(rm.data(), rm.size()) == 2, "RM batch load failed");

        session.start_check(CheckType::Modeling);
        ProgressSnapshot modeling_progress = wait_for_completion(session);
        require(modeling_progress.total == 1 && modeling_progress.current == 1, "modeling progress is invalid");
        require(session.get_overlap(CheckType::Modeling, "10.21.123:10.25.456") != nullptr, "modeling overlap missing");

        session.start_check(CheckType::RM);
        ProgressSnapshot rm_progress = wait_for_completion(session);
        require(rm_progress.total == 1 && rm_progress.current == 1, "RM progress is invalid");
        require(session.get_overlap(CheckType::RM, "20.1:20.2") != nullptr, "RM overlap missing");

        session.start_check(CheckType::ModelingRM);
        ProgressSnapshot cross_progress = wait_for_completion(session);
        require(cross_progress.total == 4 && cross_progress.current == 4, "cross progress is invalid");
        require(!cross_progress.overlap_keys.empty(), "cross overlap missing");
        require(session.release_solid_pools(), "solid pools were not released");
        require(session.get_overlap(CheckType::ModelingRM, cross_progress.overlap_keys.front()) != nullptr,
                "result was lost after pool release");

        session.clear();
        require(session.get_overlap(CheckType::Modeling, "10.21.123:10.25.456") == nullptr,
                "clear did not remove results");

        std::vector<std::tuple<std::string, double, double, double, double>> distant_cubes;
        distant_cubes.reserve(317);
        for (std::size_t index = 0; index < 317; ++index)
        {
            distant_cubes.emplace_back(std::to_string(index), static_cast<double>(index) * 3.0, 0, 0, 1);
        }
        InspectionSession large_session;
        const std::vector<std::uint8_t> large_batch = cube_batch(distant_cubes);
        require(large_session.load_modeling_batch(large_batch.data(), large_batch.size()) == 317,
                "large batch load failed");
        large_session.start_check(CheckType::Modeling);
        ProgressSnapshot large_progress = wait_for_completion(large_session);
        require(large_progress.total == 50086, "large check total is invalid");
        require(large_progress.current == large_progress.total, "large check did not process every pair");
        require(large_progress.overlap_count == 0, "distant cubes unexpectedly overlap");
        require(large_progress.failed_count == 0, "large check has failed pairs");
        require(large_progress.worker_count >= 1 && large_progress.worker_count <= 8, "worker count is invalid");
        std::cout << "[NativeOverlapTest] total=" << large_progress.total
                  << " processed=" << large_progress.current
                  << " overlap=" << large_progress.overlap_count
                  << " failed=" << large_progress.failed_count
                  << " workers=" << large_progress.worker_count
                  << " elapsed_ms=" << large_progress.elapsed_ms << '\n';
        return 0;
    }
    catch (const std::exception& error)
    {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
