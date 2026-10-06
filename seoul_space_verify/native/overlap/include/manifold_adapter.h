#pragma once

#include "overlap_result.h"
#include "solid_data.h"

#include <manifold/manifold.h>

#include <optional>

namespace SeoulSpaceVerifyNative
{
enum class OverlapDisposition
{
    NonPositiveVolume,
    Thin,
    Thick,
    DirectOverlap,
    Uncertain
};

std::optional<manifold::Manifold> build_manifold(ParsedSolid solid);
bool is_positive_overlap_volume(double cubic_meter_volume);
std::optional<OverlapResult> intersect_manifolds(
    const manifold::Manifold& first,
    const manifold::Manifold& second,
    double thin_threshold,
    double direct_overlap_threshold,
    OverlapDisposition* disposition = nullptr
);
} // namespace SeoulSpaceVerifyNative
