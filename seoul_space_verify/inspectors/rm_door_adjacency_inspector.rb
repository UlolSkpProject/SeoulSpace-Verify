# frozen_string_literal: true

require_relative '../bridges/adjacency_native_bridge'
require_relative '../services/world_face_geometry'

module SeoulSpaceVerify
  class RmDoorAdjacencyInspector
    ADJACENCY_TOLERANCE = 0.001
    NORMAL_TOLERANCE = 0.000001
    IMPERIAL_REPAIR_LIMIT_INCHES = 0.1
    METRIC_REPAIR_LIMIT_INCHES = 1.0 / 25.4
    METRIC_LENGTH_UNITS = [2, 3, 4].freeze
    def initialize(native_bridge = AdjacencyNativeBridge, model_provider: nil)
      @native_bridge = native_bridge
      @model_provider = model_provider || lambda do
        Sketchup.active_model if defined?(Sketchup) && Sketchup.respond_to?(:active_model)
      end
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
      contact_summary(entry)[:adjacent_count]
    end

    def contact_summary(entry, candidates: nil)
      door_snapshot = complete_entry_snapshot(entry)
      return { adjacent_count: 0, door_face_set_count: 0 } unless door_snapshot

      contacts = Array(candidates || entry[:candidates]).filter_map do |candidate|
        room_snapshot = complete_entry_snapshot(candidate)
        next unless room_snapshot

        door_faces = contacting_door_faces(door_snapshot, room_snapshot)
        next if door_faces.empty?

        {
          key: contact_entry_key(candidate),
          path: candidate.dig(:context, :persistent_id_path).to_s,
          door_faces: door_faces
        }
      end.uniq { |contact| contact[:key] }

      {
        adjacent_count: contacts.length,
        adjacent_target_paths: contacts.map { |contact| contact[:path] }.reject(&:empty?),
        door_face_set_count: contacts.length == 1 ? connected_face_set_count(contacts.first[:door_faces]) : nil
      }
    end

    def repairable_door_entity_ids(doors, rooms)
      base_tolerance = @length_tolerance
      plans, = repair_plans(
        Array(doors),
        Array(rooms),
        base_tolerance,
        repair_distance_limit
      )
      plans.filter_map { |plan| entry_identifier(plan[:door]) }.map(&:to_s).uniq
    ensure
      @length_tolerance = base_tolerance if base_tolerance
    end

    def repair_near_misses(
      contexts,
      catalog:,
      building_type:,
      length_tolerance: ADJACENCY_TOLERANCE,
      door_entity_ids: nil
    )
      base_tolerance = valid_tolerance(length_tolerance, 'length_tolerance')
      return empty_repair_result if base_tolerance.zero?

      classified = classified_entries(contexts, catalog, building_type)
      doors = classified.select { |entry| entry[:kind] == :door }
      requested_ids = Array(door_entity_ids).map(&:to_s).reject(&:empty?).uniq
      unless requested_ids.empty?
        doors.select! { |entry| requested_ids.include?(entry_identifier(entry).to_s) }
      end
      rooms = classified.reject { |entry| %i[door window].include?(entry[:kind]) }
      repair_limit = repair_distance_limit
      repair_doors_individually(doors, rooms, base_tolerance, repair_limit)
    ensure
      @length_tolerance = base_tolerance if base_tolerance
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

    def repair_distance_limit
      model = @model_provider.call
      units = model.options['UnitsOptions'] if model&.respond_to?(:options)
      length_unit = units['LengthUnit'].to_i if units
      return METRIC_REPAIR_LIMIT_INCHES if METRIC_LENGTH_UNITS.include?(length_unit)

      IMPERIAL_REPAIR_LIMIT_INCHES
    rescue StandardError
      IMPERIAL_REPAIR_LIMIT_INCHES
    end

    def empty_repair_result
      { repaired_doors: 0, moved_faces: 0, skipped_locked: 0, failed_doors: 0, failures: [] }
    end

    def repair_doors_individually(doors, rooms, base_tolerance, repair_limit)
      result = empty_repair_result
      model = @model_provider.call
      raise 'SketchUp model is not available.' unless model

      Array(doors).each do |door|
        operation_started = false
        begin
          plans, skipped_locked = repair_plans([door], rooms, base_tolerance, repair_limit)
          result[:skipped_locked] += skipped_locked
          next if plans.empty?

          model.start_operation('Attempt Door Adjacency Repair', true)
          operation_started = true
          moved_faces = apply_repair_plans(plans, repair_limit)
          validate_repaired_doors!(plans)
          model.commit_operation
          operation_started = false
          result[:repaired_doors] += 1
          result[:moved_faces] += moved_faces
        rescue StandardError => e
          model.abort_operation if operation_started && model.respond_to?(:abort_operation)
          result[:failed_doors] += 1
          result[:failures] << {
            entity_id: entry_identifier(door),
            message: e.message.to_s
          }
        end
      end
      result
    end

    def entry_identifier(entry)
      group = entry.dig(:context, :group)
      return group.persistent_id if group&.respond_to?(:persistent_id)
      return group.entityID if group&.respond_to?(:entityID)

      nil
    end

    def classified_entries(contexts, catalog, building_type)
      Array(contexts).filter_map do |context|
        next unless context[:leaf] && context[:solid]

        kind = rm_kind(context[:effective_tag_name], catalog: catalog, building_type: building_type)
        { context: context, kind: kind } if kind
      end
    end

    def repair_plans(doors, rooms, base_tolerance, repair_limit)
      doors.each { |entry| entry[:snapshot] = bounds_snapshot(entry[:context]) }
      rooms.each { |entry| entry[:snapshot] = bounds_snapshot(entry[:context]) }
      @length_tolerance = repair_limit
      pairs = candidate_pairs(doors, rooms)
      candidates_by_door = Hash.new { |hash, key| hash[key] = [] }
      pairs.each { |door, room| candidates_by_door[door.object_id] << room }
      (doors + pairs.map(&:last)).uniq.each do |entry|
        entry[:snapshot] = snapshot(entry[:context], entry.dig(:snapshot, :bounds))
      end
      @length_tolerance = base_tolerance

      plans = []
      skipped_locked = 0
      doors.each do |door|
        candidates = candidates_by_door[door.object_id]
        current_count = candidates.count { |room| adjacent_snapshots?(door[:snapshot], room[:snapshot]) }
        next unless current_count < 2
        if locked_context?(door[:context])
          skipped_locked += 1
          next
        end
        needed = 2 - current_count
        options = candidates.filter_map do |room|
          next if adjacent_snapshots?(door[:snapshot], room[:snapshot])

          best_repair_option(door, room, base_tolerance, repair_limit)
        end
        selected = select_repair_options(options, needed)
        selected.each do |plan|
          plan[:initial_adjacent_count] = current_count
          plan[:validation_rooms] = rooms
          plan[:base_tolerance] = base_tolerance
        end
        plans.concat(selected)
      end
      [plans, skipped_locked]
    end

    def best_repair_option(door, room, base_tolerance, repair_limit)
      face_pairs = Array(door.dig(:snapshot, :faces)).product(Array(room.dig(:snapshot, :faces)))
      options = face_pairs.filter_map do |door_face, room_face|
        next unless normals_opposite?(door_face[:normal], room_face[:normal])

        area = coplanar_overlap_area(door_face, room_face)
        next unless area > base_tolerance * base_tolerance

        distances = face_plane_distances(door_face[:points], room_face[:normal], room_face[:points].first)
        maximum = distances.max
        next unless maximum && maximum <= repair_limit
        next unless door_face[:entity]

        {
          door: door,
          room: room,
          door_face: door_face[:entity],
          target_point: room_face[:points].first,
          target_normal: room_face[:normal],
          maximum_distance: maximum,
          overlap_area: area
        }
      end
      options.min_by { |option| [option[:maximum_distance], -option[:overlap_area]] }
    end

    def select_repair_options(options, needed)
      used_faces = {}
      sorted = Array(options).sort_by { |option| [option[:maximum_distance], -option[:overlap_area]] }
      sorted.each_with_object([]) do |option, selected|
        break selected if selected.length >= needed

        face_key = option[:door_face].object_id
        next if used_faces[face_key]

        used_faces[face_key] = true
        selected << option
      end
    end

    def apply_repair_plans(plans, repair_limit)
      Array(plans).sum do |plan|
        context = plan.dig(:door, :context)
        face = plan[:door_face]
        transformation = context[:transformation]
        inverse = transformation.inverse
        vertices = face.vertices.uniq
        vectors = vertices.map do |vertex|
          world_point = transform_point(vertex.position, transformation)
          signed_distance = signed_plane_distance(point_array(world_point), plan[:target_normal], plan[:target_point])
          raise 'Door Face 자동 수정 거리가 허용 범위를 초과했습니다.' if signed_distance.abs > repair_limit

          corrected_world = Geom::Point3d.new(
            world_point.x.to_f - plan[:target_normal][0] * signed_distance,
            world_point.y.to_f - plan[:target_normal][1] * signed_distance,
            world_point.z.to_f - plan[:target_normal][2] * signed_distance
          )
          corrected_local = transform_point(corrected_world, inverse)
          corrected_local - vertex.position
        end
        entities = context[:group].definition.entities
        raise 'Door Face vertex를 이동할 수 없습니다.' unless entities.respond_to?(:transform_by_vectors)

        entities.transform_by_vectors(vertices, vectors)
        1
      end
    end

    def validate_repaired_doors!(plans)
      Array(plans).group_by { |plan| plan.dig(:door, :context, :group) }.each do |group, door_plans|
        if group.respond_to?(:manifold?)
          raise '자동 수정 후 Door가 Solid가 아닙니다.' unless group.manifold?
        end

        validation_plan = door_plans.find { |plan| plan.key?(:initial_adjacent_count) }
        next unless validation_plan

        current_count = fresh_adjacent_count(
          validation_plan[:door],
          validation_plan[:validation_rooms],
          validation_plan[:base_tolerance]
        )
        next if current_count > validation_plan[:initial_adjacent_count].to_i

        raise '자동 수정 후 Door 접촉 개수가 증가하지 않았습니다.'
      end
    end

    def fresh_adjacent_count(door, rooms, tolerance)
      previous_tolerance = @length_tolerance
      @length_tolerance = tolerance
      door_snapshot = snapshot(door[:context])
      return 0 unless door_snapshot

      Array(rooms).filter_map do |room|
        room_bounds = bounds_snapshot(room[:context])
        next unless room_bounds
        next unless touching_bounds?(door_snapshot[:bounds], room_bounds[:bounds])

        room_snapshot = snapshot(room[:context], room_bounds[:bounds])
        next unless room_snapshot && adjacent_snapshots?(door_snapshot, room_snapshot)

        contact_entry_key(room)
      end.uniq.length
    ensure
      @length_tolerance = previous_tolerance if previous_tolerance
    end

    def locked_context?(context)
      group = context[:group]
      group.respond_to?(:locked?) && group.locked?
    end

    def face_plane_distances(points, normal, plane_point)
      Array(points).map { |point| signed_plane_distance(point, normal, plane_point).abs }
    end

    def signed_plane_distance(point, normal, plane_point)
      vector = 3.times.map { |axis| point[axis] - plane_point[axis] }
      dot_product(vector, normal)
    end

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
        doors_by_key: doors.to_h { |entry| [entry.dig(:context, :persistent_id_path).to_s, entry] },
        targets_by_key: rooms.to_h { |entry| [entry.dig(:context, :persistent_id_path).to_s, entry] }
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
        door.merge(
          candidates: candidates_by_door[door[:context].object_id],
          repair_targets: rooms
        )
      end
    end

    def complete_entry_snapshot(entry)
      existing = entry[:snapshot]
      return existing if existing && Array(existing[:faces]).any?

      context = entry[:context]
      return existing unless context

      snapshot(context, existing && existing[:bounds])
    end

    def contacting_door_faces(door_snapshot, room_snapshot)
      Array(door_snapshot[:faces]).select do |door_face|
        Array(room_snapshot[:faces]).any? do |room_face|
          coplanar_area_overlapping_faces?(door_face, room_face)
        end
      end
    end

    def contact_entry_key(entry)
      context = entry[:context] || {}
      path = context[:persistent_id_path].to_s
      return [:path, path] unless path.empty?

      group = context[:group]
      identifier = if group&.respond_to?(:persistent_id)
                     group.persistent_id
                   elsif group&.respond_to?(:entityID)
                     group.entityID
                   end
      identifier ? [:entity, identifier.to_s] : [:entry, entry.object_id]
    end

    def connected_face_set_count(face_descriptors)
      remaining = Array(face_descriptors).uniq { |face| face[:entity]&.object_id || face.object_id }
      count = 0
      until remaining.empty?
        count += 1
        stack = [remaining.shift]
        until stack.empty?
          current = stack.pop
          connected, remaining = remaining.partition do |candidate|
            face_descriptors_connected?(current, candidate)
          end
          stack.concat(connected)
        end
      end
      count
    end

    def face_descriptors_connected?(first, second)
      first_entity = first[:entity]
      second_entity = second[:entity]
      return false unless first_entity&.respond_to?(:edges) && second_entity&.respond_to?(:edges)

      first_edges = first_entity.edges.to_a
      second_entity.edges.to_a.any? { |edge| first_edges.include?(edge) }
    rescue StandardError
      false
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

      reference_normal = transformed_normal_reference(face, transformation)
      normal = world_face_normal(points, reference_normal)
      return nil unless normal

      {
        entity: face,
        points: points,
        normal: normal,
        triangles: face_mesh_triangles(face, transformation)
      }
    end

    def transformed_normal_reference(face, transformation)
      normal = face.normal
      normal = normal.transform(transformation) if transformation
      [normal.x.to_f, normal.y.to_f, normal.z.to_f]
    rescue StandardError
      nil
    end

    def world_face_normal(points, reference_normal = nil)
      WorldFaceGeometry.normal(points, reference_normal: reference_normal)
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
