#include "adjacency_checker.h"

#include <algorithm>
#include <cmath>
#include <limits>

namespace
{
using namespace SeoulSpaceVerifyAdjacencyNative;

struct Point2
{
    double x = 0;
    double y = 0;
};

double dot(const Vec3& first, const Vec3& second)
{
    return first.x * second.x + first.y * second.y + first.z * second.z;
}

Vec3 subtract(const Vec3& first, const Vec3& second)
{
    return Vec3{first.x - second.x, first.y - second.y, first.z - second.z};
}

int dominant_axis(const Vec3& normal)
{
    int axis = 0;
    double maximum = std::abs(normal.x);
    if (std::abs(normal.y) > maximum)
    {
        axis = 1;
        maximum = std::abs(normal.y);
    }
    if (std::abs(normal.z) > maximum)
    {
        axis = 2;
    }
    return axis;
}

Point2 project(const Vec3& point, int axis)
{
    if (axis == 0)
    {
        return Point2{point.y, point.z};
    }
    if (axis == 1)
    {
        return Point2{point.x, point.z};
    }
    return Point2{point.x, point.y};
}

double polygon_area(const std::vector<Point2>& points)
{
    if (points.size() < 3)
    {
        return 0;
    }
    double twice_area = 0;
    for (std::size_t index = 0; index < points.size(); ++index)
    {
        const Point2& next = points[(index + 1) % points.size()];
        twice_area += points[index].x * next.y - next.x * points[index].y;
    }
    return twice_area / 2;
}

double orientation(const Point2& first, const Point2& second, const Point2& third)
{
    return (second.x - first.x) * (third.y - first.y) - (second.y - first.y) * (third.x - first.x);
}

Point2 line_intersection(const Point2& first_start, const Point2& first_end,
                         const Point2& second_start, const Point2& second_end, double normal_tolerance)
{
    const double denominator = (first_start.x - first_end.x) * (second_start.y - second_end.y) -
                               (first_start.y - first_end.y) * (second_start.x - second_end.x);
    if (std::abs(denominator) <= normal_tolerance)
    {
        return first_end;
    }
    const double first_cross = first_start.x * first_end.y - first_start.y * first_end.x;
    const double second_cross = second_start.x * second_end.y - second_start.y * second_end.x;
    return Point2{
        (first_cross * (second_start.x - second_end.x) -
         (first_start.x - first_end.x) * second_cross) / denominator,
        (first_cross * (second_start.y - second_end.y) -
         (first_start.y - first_end.y) * second_cross) / denominator
    };
}

std::vector<Point2> clip_polygon
(
    const std::vector<Point2>& subject,
    const std::vector<Point2>& clip,
    double normal_tolerance
)
{
    if (subject.empty() || clip.size() < 3)
    {
        return {};
    }
    const double clip_sign = polygon_area(clip) < 0 ? -1.0 : 1.0;
    std::vector<Point2> output = subject;
    for (std::size_t edge_index = 0; edge_index < clip.size(); ++edge_index)
    {
        const std::vector<Point2> input = output;
        output.clear();
        if (input.empty())
        {
            break;
        }
        const Point2& edge_start = clip[edge_index];
        const Point2& edge_end = clip[(edge_index + 1) % clip.size()];
        Point2 previous = input.back();
        for (const Point2& current : input)
        {
            const bool current_inside = clip_sign * orientation(edge_start, edge_end, current) >= -normal_tolerance;
            const bool previous_inside = clip_sign * orientation(edge_start, edge_end, previous) >= -normal_tolerance;
            if (current_inside)
            {
                if (!previous_inside)
                {
                    output.push_back(line_intersection(previous, current, edge_start, edge_end, normal_tolerance));
                }
                output.push_back(current);
            }
            else if (previous_inside)
            {
                output.push_back(line_intersection(previous, current, edge_start, edge_end, normal_tolerance));
            }
            previous = current;
        }
    }
    return output;
}

double overlap_area(const FaceData& first, const FaceData& second, double normal_tolerance)
{
    if (first.triangles.empty() || second.triangles.empty())
    {
        return 0;
    }
    const int axis = dominant_axis(first.normal);
    double area = 0;
    for (const Triangle& first_triangle : first.triangles)
    {
        std::vector<Point2> first_polygon;
        first_polygon.reserve(3);
        for (const Vec3& point : first_triangle.points)
        {
            first_polygon.push_back(project(point, axis));
        }
        for (const Triangle& second_triangle : second.triangles)
        {
            std::vector<Point2> second_polygon;
            second_polygon.reserve(3);
            for (const Vec3& point : second_triangle.points)
            {
                second_polygon.push_back(project(point, axis));
            }
            area += std::abs(polygon_area(clip_polygon(first_polygon, second_polygon, normal_tolerance)));
        }
    }
    return area;
}

bool faces_adjacent(const FaceData& first, const FaceData& second,
                    double length_tolerance, double normal_tolerance)
{
    if (std::abs(dot(first.normal, second.normal) + 1.0) > normal_tolerance)
    {
        return false;
    }
    const Vec3& plane_point = first.outer_points.front();
    for (const Vec3& point : second.outer_points)
    {
        if (std::abs(dot(subtract(point, plane_point), first.normal)) > length_tolerance)
        {
            return false;
        }
    }
    if (!bounds_overlap(first.bounds, second.bounds, length_tolerance))
    {
        return false;
    }
    return overlap_area(first, second, normal_tolerance) > length_tolerance * length_tolerance;
}
} // namespace

namespace SeoulSpaceVerifyAdjacencyNative
{
bool bounds_overlap(const Aabb& first, const Aabb& second, double tolerance)
{
    if (!first.valid || !second.valid)
    {
        return false;
    }
    return std::max(first.minimum.x, second.minimum.x) <= std::min(first.maximum.x, second.maximum.x) + tolerance &&
           std::max(first.minimum.y, second.minimum.y) <= std::min(first.maximum.y, second.maximum.y) + tolerance &&
           std::max(first.minimum.z, second.minimum.z) <= std::min(first.maximum.z, second.maximum.z) + tolerance;
}

std::vector<std::vector<std::size_t>> sweep_candidates
(
    const std::vector<SolidData>& solids,
    const std::vector<std::size_t>& door_indices,
    const std::vector<std::size_t>& target_indices,
    double tolerance
)
{
    struct Event
    {
        double minimum_x;
        bool door;
        std::size_t solid_index;
    };
    std::vector<Event> events;
    events.reserve(door_indices.size() + target_indices.size());
    std::vector<std::size_t> door_position(solids.size(), std::numeric_limits<std::size_t>::max());
    for (std::size_t position = 0; position < door_indices.size(); ++position)
    {
        const std::size_t index = door_indices[position];
        door_position[index] = position;
        events.push_back(Event{solids[index].bounds.minimum.x, true, index});
    }
    for (const std::size_t index : target_indices)
    {
        events.push_back(Event{solids[index].bounds.minimum.x, false, index});
    }
    std::stable_sort(events.begin(), events.end(), [](const Event& first, const Event& second) {
        return first.minimum_x < second.minimum_x;
    });

    std::vector<std::size_t> active_doors;
    std::vector<std::size_t> active_targets;
    std::vector<std::vector<std::size_t>> candidates(door_indices.size());
    for (const Event& event : events)
    {
        const auto expired = [&](std::size_t index) {
            return solids[index].bounds.maximum.x + tolerance < event.minimum_x;
        };
        active_doors.erase(std::remove_if(active_doors.begin(), active_doors.end(), expired), active_doors.end());
        active_targets.erase(
            std::remove_if(active_targets.begin(), active_targets.end(), expired),
            active_targets.end()
        );
        if (event.door)
        {
            for (const std::size_t target_index : active_targets)
            {
                if (bounds_overlap(solids[event.solid_index].bounds, solids[target_index].bounds, tolerance))
                {
                    candidates[door_position[event.solid_index]].push_back(target_index);
                }
            }
            active_doors.push_back(event.solid_index);
        }
        else
        {
            for (const std::size_t door_index : active_doors)
            {
                if (bounds_overlap(solids[door_index].bounds, solids[event.solid_index].bounds, tolerance))
                {
                    candidates[door_position[door_index]].push_back(event.solid_index);
                }
            }
            active_targets.push_back(event.solid_index);
        }
    }
    return candidates;
}

bool solids_adjacent(const SolidData& door, const SolidData& target,
                     double length_tolerance, double normal_tolerance)
{
    if (!bounds_overlap(door.bounds, target.bounds, length_tolerance))
    {
        return false;
    }
    for (const FaceData& first_face : door.faces)
    {
        for (const FaceData& second_face : target.faces)
        {
            if (faces_adjacent(first_face, second_face, length_tolerance, normal_tolerance))
            {
                return true;
            }
        }
    }
    return false;
}
} // namespace SeoulSpaceVerifyAdjacencyNative
