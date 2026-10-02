#include "solid_data.h"

#include <cstring>
#include <limits>
#include <stdexcept>

namespace
{
using namespace SeoulSpaceVerifyNative;

class BatchReader
{
public:
    BatchReader(const std::uint8_t* data, std::size_t size) : data_(data), size_(size) {}

    std::uint64_t read_u64()
    {
        require(8);
        std::uint64_t value = 0;
        for (unsigned int index = 0; index < 8; ++index)
        {
            value |= static_cast<std::uint64_t>(data_[offset_ + index]) << (index * 8);
        }
        offset_ += 8;
        return value;
    }

    double read_double()
    {
        const std::uint64_t bits = read_u64();
        double value = 0.0;
        static_assert(sizeof(value) == sizeof(bits), "double must be 64-bit");
        std::memcpy(&value, &bits, sizeof(value));
        return value;
    }

    std::string read_string(std::size_t length)
    {
        require(length);
        std::string value(reinterpret_cast<const char*>(data_ + offset_), length);
        offset_ += length;
        return value;
    }

    void skip(std::size_t length)
    {
        require(length);
        offset_ += length;
    }

    std::size_t offset() const { return offset_; }
    std::size_t remaining() const { return size_ - offset_; }

private:
    void require(std::size_t length) const
    {
        if (length > size_ - offset_)
        {
            throw std::invalid_argument("solid batch is truncated");
        }
    }

    const std::uint8_t* data_;
    std::size_t size_;
    std::size_t offset_ = 0;
};

std::size_t checked_size(std::uint64_t count, std::size_t stride, const char* name)
{
    if (count > std::numeric_limits<std::size_t>::max() / stride)
    {
        throw std::invalid_argument(std::string(name) + " is too large");
    }
    return static_cast<std::size_t>(count) * stride;
}

std::size_t aligned_key_size(std::uint64_t key_length)
{
    if (key_length > std::numeric_limits<std::size_t>::max() - 7)
    {
        throw std::invalid_argument("solid key is too large");
    }
    return (static_cast<std::size_t>(key_length) + 7) & ~static_cast<std::size_t>(7);
}
} // namespace

namespace SeoulSpaceVerifyNative
{
std::vector<ParsedSolid> parse_solid_batch(const std::uint8_t* data, std::size_t size)
{
    if (!data && size != 0)
    {
        throw std::invalid_argument("solid batch pointer is null");
    }

    BatchReader reader(data, size);
    const std::uint64_t solid_count = reader.read_u64();
    if (solid_count > static_cast<std::uint64_t>(std::numeric_limits<std::size_t>::max()))
    {
        throw std::invalid_argument("solid count is too large");
    }

    std::vector<ParsedSolid> solids;
    solids.reserve(static_cast<std::size_t>(solid_count));
    for (std::uint64_t solid_index = 0; solid_index < solid_count; ++solid_index)
    {
        const std::size_t record_start = reader.offset();
        const std::uint64_t record_size_u64 = reader.read_u64();
        const std::uint64_t key_length = reader.read_u64();
        const std::uint64_t vertex_count = reader.read_u64();
        const std::uint64_t triangle_count = reader.read_u64();
        if (record_size_u64 > std::numeric_limits<std::size_t>::max())
        {
            throw std::invalid_argument("solid record is too large");
        }

        const std::size_t key_storage_size = aligned_key_size(key_length);
        const std::size_t vertex_bytes = checked_size(vertex_count, 3 * sizeof(double), "vertex count");
        const std::size_t triangle_bytes = checked_size(triangle_count, 3 * sizeof(std::uint64_t), "triangle count");
        const std::size_t fixed_size = 4 * sizeof(std::uint64_t) + 16 * sizeof(double);
        if (key_storage_size > std::numeric_limits<std::size_t>::max() - fixed_size ||
            vertex_bytes > std::numeric_limits<std::size_t>::max() - fixed_size - key_storage_size ||
            triangle_bytes > std::numeric_limits<std::size_t>::max() - fixed_size - key_storage_size - vertex_bytes)
        {
            throw std::invalid_argument("solid record size overflow");
        }
        const std::size_t expected_size = fixed_size + key_storage_size + vertex_bytes + triangle_bytes;
        if (static_cast<std::size_t>(record_size_u64) != expected_size)
        {
            throw std::invalid_argument("solid record_size does not match its fields");
        }
        if (expected_size > size - record_start)
        {
            throw std::invalid_argument("solid record exceeds batch length");
        }

        ParsedSolid solid;
        solid.key = reader.read_string(static_cast<std::size_t>(key_length));
        reader.skip(key_storage_size - static_cast<std::size_t>(key_length));
        for (double& value : solid.transform)
        {
            value = reader.read_double();
        }
        solid.vertices.resize(static_cast<std::size_t>(vertex_count) * 3);
        for (double& value : solid.vertices)
        {
            value = reader.read_double();
        }
        solid.triangles.resize(static_cast<std::size_t>(triangle_count) * 3);
        for (std::uint64_t& value : solid.triangles)
        {
            value = reader.read_u64();
        }
        solids.push_back(std::move(solid));
    }

    if (reader.remaining() != 0)
    {
        throw std::invalid_argument("solid batch has trailing bytes");
    }
    return solids;
}
} // namespace SeoulSpaceVerifyNative
