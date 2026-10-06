#pragma once

#include <manifold/manifold.h>

namespace SeoulSpaceVerifyNative
{
enum class ThicknessResult
{
    Thin,
    Thick,
    Uncertain
};

ThicknessResult classify_overlap_thickness(
    const manifold::Manifold& geometry,
    double thickness_tolerance
);
} // namespace SeoulSpaceVerifyNative
