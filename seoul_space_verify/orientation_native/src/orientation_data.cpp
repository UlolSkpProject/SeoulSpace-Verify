#include "orientation_data.h"

#include <cstring>
#include <limits>
#include <stdexcept>
#include <utility>

namespace
{
using namespace SeoulSpaceVerifyOrientationNative;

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
        double value = 0.0;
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

    const std::uint8_t* current() const
    {
        return data_ + position_;
    }

    std::size_t remaining() const
    {
        return size_ - position_;
    }

    bool finished() const
    {
        return position_ == size_;
    }

private:
    void require(std::size_t length) const
    {
        if (length > remaining())
        {
            throw std::invalid_argument("orientation batch is truncated");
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

std::size_t padded_key_size(std::size_t length)
{
    if (length > std::numeric_limits<std::size_t>::max() - 7)
    {
        throw std::invalid_argument("orientation solid key is too large");
    }
    return (length + 7) & ~static_cast<std::size_t>(7);
}

Vec3 read_point(Reader& reader)
{
    return Vec3{reader.read_double(), reader.read_double(), reader.read_double()};
}

FaceData parse_face(const std::uint8_t* data, std::size_t size, std::size_t topology_vertex_count)
{
    Reader reader(data, size);
    const std::size_t record_size = checked_size(reader.read_u64(), "orientation face record size");
    if (record_size != size || record_size < 32)
    {
        throw std::invalid_argument("orientation face record size is invalid");
    }

    FaceData face;
    face.persistent_id = reader.read_u64();
    const std::size_t loop_count = checked_size(reader.read_u64(), "orientation loop count");
    const std::size_t triangle_count = checked_size(reader.read_u64(), "orientation triangle count");
    if (loop_count > reader.remaining() / 8)
    {
        throw std::invalid_argument("orientation loop count exceeds the face record");
    }
    face.loops.reserve(loop_count);
    for (std::size_t loop_index = 0; loop_index < loop_count; ++loop_index)
    {
        const std::size_t vertex_count = checked_size(reader.read_u64(), "orientation loop vertex count");
        if (vertex_count > reader.remaining() / 8)
        {
            throw std::invalid_argument("orientation loop exceeds the face record");
        }
        std::vector<std::uint64_t> loop;
        loop.reserve(vertex_count);
        for (std::size_t vertex_index = 0; vertex_index < vertex_count; ++vertex_index)
        {
            const std::uint64_t topology_index = reader.read_u64();
            if (topology_index >= topology_vertex_count)
            {
                throw std::invalid_argument("orientation topology vertex index is out of range");
            }
            loop.push_back(topology_index);
        }
        face.loops.push_back(std::move(loop));
    }
    if (triangle_count > reader.remaining() / (9 * sizeof(double)))
    {
        throw std::invalid_argument("orientation triangles exceed the face record");
    }
    face.triangles.reserve(triangle_count);
    for (std::size_t triangle_index = 0; triangle_index < triangle_count; ++triangle_index)
    {
        face.triangles.push_back(Triangle{read_point(reader), read_point(reader), read_point(reader)});
    }
    if (!reader.finished())
    {
        throw std::invalid_argument("orientation face record has trailing data");
    }
    return face;
}

SolidData parse_solid(const std::uint8_t* data, std::size_t size)
{
    Reader reader(data, size);
    const std::size_t record_size = checked_size(reader.read_u64(), "orientation solid record size");
    if (record_size != size || record_size < 32)
    {
        throw std::invalid_argument("orientation solid record size is invalid");
    }
    const std::size_t key_length = checked_size(reader.read_u64(), "orientation solid key length");
    const std::size_t topology_vertex_count = checked_size(
        reader.read_u64(),
        "orientation topology vertex count"
    );
    const std::size_t face_count = checked_size(reader.read_u64(), "orientation face count");
    const std::size_t padded_length = padded_key_size(key_length);
    if (padded_length > reader.remaining())
    {
        throw std::invalid_argument("orientation solid key exceeds the record");
    }

    SolidData solid;
    solid.key = reader.read_string(key_length);
    reader.skip(padded_length - key_length);
    if (topology_vertex_count > reader.remaining() / (3 * sizeof(double)))
    {
        throw std::invalid_argument("orientation topology vertices exceed the record");
    }
    solid.topology_vertices.reserve(topology_vertex_count);
    for (std::size_t index = 0; index < topology_vertex_count; ++index)
    {
        solid.topology_vertices.push_back(read_point(reader));
    }
    if (face_count > reader.remaining() / 32)
    {
        throw std::invalid_argument("orientation face count exceeds the solid record");
    }
    solid.faces.reserve(face_count);
    for (std::size_t index = 0; index < face_count; ++index)
    {
        if (reader.remaining() < 8)
        {
            throw std::invalid_argument("orientation face record is missing");
        }
        Reader size_reader(reader.current(), reader.remaining());
        const std::size_t face_size = checked_size(size_reader.read_u64(), "orientation face record size");
        if (face_size < 32 || face_size > reader.remaining())
        {
            throw std::invalid_argument("orientation face record boundary is invalid");
        }
        solid.faces.push_back(parse_face(reader.current(), face_size, topology_vertex_count));
        reader.skip(face_size);
    }
    if (!reader.finished())
    {
        throw std::invalid_argument("orientation solid record has trailing data");
    }
    return solid;
}
} // namespace

namespace SeoulSpaceVerifyOrientationNative
{
std::vector<SolidData> parse_orientation_batch(const std::uint8_t* data, std::size_t size)
{
    if (!data && size != 0)
    {
        throw std::invalid_argument("orientation batch data is null");
    }
    Reader reader(data, size);
    const std::size_t solid_count = checked_size(reader.read_u64(), "orientation solid count");
    if (solid_count > reader.remaining() / 32)
    {
        throw std::invalid_argument("orientation solid count exceeds the batch");
    }
    std::vector<SolidData> solids;
    solids.reserve(solid_count);
    for (std::size_t index = 0; index < solid_count; ++index)
    {
        if (reader.remaining() < 8)
        {
            throw std::invalid_argument("orientation solid record is missing");
        }
        Reader size_reader(reader.current(), reader.remaining());
        const std::size_t record_size = checked_size(size_reader.read_u64(), "orientation solid record size");
        if (record_size < 32 || record_size > reader.remaining())
        {
            throw std::invalid_argument("orientation solid record boundary is invalid");
        }
        solids.push_back(parse_solid(reader.current(), record_size));
        reader.skip(record_size);
    }
    if (!reader.finished())
    {
        throw std::invalid_argument("orientation batch has trailing data");
    }
    return solids;
}
} // namespace SeoulSpaceVerifyOrientationNative
