#pragma once

#include "adjacency_data.h"

#include <cstddef>
#include <vector>

namespace SeoulSpaceVerifyAdjacencyNative
{
bool bounds_overlap(const Aabb& first, const Aabb& second, double tolerance);
std::vector<std::vector<std::size_t>> sweep_candidates
(
    const std::vector<SolidData>& solids,
    const std::vector<std::size_t>& door_indices,
    const std::vector<std::size_t>& target_indices,
    double tolerance
);
bool solids_adjacent(const SolidData& door, const SolidData& target, double length_tolerance, double normal_tolerance);
} // namespace SeoulSpaceVerifyAdjacencyNative
