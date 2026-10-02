#pragma once

#include <manifold/manifold.h>

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace SeoulSpaceVerifyNative
{
struct SolidData
{
    std::string key;
    manifold::Manifold manifold;
};

struct ParsedSolid
{
    std::string key;
    std::vector<double> vertices;
    std::vector<std::uint64_t> triangles;
    double transform[16]{};
};

std::vector<ParsedSolid> parse_solid_batch(const std::uint8_t* data, std::size_t size);
} // namespace SeoulSpaceVerifyNative
