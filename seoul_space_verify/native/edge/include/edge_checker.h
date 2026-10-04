#pragma once

#include "edge_data.h"

#include <cstdint>
#include <vector>

namespace SeoulSpaceVerifyEdgeNative
{
enum class EdgeClassification
{
    normal,
    unnecessary,
    soft
};

struct GeometryResult
{
    std::vector<std::uint64_t> unnecessary_edge_ids;
    std::vector<std::uint64_t> soft_edge_ids;
};

EdgeClassification classify_edge(const GeometryData& geometry, const EdgeData& edge);
GeometryResult check_geometry(const GeometryData& geometry);
} // namespace SeoulSpaceVerifyEdgeNative
