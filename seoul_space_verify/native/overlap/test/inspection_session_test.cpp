#include "inspection_session.h"
#include "manifold_adapter.h"
#include "overlap_thickness.h"

#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <stdexcept>
#include <string>
#include <thread>
#include <tuple>
#include <vector>

namespace
{
using namespace SeoulSpaceVerifyNative;

constexpr double MILLIMETERS_PER_INCH = 25.4;
constexpr double TEST_THIN_THRESHOLD_INCHES = 0.05 / MILLIMETERS_PER_INCH;
constexpr double TEST_DIRECT_OVERLAP_THRESHOLD_INCHES = 0.1 / MILLIMETERS_PER_INCH;

void append_u64(std::vector<std::uint8_t>& output, std::uint64_t value)
{
    for (unsigned int index = 0; index < 8; ++index)
    {
        output.push_back(static_cast<std::uint8_t>((value >> (index * 8)) & 0xff));
    }
}

void append_double(std::vector<std::uint8_t>& output, double value)
{
    std::uint64_t bits = 0;
    std::memcpy(&bits, &value, sizeof(bits));
    append_u64(output, bits);
}

void append_cube(std::vector<std::uint8_t>& output, const std::string& key, double x, double y, double z, double size)
{
    const std::vector<double> vertices = {
        0, 0, 0, size, 0, 0, size, size, 0, 0, size, 0,
        0, 0, size, size, 0, size, size, size, size, 0, size, size
    };
    const std::vector<std::uint64_t> triangles = {
        0, 2, 1, 0, 3, 2, 4, 5, 6, 4, 6, 7,
        0, 1, 5, 0, 5, 4, 3, 7, 6, 3, 6, 2,
        0, 4, 7, 0, 7, 3, 1, 2, 6, 1, 6, 5
    };
    const std::size_t padded_key_size = (key.size() + 7) & ~static_cast<std::size_t>(7);
    const std::uint64_t record_size = static_cast<std::uint64_t>(
        32 + padded_key_size + 16 * sizeof(double) + vertices.size() * sizeof(double) +
        triangles.size() * sizeof(std::uint64_t)
    );
    append_u64(output, record_size);
    append_u64(output, key.size());
    append_u64(output, vertices.size() / 3);
    append_u64(output, triangles.size() / 3);
    output.insert(output.end(), key.begin(), key.end());
    output.insert(output.end(), padded_key_size - key.size(), 0);
    const double transform[16] = {
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        x, y, z, 1
    };
    for (double value : transform)
    {
        append_double(output, value);
    }
    for (double value : vertices)
    {
        append_double(output, value);
    }
    for (std::uint64_t value : triangles)
    {
        append_u64(output, value);
    }
}

std::vector<std::uint8_t> cube_batch(const std::vector<std::tuple<std::string, double, double, double, double>>& cubes)
{
    std::vector<std::uint8_t> output;
    append_u64(output, cubes.size());
    for (const auto& cube : cubes)
    {
        append_cube(
            output,
            std::get<0>(cube),
            std::get<1>(cube),
            std::get<2>(cube),
            std::get<3>(cube),
            std::get<4>(cube)
        );
    }
    return output;
}

ProgressSnapshot wait_for_completion(InspectionSession& session)
{
    for (int attempt = 0; attempt < 10000; ++attempt)
    {
        ProgressSnapshot progress = session.get_progress();
        if (progress.completed)
        {
            return progress;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    throw std::runtime_error("native overlap check timed out");
}

void require(bool condition, const char* message)
{
    if (!condition)
    {
        throw std::runtime_error(message);
    }
}

void require_no_overlap(
    const manifold::Manifold& first,
    const manifold::Manifold& second,
    const char* message,
    bool require_zero_raw_volume = true
)
{
    const manifold::Manifold intersection = first ^ second;
    require(intersection.Status() == manifold::Manifold::Error::NoError,
            "contact boolean operation failed");
    if (require_zero_raw_volume)
    {
        require(std::abs(intersection.Volume()) == 0.0,
                "non-overlap fixture produced a non-zero raw intersection volume");
    }

    const std::optional<OverlapResult> result = intersect_manifolds(
        first,
        second,
        TEST_THIN_THRESHOLD_INCHES,
        TEST_DIRECT_OVERLAP_THRESHOLD_INCHES
    );
    require(!result.has_value(), message);
}

double require_overlap(const manifold::Manifold& first, const manifold::Manifold& second, const char* message)
{
    const manifold::Manifold intersection = first ^ second;
    require(intersection.Status() == manifold::Manifold::Error::NoError,
            "overlap boolean operation failed");
    require(std::abs(intersection.Volume()) > 0.0,
            "overlap fixture did not produce a positive raw intersection volume");

    const std::optional<OverlapResult> result = intersect_manifolds(
        first,
        second,
        TEST_THIN_THRESHOLD_INCHES,
        TEST_DIRECT_OVERLAP_THRESHOLD_INCHES
    );
    require(result.has_value(), message);
    require(result->volume > 0.0, "overlap volume must be positive");
    require(!result->vertices.empty(), "overlap vertices must be preserved");
    require(!result->triangles.empty(), "overlap triangles must be preserved");
    return result->volume;
}

void verify_contact_and_overlap_semantics()
{
    constexpr double cubic_inch_to_cubic_meter = 0.000016387064;
    const manifold::Manifold cube = manifold::Manifold::Cube(manifold::vec3(1.0));

    require(is_positive_overlap_volume(1.769843811416649e-17),
            "positive native intersection volume was rejected before thickness classification");
    require(is_positive_overlap_volume(3.3161432028925826e-12),
            "positive native intersection volume was rejected before thickness classification");

    OverlapDisposition disposition = OverlapDisposition::Uncertain;
    const std::optional<OverlapResult> separated = intersect_manifolds(
        cube,
        cube.Translate(manifold::vec3(2.0, 0.0, 0.0)),
        TEST_THIN_THRESHOLD_INCHES,
        TEST_DIRECT_OVERLAP_THRESHOLD_INCHES,
        &disposition
    );
    require(!separated.has_value(), "separated cubes produced an overlap result");
    require(disposition == OverlapDisposition::NonPositiveVolume,
            "separated cubes were not counted as non-positive volume");

    require_no_overlap(cube, cube.Translate(manifold::vec3(1.0, 0.0, 0.0)),
                       "face-face contact was classified as overlap");

    const double root_half = std::sqrt(0.5);
    const manifold::Manifold edge_on_face = manifold::Manifold::Cube(manifold::vec3(1.0), true)
        .Rotate(0.0, 0.0, 45.0)
        .Translate(manifold::vec3(1.0 + root_half, 0.5, 0.5));
    require_no_overlap(cube, edge_on_face, "edge-face contact was classified as overlap");

    require_no_overlap(cube, cube.Translate(manifold::vec3(1.0, 1.0, 0.0)),
                       "edge-edge contact was classified as overlap");
    require_no_overlap(cube, cube.Translate(manifold::vec3(1.0, 1.0, 1.0)),
                       "vertex contact was classified as overlap");
    require_no_overlap(cube, cube.Translate(manifold::vec3(1.0 + 1.0e-6, 0.0, 0.0)),
                       "small gap was classified as overlap");

    require_no_overlap(
        cube,
        cube.Translate(manifold::vec3(1.0 - TEST_THIN_THRESHOLD_INCHES * 0.5, 0.0, 0.0)),
        "sub-tolerance positive penetration was not removed by native thickness classification",
        false
    );

    const manifold::vec3 world_offset(-680.0, -370.0, 190.0);
    const manifold::Manifold rotated_first = manifold::Manifold::Cube(manifold::vec3(50.0, 1.0, 45.0))
        .Rotate(0.0, 0.0, 45.0)
        .Translate(world_offset);
    const manifold::Manifold rotated_second = manifold::Manifold::Cube(manifold::vec3(1.0, 25.0, 45.0))
        .Translate(manifold::vec3(50.0, 0.0, 0.0))
        .Rotate(0.0, 0.0, 45.0)
        .Translate(world_offset);
    require_no_overlap(rotated_first, rotated_second,
                       "translated and rotated face contact was classified as overlap");

    const double intermediate_penetration =
        (TEST_THIN_THRESHOLD_INCHES + TEST_DIRECT_OVERLAP_THRESHOLD_INCHES) * 0.5;
    const double intermediate_volume = require_overlap(
        cube,
        cube.Translate(manifold::vec3(1.0 - intermediate_penetration, 0.0, 0.0)),
        "intermediate positive penetration was not preserved for second-stage verification"
    );
    require(
        std::abs(intermediate_volume - intermediate_penetration * cubic_inch_to_cubic_meter) < 1.0e-15,
        "intermediate penetration volume is incorrect"
    );

    const double ordinary_volume = require_overlap(
        cube,
        cube.Translate(manifold::vec3(0.5, 0.5, 0.5)),
        "ordinary intersection was not classified as overlap"
    );
    require(
        ordinary_volume > intermediate_volume,
        "ordinary overlap volume must exceed intermediate penetration volume"
    );
    require(std::abs(ordinary_volume - 0.125 * cubic_inch_to_cubic_meter) < 1.0e-15,
            "ordinary overlap volume is incorrect");

    const double identical_volume = require_overlap(cube, cube, "identical geometry was not classified as overlap");
    require(std::abs(identical_volume - cubic_inch_to_cubic_meter) < 1.0e-15,
            "identical overlap volume is incorrect");
}

void verify_overlap_thickness_classifier()
{
    const manifold::Manifold cube = manifold::Manifold::Cube(manifold::vec3(1.0), true);
    require(
        classify_overlap_thickness(cube, 0.8) == ThicknessResult::Thick,
        "cube thickness above tolerance was not classified as thick"
    );
    require(
        classify_overlap_thickness(cube, 1.2) == ThicknessResult::Thin,
        "cube thinner than tolerance was not classified as thin"
    );

    const manifold::Manifold x_arm = manifold::Manifold::Cube(manifold::vec3(4.0, 0.1, 0.1), true);
    const manifold::Manifold y_arm = manifold::Manifold::Cube(manifold::vec3(0.1, 4.0, 0.1), true);
    const manifold::Manifold z_arm = manifold::Manifold::Cube(manifold::vec3(0.1, 0.1, 4.0), true);
    const manifold::Manifold bent_thin_region = x_arm + y_arm + z_arm;
    require(
        bent_thin_region.Status() == manifold::Manifold::Error::NoError,
        "bent thin fixture is invalid"
    );
    require(
        classify_overlap_thickness(bent_thin_region, 0.3) == ThicknessResult::Thin,
        "bent thin region was not classified as thin"
    );

    const manifold::Manifold disconnected = bent_thin_region +
        cube.Translate(manifold::vec3(10.0, 0.0, 0.0));
    require(
        classify_overlap_thickness(disconnected, 0.8) == ThicknessResult::Thick,
        "thick disconnected component was not detected"
    );

    const manifold::Manifold empty;
    require(
        classify_overlap_thickness(empty, 1.0) == ThicknessResult::Thin,
        "empty geometry was not classified as thin"
    );

    bool invalid_tolerance_rejected = false;
    try
    {
        (void)classify_overlap_thickness(cube, 0.0);
    }
    catch (const std::invalid_argument&)
    {
        invalid_tolerance_rejected = true;
    }
    require(invalid_tolerance_rejected, "non-positive thickness tolerance was accepted");
}

void verify_disconnected_overlap_components_are_filtered_individually()
{
    constexpr double cubic_inch_to_cubic_meter = 0.000016387064;
    const manifold::Manifold cube = manifold::Manifold::Cube(manifold::vec3(1.0), true);
    const manifold::Manifold first = cube + cube.Translate(manifold::vec3(10.0, 0.0, 0.0));
    const double thin_penetration = TEST_THIN_THRESHOLD_INCHES * 0.5;
    const double thick_penetration = 0.5;
    const manifold::Manifold second =
        cube.Translate(manifold::vec3(1.0 - thin_penetration, 0.0, 0.0)) +
        cube.Translate(manifold::vec3(10.0 + 1.0 - thick_penetration, 0.0, 0.0));

    OverlapDisposition disposition = OverlapDisposition::Uncertain;
    const std::optional<OverlapResult> result = intersect_manifolds(
        first,
        second,
        TEST_THIN_THRESHOLD_INCHES,
        TEST_DIRECT_OVERLAP_THRESHOLD_INCHES,
        &disposition
    );

    require(result.has_value(), "thick disconnected overlap component was removed");
    require(disposition == OverlapDisposition::DirectOverlap,
            "thick disconnected overlap component was not classified directly");
    require(result->direct_overlap, "direct overlap flag is missing");
    require(
        std::abs(result->volume - thick_penetration * cubic_inch_to_cubic_meter) < 1.0e-15,
        "thin disconnected component was included in the retained overlap volume"
    );
}

} // namespace

int main()
{
    try
    {
        verify_contact_and_overlap_semantics();
        verify_overlap_thickness_classifier();
        verify_disconnected_overlap_components_are_filtered_individually();

        InspectionSession empty_session;
        const std::vector<std::uint8_t> empty = cube_batch({});
        require(empty_session.load_modeling_batch(empty.data(), empty.size()) == 0, "empty batch load failed");
        empty_session.start_check(CheckType::Modeling, TEST_THIN_THRESHOLD_INCHES, TEST_DIRECT_OVERLAP_THRESHOLD_INCHES);
        ProgressSnapshot empty_progress = empty_session.get_progress();
        require(empty_progress.completed, "empty check did not complete");
        require(empty_progress.total == 0 && empty_progress.current == 0, "empty progress is invalid");
        require(empty_progress.overlap_count == 0, "empty result is invalid");

        InspectionSession session;
        const std::vector<std::uint8_t> modeling = cube_batch({
            {"10.21.123", 0, 0, 0, 2},
            {"10.25.456", 1, 1, 1, 2}
        });
        const std::vector<std::uint8_t> rm = cube_batch({
            {"20.1", 0.5, 0.5, 0.5, 1},
            {"20.2", 1.25, 1.25, 1.25, 1}
        });
        require(session.load_modeling_batch(modeling.data(), modeling.size()) == 2, "modeling batch load failed");
        require(session.load_rm_batch(rm.data(), rm.size()) == 2, "RM batch load failed");

        session.start_check(CheckType::Modeling, TEST_THIN_THRESHOLD_INCHES, TEST_DIRECT_OVERLAP_THRESHOLD_INCHES);
        ProgressSnapshot modeling_progress = wait_for_completion(session);
        require(modeling_progress.total == 1 && modeling_progress.current == 1, "modeling progress is invalid");
        require(
            modeling_progress.statistics.thick_count +
                modeling_progress.statistics.direct_overlap_count +
                modeling_progress.statistics.uncertain_count == 1,
            "modeling overlap classification statistics are invalid"
        );
        require(modeling_progress.statistics.direct_overlap_count == 1,
                "modeling overlap was not classified as direct overlap");
        require(modeling_progress.direct_overlap_keys.size() == 1,
                "direct overlap key was not reported");
        require(modeling_progress.direct_overlap_keys.front() == "10.21.123:10.25.456",
                "direct overlap key is incorrect");
        require(session.get_overlap(CheckType::Modeling, "10.21.123:10.25.456") != nullptr, "modeling overlap missing");

        session.start_check(CheckType::RM, TEST_THIN_THRESHOLD_INCHES, TEST_DIRECT_OVERLAP_THRESHOLD_INCHES);
        ProgressSnapshot rm_progress = wait_for_completion(session);
        require(rm_progress.total == 1 && rm_progress.current == 1, "RM progress is invalid");
        require(session.get_overlap(CheckType::RM, "20.1:20.2") != nullptr, "RM overlap missing");

        session.start_check(CheckType::ModelingRM, TEST_THIN_THRESHOLD_INCHES, TEST_DIRECT_OVERLAP_THRESHOLD_INCHES);
        ProgressSnapshot cross_progress = wait_for_completion(session);
        require(cross_progress.total == 4 && cross_progress.current == 4, "cross progress is invalid");
        require(!cross_progress.overlap_keys.empty(), "cross overlap missing");
        require(session.release_solid_pools(), "solid pools were not released");
        require(session.get_overlap(CheckType::ModelingRM, cross_progress.overlap_keys.front()) != nullptr,
                "result was lost after pool release");

        session.clear();
        require(session.get_overlap(CheckType::Modeling, "10.21.123:10.25.456") == nullptr,
                "clear did not remove results");

        return 0;
    }
    catch (const std::exception& error)
    {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
