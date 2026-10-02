#pragma once

#include "orientation_data.h"

#include <cstdint>
#include <vector>

namespace SeoulSpaceVerifyOrientationNative
{
struct OrientationResult
{
    std::vector<std::uint64_t> reversed_face_ids;
};

OrientationResult check_orientation(const SolidData& solid);
} // namespace SeoulSpaceVerifyOrientationNative
