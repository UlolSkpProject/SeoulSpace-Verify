# frozen_string_literal: true

require_relative '../bridges/adjacency_native_bridge'

module SeoulSpaceVerify
  class RmDoorAdjacencyInspector
    ADJACENCY_TOLERANCE = 0.001
    NORMAL_TOLERANCE = 0.000001

    def initialize(native_bridge = AdjacencyNativeBridge)
      @native_bridge = native_bridge
      @native_session_started = false
      @length_tolerance = ADJACENCY_TOLERANCE
      @normal_tolerance = NORMAL_TOLERANCE
    end

    def prepare(
      contexts,
      catalog:,
      building_type:,
      length_tolerance: ADJACENCY_TOLERANCE,
      normal_tolerance: NORMAL_TOLERANCE
    )
      @length_tolerance = valid_tolerance(length_tolerance, 'length_tolerance')
      @normal_tolerance = valid_tolerance(normal_tolerance, 'normal_tolerance')
      classified = Array(contexts).filter_map do |context|
        next unless context[:leaf] && context[:solid]

        kind = rm_kind(
          context[:effective_tag_name],
          catalog: catalog,
          building_type: building_type
        )
        next unless kind

        { context: context, kind: kind }
      end
      doors = classified.select { |entry| entry[:kind] == :door }
      rooms = classified.reject { |entry| %i[door window].include?(entry[:kind]) }
      native_plan = prepare_native(doors, rooms)
      return native_plan if native_plan

      prepare_ruby(doors, rooms)
    end

    def native_plan?(value)
      value.is_a?(Hash) && value[:native] == true
    end

    def start_native_check
      @native_bridge.start_check(@length_tolerance, @normal_tolerance)
    end

    def native_progress
      @native_bridge.get_progress
    end

    def native_results
      @native_bridge.get_results
    end

    def clear_session
      @native_bridge.clear_session if @native_session_started
      true
    ensure
      @native_session_started = false
    end

    def adjacent_count(entry)
      return 0 unless entry[:snapshot]

      Array(entry[:candidates]).count do |candidate|
        candidate[:snapshot] && adjacent_snapshots?(entry[:snapshot], candidate[:snapshot])
      end
    end

    def candidate_pairs(first_entries, second_entries)
      first = bounded_entries(first_entries)
      second = bounded_entries(second_entries)
      events = first.map { |entry| [entry[:snapshot][:bounds][:min][0], :first, entry] } +
               second.map { |entry| [entry[:snapshot][:bounds][:min][0], :second, entry] }
      active = { first: [], second: [] }
      pairs = []

      events.sort_by(&:first).each do |minimum_x, side, current|
        active.each_value do |entries|
          entries.reject! do |entry|
            entry[:snapshot][:bounds][:max][0] + @length_tolerance < minimum_x
          end
        end
        other_side = side == :first ? :second : :first
        active[other_side].each do |candidate|
          next unless touching_bounds?(candidate[:snapshot][:bounds], current[:snapshot][:bounds])

          pairs << (side == :first ? [current, candidate] : [candidate, current])
        end
        active[side] << current
      end
      pairs
    end

    def adjacent_snapshots?(first, second)
      return false unless touching_bounds?(first[:bounds], second[:bounds])

      Array(first[:faces]).any? do |first_face|
        Array(second[:faces]).any? do |second_face|
          coplanar_area_overlapping_faces?(first_face, second_face)
        end
      end
    end

    private

    def valid_tolerance(value, name)
      tolerance = Float(value)
      raise ArgumentError, "#{name} must be finite and non-negative." unless tolerance.finite? && tolerance >= 0.0

      tolerance
    rescue TypeError, ArgumentError
      raise ArgumentError, "#{name} must be finite and non-negative."
    end

    def prepare_native(doors, rooms)
      return nil unless @native_bridge.respond_to?(:available?) && @native_bridge.available?

      @native_bridge.clear_session
      entries = doors + rooms
      loaded_count = @native_bridge.load_batch(entries).to_i
      raise 'Native adjacency solid count does not match the requested batch.' unless loaded_count == entries.length

      @native_session_started = true
      {
        native: true,
        total: doors.length,
        doors_by_key: doors.to_h { |entry| [entry.dig(:context, :persistent_id_path).to_s, entry] }
      }
    rescue LoadError, StandardError
      @native_bridge.clear_session if @native_bridge.respond_to?(:clear_session)
      @native_session_started = false
      nil
    end

    def prepare_ruby(doors, rooms)
      doors.each { |entry| entry[:snapshot] = bounds_snapshot(entry[:context]) }
      rooms.each { |entry| entry[:snapshot] = bounds_snapshot(entry[:context]) }
      candidates_by_door = Hash.new { |hash, key| hash[key] = [] }
      pairs = candidate_pairs(doors, rooms)
      (doors + pairs.map(&:last)).uniq.each do |entry|
        entry[:snapshot] = snapshot(entry[:context], entry.dig(:snapshot, :bounds))
      end
      pairs.each do |door, room|
        candidates_by_door[door[:context].object_id] << room
      end

      doors.map do |door|
        door.merge(candidates: candidates_by_door[door[:context].object_id])
      end
    end

    def rm_kind(tag_name, catalog:, building_type:)
      parsed = catalog.parse_tag(tag_name)
      return nil unless parsed

      major_code = parsed[:classification1].to_s.upcase
      minor_code = parsed[:classification2].to_s.upcase
      return nil unless major_code == 'RM' || minor_code == 'RM' || minor_code.start_with?('RM_')

      code = parsed[:code].to_s.upcase
      return :door if code == 'RM_DR'
      return :window if code == 'RM_WD'

      catalog.rm_kind(tag_name, building_type: building_type) || :other
    end

    def bounded_entries(entries)
      Array(entries).select { |entry| entry.dig(:snapshot, :bounds) }
    end

    def bounds_snapshot(context)
      group = context[:group]
      definition = group.definition if group.respond_to?(:definition)
      return nil unless definition&.respond_to?(:bounds) && definition.respond_to?(:entities)

      transformation = context[:transformation]
      {
        bounds: transformed_bounds(definition.bounds, transformation),
        faces: []
      }
    rescue StandardError
      nil
    end

    def snapshot(context, bounds = nil)
      group = context[:group]
      definition = group.definition if group.respond_to?(:definition)
      return nil unless definition&.respond_to?(:bounds) && definition.respond_to?(:entities)

      transformation = context[:transformation]
      {
        bounds: bounds || transformed_bounds(definition.bounds, transformation),
        faces: definition.entities.grep(Sketchup::Face).filter_map do |face|
          snapshot_face(face, transformation)
        end
      }
    rescue StandardError
      nil
    end

    def transformed_bounds(bounds, transformation)
      points = 8.times.map { |index| transform_point(bounds.corner(index), transformation) }
      coordinates = points.map { |point| [point.x.to_f, point.y.to_f, point.z.to_f] }
      {
        min: 3.times.map { |axis| coordinates.map { |row| row[axis] }.min },
        max: 3.times.map { |axis| coordinates.map { |row| row[axis] }.max }
      }
    end

    def snapshot_face(face, transformation)
      points = face.outer_loop.vertices.map do |vertex|
        point_array(transform_point(vertex.position, transformation))
      end
      return nil if points.length < 3

      normal = face.normal.transform(transformation)
      normal.normalize!
      {
        points: points,
        normal: [normal.x.to_f, normal.y.to_f, normal.z.to_f],
        triangles: face_mesh_triangles(face, transformation)
      }
    end

    def face_mesh_triangles(face, transformation)
      mesh = face.mesh
      points = (1..mesh.count_points).map do |index|
        point_array(transform_point(mesh.point_at(index), transformation))
      end
      (1..mesh.count_polygons).flat_map do |index|
        polygon = mesh.polygon_at(index).map { |point_index| points[point_index.abs - 1] }.compact
        next [] if polygon.length < 3

        polygon.length == 3 ? [polygon] : triangulate_polygon_fan(polygon)
      end
    rescue StandardError
      []
    end

    def triangulate_polygon_fan(points)
      (1...(points.length - 1)).map { |index| [points.first, points[index], points[index + 1]] }
    end

    def transform_point(point, transformation)
      return point unless transformation
      return point.transform(transformation) if point.respond_to?(:transform)

      transformation * point
    end

    def point_array(point)
      [point.x.to_f, point.y.to_f, point.z.to_f]
    end

    def touching_bounds?(first, second)
      3.times.all? do |axis|
        [first[:min][axis], second[:min][axis]].max <=
          [first[:max][axis], second[:max][axis]].min + @length_tolerance
      end
    end

    def coplanar_area_overlapping_faces?(first, second)
      return false unless normals_opposite?(first[:normal], second[:normal])
      return false unless points_on_plane?(second[:points], first[:normal], first[:points].first)

      coplanar_overlap_area(first, second) > @length_tolerance * @length_tolerance
    end

    def normals_opposite?(first, second)
      (dot_product(first, second) + 1.0).abs <= @normal_tolerance
    end

    def points_on_plane?(points, normal, plane_point)
      points.all? do |point|
        vector = 3.times.map { |axis| point[axis] - plane_point[axis] }
        dot_product(vector, normal).abs <= @length_tolerance
      end
    end

    def coplanar_overlap_area(first, second)
      return 0.0 if first[:triangles].empty? || second[:triangles].empty?

      axis = dominant_axis(first[:normal])
      first[:triangles].sum do |first_triangle|
        first_polygon = project_points(first_triangle, axis)
        second[:triangles].sum do |second_triangle|
          second_polygon = project_points(second_triangle, axis)
          polygon_area(clip_polygon(first_polygon, second_polygon)).abs
        end
      end
    end

    def dominant_axis(vector)
      %i[x y z].zip(vector.map(&:abs)).max_by(&:last).first
    end

    def project_points(points, axis)
      points.map do |point|
        case axis
        when :x then [point[1], point[2]]
        when :y then [point[0], point[2]]
        else [point[0], point[1]]
        end
      end
    end

    def clip_polygon(subject, clip)
      return [] if subject.empty? || clip.length < 3

      clip_sign = polygon_area(clip).negative? ? -1.0 : 1.0
      output = subject
      clip.each_index do |index|
        input = output
        output = []
        break if input.empty?

        edge_start = clip[index]
        edge_end = clip[(index + 1) % clip.length]
        previous = input.last
        input.each do |current|
          current_inside = inside_clip_edge?(current, edge_start, edge_end, clip_sign)
          previous_inside = inside_clip_edge?(previous, edge_start, edge_end, clip_sign)
          if current_inside
            output << line_intersection(previous, current, edge_start, edge_end) unless previous_inside
            output << current
          elsif previous_inside
            output << line_intersection(previous, current, edge_start, edge_end)
          end
          previous = current
        end
        output.compact!
      end
      output
    end

    def inside_clip_edge?(point, edge_start, edge_end, clip_sign)
      clip_sign * orientation(edge_start, edge_end, point) >= -@normal_tolerance
    end

    def line_intersection(first_start, first_end, second_start, second_end)
      x1, y1 = first_start
      x2, y2 = first_end
      x3, y3 = second_start
      x4, y4 = second_end
      denominator = ((x1 - x2) * (y3 - y4)) - ((y1 - y2) * (x3 - x4))
      return first_end if denominator.abs <= @normal_tolerance

      [
        ((((x1 * y2) - (y1 * x2)) * (x3 - x4)) - ((x1 - x2) * ((x3 * y4) - (y3 * x4)))) / denominator,
        ((((x1 * y2) - (y1 * x2)) * (y3 - y4)) - ((y1 - y2) * ((x3 * y4) - (y3 * x4)))) / denominator
      ]
    end

    def polygon_area(points)
      return 0.0 if points.length < 3

      points.each_index.sum do |index|
        following = points[(index + 1) % points.length]
        (points[index][0] * following[1]) - (following[0] * points[index][1])
      end / 2.0
    end

    def orientation(first, second, third)
      ((second[0] - first[0]) * (third[1] - first[1])) -
        ((second[1] - first[1]) * (third[0] - first[0]))
    end

    def dot_product(first, second)
      (first[0] * second[0]) + (first[1] * second[1]) + (first[2] * second[2])
    end
  end
end
