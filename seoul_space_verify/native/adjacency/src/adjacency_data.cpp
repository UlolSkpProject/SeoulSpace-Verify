#include "adjacency_data.h"

#include <algorithm>
#include <cstring>
#include <limits>
#include <stdexcept>

namespace
{
using namespace SeoulSpaceVerifyAdjacencyNative;

class Reader
{
public:
    Reader(const std::uint8_t* data, std::size_t size) : data_(data), size_(size) {}

    std::uint64_t read_u64()
    {
        require(8);
        std::uint64_t value = 0;
        for (unsigned int index = 0; index < 8; ++index)
        {
            value |= static_cast<std::uint64_t>(data_[position_ + index]) << (index * 8);
        }
        position_ += 8;
        return value;
    }

    double read_double()
    {
        const std::uint64_t bits = read_u64();
        double value = 0;
        std::memcpy(&value, &bits, sizeof(value));
        return value;
    }

    std::string read_string(std::size_t length)
    {
        require(length);
        std::string value(reinterpret_cast<const char*>(data_ + position_), length);
        position_ += length;
        return value;
    }

    void skip(std::size_t length)
    {
        require(length);
        position_ += length;
    }

    const std::uint8_t* current() const { return data_ + position_; }
    std::size_t remaining() const { return size_ - position_; }
    bool finished() const { return position_ == size_; }

private:
    void require(std::size_t length) const
    {
        if (length > remaining())
        {
            throw std::invalid_argument("adjacency batch is truncated");
        }
    }

    const std::uint8_t* data_ = nullptr;
    std::size_t size_ = 0;
    std::size_t position_ = 0;
};

std::size_t checked_size(std::uint64_t value, const char* label)
{
    if (value > static_cast<std::uint64_t>(std::numeric_limits<std::size_t>::max()))
    {
        throw std::invalid_argument(std::string(label) + " is too large");
    }
    return static_cast<std::size_t>(value);
}

std::size_t padded_size(std::size_t length)
{
    if (length > std::numeric_limits<std::size_t>::max() - 7)
    {
        throw std::invalid_argument("adjacency solid key is too large");
    }
    return (length + 7) & ~static_cast<std::size_t>(7);
}

Vec3 read_vec3(Reader& reader)
{
    return Vec3{reader.read_double(), reader.read_double(), reader.read_double()};
}

FaceData parse_face(const std::uint8_t* data, std::size_t size)
{
    Reader reader(data, size);
    const std::size_t record_size = checked_size(reader.read_u64(), "adjacency face record size");
    if (record_size != size || record_size < 80)
    {
        throw std::invalid_argument("adjacency face record size is invalid");
    }
    FaceData face;
    face.persistent_id = reader.read_u64();
    const std::size_t outer_count = checked_size(reader.read_u64(), "adjacency outer point count");
    const std::size_t triangle_count = checked_size(reader.read_u64(), "adjacency triangle count");
    face.normal = read_vec3(reader);
    face.plane_point = read_vec3(reader);
    if (outer_count < 3 || outer_count > reader.remaining() / 24)
    {
        throw std::invalid_argument("adjacency outer points exceed the face record");
    }
    face.outer_points.reserve(outer_count);
    for (std::size_t index = 0; index < outer_count; ++index)
    {
        const Vec3 point = read_vec3(reader);
        face.outer_points.push_back(point);
        expand_bounds(face.bounds, point);
    }
    if (triangle_count > reader.remaining() / 72)
    {
        throw std::invalid_argument("adjacency triangles exceed the face record");
    }
    face.triangles.reserve(triangle_count);
    for (std::size_t index = 0; index < triangle_count; ++index)
    {
        Triangle triangle;
        for (Vec3& point : triangle.points)
        {
            point = read_vec3(reader);
            expand_bounds(face.bounds, point);
        }
        face.triangles.push_back(triangle);
    }
    if (!reader.finished())
    {
        throw std::invalid_argument("adjacency face record has trailing data");
    }
    return face;
}

SolidData parse_solid(const std::uint8_t* data, std::size_t size)
{
    Reader reader(data, size);
    const std::size_t record_size = checked_size(reader.read_u64(), "adjacency solid record size");
    if (record_size != size || record_size < 32)
    {
        throw std::invalid_argument("adjacency solid record size is invalid");
    }
    const std::size_t key_size = checked_size(reader.read_u64(), "adjacency solid key size");
    const std::uint64_t role_value = reader.read_u64();
    const std::size_t face_count = checked_size(reader.read_u64(), "adjacency face count");
    if (role_value > static_cast<std::uint64_t>(SolidRole::Target))
    {
        throw std::invalid_argument("adjacency solid role is invalid");
    }
    const std::size_t padded_key_size = padded_size(key_size);
    if (padded_key_size > reader.remaining())
    {
        throw std::invalid_argument("adjacency solid key exceeds the record");
    }

    SolidData solid;
    solid.role = static_cast<SolidRole>(role_value);
    solid.key = reader.read_string(key_size);
    reader.skip(padded_key_size - key_size);
    if (face_count > reader.remaining() / 80)
    {
        throw std::invalid_argument("adjacency face count exceeds the solid record");
    }
    solid.faces.reserve(face_count);
    for (std::size_t index = 0; index < face_count; ++index)
    {
        if (reader.remaining() < 8)
        {
            throw std::invalid_argument("adjacency face record is missing");
        }
        Reader size_reader(reader.current(), reader.remaining());
        const std::size_t face_size = checked_size(size_reader.read_u64(), "adjacency face record size");
        if (face_size < 80 || face_size > reader.remaining())
        {
            throw std::invalid_argument("adjacency face record boundary is invalid");
        }
        solid.faces.push_back(parse_face(reader.current(), face_size));
        merge_bounds(solid.bounds, solid.faces.back().bounds);
        reader.skip(face_size);
    }
    if (!reader.finished())
    {
        throw std::invalid_argument("adjacency solid record has trailing data");
    }
    if (solid.key.empty() || solid.faces.empty() || !solid.bounds.valid)
    {
        throw std::invalid_argument("adjacency solid has no key or geometry");
    }
    return solid;
}
} // namespace

namespace SeoulSpaceVerifyAdjacencyNative
{
void expand_bounds(Aabb& bounds, const Vec3& point)
{
    if (!bounds.valid)
    {
        bounds.minimum = point;
        bounds.maximum = point;
        bounds.valid = true;
        return;
    }
    bounds.minimum.x = std::min(bounds.minimum.x, point.x);
    bounds.minimum.y = std::min(bounds.minimum.y, point.y);
    bounds.minimum.z = std::min(bounds.minimum.z, point.z);
    bounds.maximum.x = std::max(bounds.maximum.x, point.x);
    bounds.maximum.y = std::max(bounds.maximum.y, point.y);
    bounds.maximum.z = std::max(bounds.maximum.z, point.z);
}

void merge_bounds(Aabb& destination, const Aabb& source)
{
    if (!source.valid)
    {
        return;
    }
    expand_bounds(destination, source.minimum);
    expand_bounds(destination, source.maximum);
}

std::vector<SolidData> parse_adjacency_batch(const std::uint8_t* data, std::size_t size)
{
    if (!data && size != 0)
    {
        throw std::invalid_argument("adjacency batch data is null");
    }
    Reader reader(data, size);
    const std::size_t solid_count = checked_size(reader.read_u64(), "adjacency solid count");
    if (solid_count > reader.remaining() / 32)
    {
        throw std::invalid_argument("adjacency solid count exceeds the batch");
    }
    std::vector<SolidData> solids;
    solids.reserve(solid_count);
    for (std::size_t index = 0; index < solid_count; ++index)
    {
        if (reader.remaining() < 8)
        {
            throw std::invalid_argument("adjacency solid record is missing");
        }
        Reader size_reader(reader.current(), reader.remaining());
        const std::size_t record_size = checked_size(size_reader.read_u64(), "adjacency solid record size");
        if (record_size < 32 || record_size > reader.remaining())
        {
            throw std::invalid_argument("adjacency solid record boundary is invalid");
        }
        solids.push_back(parse_solid(reader.current(), record_size));
        reader.skip(record_size);
    }
    if (!reader.finished())
    {
        throw std::invalid_argument("adjacency batch has trailing data");
    }
    return solids;
}
} // namespace SeoulSpaceVerifyAdjacencyNative
