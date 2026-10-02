#pragma once

#include "overlap_result.h"
#include "solid_data.h"

#include <manifold/manifold.h>

#include <optional>

namespace SeoulSpaceVerifyNative
{
std::optional<manifold::Manifold> build_manifold(ParsedSolid solid);
std::optional<OverlapResult> intersect_manifolds(const manifold::Manifold& first, const manifold::Manifold& second);
} // namespace SeoulSpaceVerifyNative
