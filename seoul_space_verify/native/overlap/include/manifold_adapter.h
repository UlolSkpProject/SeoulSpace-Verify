#pragma once

#include "overlap_result.h"
#include "solid_data.h"

#include <manifold/manifold.h>

#include <optional>

namespace SeoulSpaceVerifyNative
{
constexpr double OVERLAP_DIAMETER_TOLERANCE_INCHES = 1.0e-7;

std::optional<manifold::Manifold> build_manifold(ParsedSolid solid);
bool is_numerically_positive_overlap_volume(double cubic_meter_volume);
std::optional<OverlapResult> intersect_manifolds(const manifold::Manifold& first, const manifold::Manifold& second);
} // namespace SeoulSpaceVerifyNative
