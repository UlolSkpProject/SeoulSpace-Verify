#pragma once

#include <cstdint>
#include <vector>

namespace SeoulSpaceVerifyNative
{
struct OverlapResult
{
    double volume = 0.0;
    bool direct_overlap = false;
    std::vector<double> vertices;
    std::vector<std::uint64_t> triangles;
};
} // namespace SeoulSpaceVerifyNative
